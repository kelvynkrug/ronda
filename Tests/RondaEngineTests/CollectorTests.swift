import Foundation
import Testing
@testable import RondaEngine

private let start = Date(timeIntervalSince1970: 1_798_432_168)

private func process(
    _ pid: Int32, parent: Int32 = 1, _ arguments: [String], path: String? = nil, cwd: String? = nil, mb: UInt64 = 10, start: Date = start
) -> ProcessSample {
    ProcessSample(pid: pid, parent: parent, path: path ?? arguments[0], arguments: arguments, cwd: cwd, startedAt: start, memoryBytes: mb << 20)
}

private func file(_ json: String) throws -> SessionFile { try JSONDecoder().decode(SessionFile.self, from: Data(json.utf8)) }

@Suite struct SessionTests {
    @Test(arguments: ["idle", "busy", "shell", "waiting"]) func readsStatus(status: String) throws {
        let f = try file(#"{"pid":10,"sessionId":"s","status":"\#(status)","kind":"bg","procStart":"Mon Dec 28 04:29:28 2026","updatedAt":1798432168000}"#)
        let session = SessionCollector.collect(processes: [process(10, ["claude"])], files: [f]).sessions[0]
        #expect(session.status == status && session.kind == "bg" && session.sessionId == "s")
        #expect(session.lastActivity == start)
    }

    @Test func ignoresFileFromReusedPid() throws {
        let f = try file(#"{"pid":10,"sessionId":"velha","procStart":"Mon Dec 21 04:29:28 2026"}"#)
        let sessions = SessionCollector.collect(processes: [process(10, ["claude"])], files: [f]).sessions
        #expect(sessions.count == 1 && sessions[0].sessionId == nil)
    }

    @Test func toleratesChangedFieldTypes() throws {
        let f = try file(#"{"pid":10,"status":{"novo":1},"name":"ok","startedAt":1798432169000}"#)
        #expect(f.status == nil && f.name == "ok" && f.matches(process(10, ["claude"])))
    }

    @Test func addsChildrenAndSeparatesNestedSessionWithFile() throws {
        let nested = try file(#"{"pid":13,"kind":"bg","procStart":"Mon Dec 28 04:29:28 2026"}"#)
        let result = SessionCollector.collect(processes: [
            process(10, ["claude"], mb: 100), process(11, parent: 10, ["zsh"], mb: 1), process(12, parent: 11, ["claude", "daemon"], mb: 5),
            process(13, parent: 12, ["claude"], mb: 200), process(14, parent: 13, ["node", "/x/mcp.js"], mb: 30),
        ], files: [nested])
        #expect(result.sessions.map(\.pid) == [13, 10])
        #expect(result.sessions.map { $0.memoryBytes >> 20 } == [230, 106])
        #expect(result.ownedPids == [10, 11, 12, 13, 14])
    }

    @Test func findsCommandRepeatedAcrossSessions() {
        let mcp = ["npm exec exemplo-mcp@6.7.0 mcp", "", ""]
        let result = SessionCollector.collect(processes: [
            process(10, ["claude"]), process(11, parent: 10, mcp, mb: 50), process(12, parent: 10, ["zsh"]),
            process(20, ["claude"]), process(21, parent: 20, mcp, mb: 50), process(22, parent: 20, ["zsh"]),
        ], files: [])
        #expect(result.repeated.count == 1)
        #expect(result.repeated[0].name == "exemplo-mcp" && result.repeated[0].copies == 2 && result.repeated[0].sessionPids == [10, 20])
    }

    @Test func chromeBridgeIsNotASession() {
        #expect(SessionCollector.agent(of: process(1, ["/x/claude", "--chrome-native-host"])) == nil)
        #expect(SessionCollector.agent(of: process(1, ["node", "/x/bin/codex"])) == .codex)
    }

    @Test func displayNameHidesArguments() {
        #expect(SessionCollector.displayName(of: process(1, ["node", "/p/discord-mcp/src/index.js", "--token=abc"])) == "discord-mcp")
        #expect(SessionCollector.displayName(of: process(1, ["/x/Python", "-m", "http.server", "7863"])) == "http.server")
        #expect(SessionCollector.displayName(of: process(1, ["/x/deno", "run", "--allow-net", "scripts/worker.ts"])) == "worker")
        #expect(SessionCollector.displayName(of: process(1, ["npm", "exec", "@org/pacote@1.0"])) == "@org/pacote")
    }
}

@Suite struct OrphanTests {
    @Test func keepsOnlyOldOwnerlessProcesses() {
        let now = start.addingTimeInterval(2 * 86400)
        let found = OrphanCollector.collect(processes: [
            process(2, ["zsh"], cwd: "/p/a"),
            process(3, parent: 2, ["claude"]),
            process(4, parent: 3, ["node", "mcp.js"]),
            process(5, ["node", "/p/a/executor.mjs"]),
            process(6, parent: 5, ["node", "filho.js"], mb: 7),
            process(7, ["/opt/homebrew/bin/mysqld"]),
            process(8, ["/usr/libexec/coisa"], cwd: "/p/a"),
            process(9, ["node", "novo.js"], start: now.addingTimeInterval(-60)),
            process(10, ["node", "/x/bin/is", "-s", "zsh"]),
            process(11, ["/x/ferramenta"], cwd: "/p/a"),
            process(12, ["/x/ferramenta"], cwd: "/fora"),
        ], ownedPids: [3, 4], isInsideProject: { $0.hasPrefix("/p/") }, now: now)
        #expect(Set(found.map(\.pid)) == [5, 7, 11])
        #expect(found.first { $0.pid == 5 }?.memoryBytes == 17 << 20)
    }
}

@Suite struct DockerTests {
    @Test func onlyPublishedTCPPortsOnTheHost() throws {
        let rows = DockerCollector.parseRows("""
            {"id":"a","name":"api","project":"","workingDir":"","supabaseDir":"","ports":"80/tcp, 0.0.0.0:8000-8002->80-82/tcp, [::]:8000-8002->80-82/tcp, 127.0.0.1:3000->8080/tcp, :::9000->90/tcp, 0.0.0.0:53->53/udp"}
            """)
        let container = try #require(DockerCollector.group(rows: rows, usage: [:], starts: [:]).first?.containers.first)
        #expect(container.ports == [3000, 8000, 8001, 8002, 9000])
    }

    @Test func groupsByStackWithPath() {
        let rows = DockerCollector.parseRows("""
            {"id":"a","name":"db","project":"padaria","workingDir":"","supabaseDir":"/p/padaria"}
            {"id":"b","name":"kong","project":"padaria","workingDir":"","supabaseDir":"/p/padaria"}
            {"id":"c","name":"avulso","project":"","workingDir":"","supabaseDir":""}
            """)
        // Formato do modo contínuo, com códigos de limpar a tela.
        let usage = DockerCollector.parseStats("""
            \u{1B}[H{"ID":"a","MemUsage":"1.5GiB / 17.54GiB","CPUPerc":"19.10%"}\u{1B}[K
            {"ID":"b","MemUsage":"512MiB / 17.54GiB","CPUPerc":"0.90%"}
            """)
        let stacks = DockerCollector.group(rows: rows, usage: usage, starts: DockerCollector.parseStarts("a 2026-12-28T04:29:28.123456789Z"))
        #expect(stacks.map(\.name) == ["padaria", "avulso"])
        #expect(stacks[0].path == "/p/padaria" && stacks[0].memoryBytes == 2 << 30 && stacks[0].cpuPercent == 20)
        #expect(stacks[0].startedAt == start)
    }

    @Test func parsesUnits() {
        #expect(DockerCollector.parseBytes("374.1MiB ") == 392_272_281)
        #expect(DockerCollector.parseBytes("12kB") == 12_000)
        #expect(DockerCollector.parseBytes("--") == nil)
    }
}

@Suite struct GroupingTests {
    private let grouper = ProjectGrouper(repositories: [
        Repository(path: "/p/Pessoal/Sertão", linked: [WorktreeEntry(path: "/private/tmp/sertao")]),
        Repository(path: "/p/Pessoal/Lojas/padaria", linked: []),
        Repository(path: "/p/Pessoal/Lojas/padaria/aninhado", linked: []),
    ], roots: ["/p"])

    @Test func mapsPathsToProject() {
        #expect(grouper.project(for: "/private/tmp/sertao/src") == "/p/Pessoal/Sertão")
        #expect(grouper.project(for: "/private/tmp/sertao-outro") == nil)
        #expect(grouper.project(for: "/p/Pessoal/Lojas/padaria/aninhado/x") == "/p/Pessoal/Lojas/padaria/aninhado")
        #expect(grouper.project(for: "/p/Acme") == "/p/Acme")
        // O kernel e o git podem devolver o mesmo acento em formas Unicode diferentes.
        #expect(grouper.project(for: "/p/Pessoal/Serta\u{303}o/src") == "/p/Pessoal/Sertão")
    }

    @Test func mapsStackByPathThenName() {
        func stack(_ name: String, _ path: String?) -> DockerStack { DockerStack(name: name, path: path, containers: []) }
        #expect(grouper.project(for: stack("x", "/p/Pessoal/Lojas/padaria")) == "/p/Pessoal/Lojas/padaria")
        #expect(grouper.project(for: stack("Padaria", nil)) == "/p/Pessoal/Lojas/padaria")
        #expect(grouper.project(for: stack("outra", nil)) == nil)
    }
}

@Suite struct ShellTests {
    let shell = Shell()

    @Test func capturesOutputAndPassesArgumentsLiterally() async throws {
        let result = try await shell.run(path: "/bin/echo", ["$(whoami); a b"])
        #expect(result.ok && result.trimmed == "$(whoami); a b")
    }

    /// Se o app cair no meio, a resposta não pode ficar num arquivo que ninguém apaga.
    @Test func outputHasNoNameOnDisk() async throws {
        let result = try await Shell().run(path: "/usr/bin/perl", ["-e", "print((stat STDOUT)[3], ' ', (stat STDERR)[3])"])
        #expect(result.ok && result.trimmed == "0 0")
    }

    @Test func stopsOnTimeout() async throws {
        let begin = Date()
        let result = try await shell.run(path: "/bin/sleep", ["20"], timeout: 0.3)
        #expect(result.timedOut && !result.ok && Date().timeIntervalSince(begin) < 12)
    }

    @Test func missingToolThrows() async {
        await #expect(throws: ShellError.toolNotFound("gh")) { try await Shell(tools: Tools(searchPath: ["/vazio"])).run(.gh, []) }
        await #expect(throws: ShellError.self) { try await shell.run(path: "/nao/existe", []) }
    }
}

@Suite struct MiscTests {
    @Test func readsOwnProcess() throws {
        let me = try #require(ProcessCollector.collect().first { $0.pid == getpid() })
        #expect(me.memoryBytes > 0 && me.parent == getppid() && !me.arguments.isEmpty)
        #expect(me.cwd == FileManager.default.currentDirectoryPath)
    }

    @Test func diskUsageAnswersFromCache() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-disk-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("alvo"), cache = folder.appendingPathComponent("cache.json")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data(count: 100_000).write(to: target.appendingPathComponent("a"))
        let first = try #require(await DiskUsage(shell: Shell(), cacheURL: cache).size(of: target.path))
        #expect(first >= 100_000)
        try Data(count: 500_000).write(to: target.appendingPathComponent("b"))
        let reopened = DiskUsage(shell: Shell(), cacheURL: cache)
        #expect(await reopened.size(of: target.path) == first)
        #expect(try #require(await reopened.size(of: target.path, now: Date().addingTimeInterval(3601))) > first)
    }

    @Test func baselineCountsStaleItemsAndKeepsOneRecordPerDay() throws {
        let old = start.addingTimeInterval(-2 * 86400)
        func session(_ activity: Date?) -> AgentSession {
            AgentSession(pid: 1, agent: .claude, startedAt: old, memoryBytes: 1, processCount: 1, lastActivity: activity)
        }
        func stack(_ name: String) -> DockerStack {
            DockerStack(name: name, path: nil, containers: [DockerContainer(id: name, name: name, startedAt: old, memoryBytes: 1, cpuPercent: 0)])
        }
        func worktree(_ state: WorktreeState) -> Worktree {
            Worktree(path: "/w", repository: "/r", state: state, looseFiles: 0, ignoredFiles: [], processesInside: 0, createdAt: old)
        }
        let snapshot = Snapshot(
            generatedAt: start, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal),
            projects: [Project(
                name: "r", path: "/r", sessions: [session(old), session(start), session(nil)],
                stacks: [stack("em uso")],
                worktrees: WorktreeState.allCases.map(worktree)
            ), Project(name: "q", path: "/q", sessions: [], stacks: [stack("parada")], worktrees: [])], repeatedCommands: [], orphans: [], warnings: []
        )
        let encoded = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(Snapshot.self, from: encoded) == snapshot)

        let record = Baseline.record(for: snapshot)
        #expect((record.worktrees, record.sessions, record.stacks) == (2, 1, 1))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-baseline-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try Baseline.save(record, to: url)
        #expect(try Baseline.save(record, to: url) == [record])
    }
}

@Suite struct StackGroupingTests {
    @Test func stackWithForeignPathIsNotMatchedByName() {
        let grouper = ProjectGrouper(repositories: [Repository(path: "/p/a/api", linked: [])], roots: ["/p"])
        #expect(grouper.project(for: DockerStack(name: "api", path: "/outro/api", containers: [])) == nil)
    }

    @Test func stackPathIsCanonicalized() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Ronda-stack-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = PathMatch.canonical(folder.path)
        let grouper = ProjectGrouper(repositories: [Repository(path: real, linked: [])], roots: [])
        #expect(real.hasPrefix("/private/"))
        #expect(grouper.project(for: DockerStack(name: "x", path: folder.path.lowercased(), containers: [])) == real)
    }
}
