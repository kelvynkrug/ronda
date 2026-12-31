import Darwin
import Foundation
import Testing
@testable import RondaEngine

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ronda-acoes-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct HistoryTests {
    @Test func entrySurvivesRestartAndIsPrivate() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var entry = HistoryEntry(title: "padaria", detail: "parada", undo: .startStack(containers: ["a", "b"]))
        try await History(directory: folder).add(entry)
        entry.state = .done
        try await History(directory: folder).update(entry)
        #expect(try await History(directory: folder).entries().map(\.state) == [.done])
        #expect(try await History(directory: folder).entries().first?.undo == .startStack(containers: ["a", "b"]))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path + "/historico.json")[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func whatWasRunningWhenTheAppClosedCanStillBeUndone() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await History(directory: folder).add(HistoryEntry(title: "padaria", detail: "", undo: .startStack(containers: ["a"])))
        let history = History(directory: folder)
        try await history.closeInterrupted()
        let entry = try #require(await history.entries().first)
        #expect(entry.state == .failed && entry.detail == "interrompida no meio" && entry.canUndo)
    }

    @Test func twoOpenAppsDoNotEraseEachOther() async throws {
        let folder = try scratch(), a = History(directory: folder), b = History(directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await a.add(HistoryEntry(title: "1", detail: "", undo: .none))
        _ = try await b.entries()
        try await a.add(HistoryEntry(title: "2", detail: "", undo: .none))
        try await b.add(HistoryEntry(title: "3", detail: "", undo: .none))
        #expect(try await a.entries().map(\.title) == ["3", "2", "1"])
    }

    @Test func unreadableFileIsNeverOverwritten() async throws {
        let folder = try scratch(), file = folder.appendingPathComponent("historico.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("{quebrado".utf8).write(to: file)
        await #expect(throws: (any Error).self) { try await History(directory: folder).add(HistoryEntry(title: "x", detail: "", undo: .none)) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{quebrado")
    }

    @Test func oldEntriesTakeTheirRegistryCopyWithThem() async throws {
        let folder = try scratch(), backup = folder.appendingPathComponent("registro")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let history = History(directory: folder)
        let trashed = TrashedWorktree(repository: "/r", path: "/w", branch: "b", head: "h", registryName: "w", registryBackup: backup.path, trashedPath: "/t")
        try await history.add(HistoryEntry(title: "w", detail: "", undo: .restoreWorktree(trashed)))
        for _ in 0..<199 { try await history.add(HistoryEntry(title: "x", detail: "", undo: .none)) }
        #expect(FileManager.default.fileExists(atPath: backup.path))
        try await history.add(HistoryEntry(title: "x", detail: "", undo: .none))
        #expect(try await history.entries().count == 200)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }
}

private actor Said {
    var texts: [String] = []
    func add(_ text: String) { texts.append(text) }
}

/// Docker de mentira: cada container é um arquivo na pasta `up`, e todo pedido fica registrado.
private struct FakeDocker {
    let folder: URL
    let actions: StackActions

    init(_ containers: [String], failing: String = "nenhum", temporary: String = "nenhum", silent: String = "nenhum") throws {
        folder = try scratch()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("up"), withIntermediateDirectories: true)
        for id in containers { try Data().write(to: folder.appendingPathComponent("up/" + id)) }
        let script = """
            #!/bin/sh
            cd "\(folder.path)"; echo "$*" >> log; verb=$1; shift
            case $verb in
            ps) for c in $(ls up); do echo '{"id":"'$c'","name":"'$c'","project":"padaria","workingDir":"","supabaseDir":""}'; done;;
            inspect) shift 2; for c in "$@"; do [ $c = \(silent) ] && continue; [ $c = \(temporary) ] && t=true || t=false; echo "$c 2026-12-29T10:00:0${c#c}.5Z $t"; done;;
            stop) shift 2; [ "$1" = "\(failing)" ] && { echo "Error: sem permissão" >&2; exit 1; }; rm "up/$1";;
            context) [ -e ssh ] && echo ssh://outro || echo unix:///x.sock;;
            info) [ -e remoto ] && echo Ubuntu || echo "Docker Desktop";;
            desktop) [ "$1" = restart ] && rm -f up/*; exit 0;;
            start) [ -e travado ] && { echo "Error: sem rede" >&2; exit 1; }; for c in "$@"; do touch "up/$c"; done;;
            esac
            """
        let tool = folder.appendingPathComponent("docker")
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        actions = StackActions(shell: Shell(tools: Tools(searchPath: [folder.path, "/usr/bin", "/bin"])))
    }

    var log: String { (try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "" }
    var up: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/up")) ?? []).sorted() }

    func shown(_ ids: [String]) -> DockerStack {
        DockerStack(name: "padaria", path: nil, containers: ids.map { DockerContainer(id: $0, name: $0) })
    }
}

@Suite struct StackActionTests {
    private actor Counter { var values: [Int] = []; func add(_ value: Int) { values.append(value) } }

    @Test func stopsEveryContainerAndStartsInOriginalOrder() async throws {
        let docker = try FakeDocker(["c3", "c1", "c2"]), counter = Counter()
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let ids = try await docker.actions.check(docker.shown(["c1", "c2", "c3"]), accepted: nil).map(\.id)
        #expect(ids == ["c1", "c2", "c3"])
        try await docker.actions.stop(ids) { await counter.add($0) }
        #expect(docker.up.isEmpty)
        #expect(await counter.values == [0, 1, 2, 3])
        try await docker.actions.start(ids)
        #expect(docker.up == ["c1", "c2", "c3"])
        #expect(docker.log.contains("start c1 c2 c3\n"))
    }

    @Test func refusesStackThatChangedSinceTheScreen() async throws {
        let docker = try FakeDocker(["c1", "c2"])
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        await #expect(throws: ActionError("os containers mudaram, confira de novo")) { try await docker.actions.check(docker.shown(["c1"]), accepted: nil) }
        for id in docker.up { try FileManager.default.removeItem(atPath: docker.folder.path + "/up/" + id) }
        await #expect(throws: ActionError("a stack já não está no ar")) { try await docker.actions.check(docker.shown(["c1", "c2"]), accepted: nil) }
        #expect(try !String(contentsOf: docker.folder.appendingPathComponent("log"), encoding: .utf8).contains("stop"))
    }

    @Test func refusesWhenDockerDoesNotDescribeEveryContainer() async throws {
        let docker = try FakeDocker(["c1", "c2"], silent: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        await #expect(throws: ActionError("o Docker não deu os detalhes de todos os containers, tente de novo")) { try await docker.actions.check(docker.shown(["c1", "c2"]), accepted: nil) }
        #expect(docker.up == ["c1", "c2"])
    }

    /// O Docker apaga ao parar o que nasceu com `--rm`, então não há como subir de novo.
    @Test func temporaryContainersAskFirstAndStayOutOfTheUndo() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2"), question = "1 container temporário será apagado ao parar. Parar mesmo assim?"
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let actions = Actions(shell: docker.actions.shell, history: History(directory: docker.folder.appendingPathComponent("dados")))
        let shown = ActionTarget.stack(docker.shown(["c1", "c2"]))
        await #expect(throws: ActionError(question, needsConfirmation: true)) { try await actions.perform(shown, accepted: nil, progress: { _ in }) }
        #expect(docker.up == ["c1", "c2"])
        let said = Said()
        let entry = try await actions.perform(shown, accepted: question) { await said.add($0) }
        // Container que demora a sair não pode deixar a linha em "Conferindo".
        #expect(await said.texts == ["Parando, 0 de 2", "Parando, 1 de 2", "Parando, 2 de 2"])
        #expect(entry.undo == .startStack(containers: ["c1"]) && docker.up.isEmpty)
    }

    /// Pergunta, espera, confirma e desfaz pela linha, como na tela.
    @Test @MainActor func monitorAsksConfirmsAndUndoes() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let defaults = try testDefaults()
        let monitor = RondaMonitor(
            builder: SnapshotBuilder(roots: [docker.folder.path + "/nada"], shell: docker.actions.shell), defaults: defaults,
            history: History(directory: docker.folder.appendingPathComponent("dados"))
        )
        let stacks = try #require(await DockerCollector.collect(shell: docker.actions.shell))
        let memory = SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal)
        monitor.present(Snapshot(generatedAt: .distantFuture, memory: memory, projects: [Project(name: "p", path: "/p", sessions: [], stacks: stacks, worktrees: [])], repeatedCommands: [], orphans: [], warnings: []))
        let row = try #require(monitor.board?.groups.first?.rows.first)
        func settled() async throws -> RondaMonitor.Activity? {
            for _ in 0..<100 where monitor.activities[row.id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
            return monitor.activities[row.id]
        }

        monitor.act(on: row.id)
        #expect(monitor.activities[row.id] == .confirming("1 container temporário será apagado ao parar. Parar mesmo assim?"))
        #expect(docker.up == ["c1", "c2"])
        monitor.dismiss(row.id)
        // Sem pergunta na tela, confirmar não faz nada.
        monitor.confirm(row.id)
        #expect(monitor.activities.isEmpty)

        monitor.act(on: row.id)
        monitor.confirm(row.id)
        guard case .done(let text, let entry?) = try await settled() else { Issue.record("não terminou"); return }
        #expect(text == "Stack parada" && docker.up.isEmpty)
        // Fica sabendo o que fez com o item mesmo depois que o aviso sai da linha.
        monitor.dismiss(row.id)
        for _ in 0..<100 where monitor.outcome(of: row.id) == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(monitor.outcome(of: row.id)?.id == entry.id)
        let stuck = docker.folder.appendingPathComponent("travado")
        try Data().write(to: stuck)
        monitor.undo(entry, on: row.id)
        #expect(try await settled() == .failed("Error: sem rede. Dá para tentar de novo pelo Histórico"))
        try FileManager.default.removeItem(at: stuck)
        monitor.undo(entry, on: row.id)
        #expect(try await settled() == .done("No ar de novo", undo: nil))
        #expect(docker.up == ["c1"])
        for _ in 0..<100 where monitor.outcome(of: row.id) != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(monitor.outcome(of: row.id) == nil)
    }

    /// Clicar abre a stack e a sessão, e parar um container deixa o outro no ar.
    @Test @MainActor func openRowStopsOneContainerAndTellsTheStory() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let monitor = RondaMonitor(
            builder: SnapshotBuilder(roots: [docker.folder.path + "/nada"], shell: docker.actions.shell), defaults: try testDefaults(),
            history: History(directory: docker.folder.appendingPathComponent("dados"))
        )
        monitor.readConversation = { _ in SessionStory(subject: "Login") }
        let stacks = try #require(await DockerCollector.collect(shell: docker.actions.shell))
        let session = AgentSession(pid: 1, agent: .claude, cwd: "/p", startedAt: .distantPast, memoryBytes: 1, processCount: 1)
        let memory = SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal)
        monitor.present(Snapshot(generatedAt: .distantFuture, memory: memory, projects: [Project(name: "p", path: "/p", sessions: [session], stacks: stacks, worktrees: [])], repeatedCommands: [], orphans: [], warnings: []))
        func row(_ kind: Board.Row.Kind) -> Board.Row? { monitor.board?.groups.flatMap { $0.rows + $0.quiet }.first { $0.kind == kind } }

        let opened = try #require(row(.session))
        monitor.toggle(opened)
        for _ in 0..<100 where monitor.stories[opened.id]?.isReading != false { try await Task.sleep(for: .milliseconds(20)) }
        #expect(monitor.stories[opened.id]?.story?.subject == "Login")
        monitor.toggle(opened)
        #expect(monitor.stories.isEmpty && !monitor.isOpen(opened))

        let stack = try #require(row(.stack))
        #expect(stack.opens && stack.parts.isEmpty)
        monitor.toggle(stack)
        let part = try #require(row(.stack)?.parts.first { $0.id == "container|c1" })
        monitor.act(on: part.id)
        #expect(monitor.activities[part.id]?.isQuestion == true && docker.up == ["c1", "c2"])
        monitor.confirm(part.id)
        for _ in 0..<100 where monitor.activities[part.id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
        guard case .done(_, let entry?) = monitor.activities[part.id] else { Issue.record("não terminou"); return }
        #expect(docker.up == ["c2"] && entry.undo == .startStack(containers: ["c1"]))
    }

    /// A pergunta aceita precisa descrever o que para agora, e não o que havia quando ela apareceu.
    @Test func endingDockerReadsTheContainersAgain() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2"), process = Process()
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let started = try #require(ProcessCollector.startDate(of: process.processIdentifier))
        var shown = MachineApp(pid: process.processIdentifier, name: "Docker", path: "/Applications/Docker.app", startedAt: started, memoryBytes: 1, processCount: 1, canQuit: true)
        shown.containers = 1
        let actions = AppActions(shell: docker.actions.shell), old = try #require(shown.quittingWarning)
        let now = "Para 2 containers. 1 container temporário será apagado, e para voltar é preciso abrir o Docker e subir as stacks. Encerrar mesmo assim?"
        await #expect(throws: ActionError(now, needsConfirmation: true)) { try await actions.check(shown, accepted: old) }
        #expect(!docker.log.contains("desktop"))
        try await actions.quit(actions.check(shown, accepted: now))
        #expect(docker.log.hasSuffix("desktop stop\n"))
    }

    /// Reiniciar sobe de novo só o que é permanente, na ordem em que estava. Parando no meio, o histórico guarda como subir.
    @Test(arguments: [false, true]) func restartingDockerBringsTheContainersBack(isStuck: Bool) async throws {
        let docker = try FakeDocker(["c3", "c1", "c2"], temporary: "c2"), process = Process()
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let started = try #require(ProcessCollector.startDate(of: process.processIdentifier))
        let shown = MachineApp(pid: process.processIdentifier, name: "Docker", path: "/Applications/Docker.app", startedAt: started, memoryBytes: 1, processCount: 1, canQuit: true)
        let history = History(directory: docker.folder.appendingPathComponent("dados"))
        var actions = Actions(shell: docker.actions.shell, history: history)
        actions.apps.patience = 1
        let question = "3 containers param e sobem de novo, menos 1 temporário, que será apagado. Quem depende deles espera enquanto isso. Reiniciar mesmo assim?"
        await #expect(throws: ActionError(question, needsConfirmation: true)) { try await actions.perform(.restartDocker(shown), accepted: shown.restartingWarning) { _ in } }
        try Data().write(to: docker.folder.appendingPathComponent("remoto"))
        await #expect(throws: ActionError("o comando docker está apontado para outra máquina, e não para o Docker deste Mac")) { try await actions.perform(.restartDocker(shown), accepted: question) { _ in } }
        try FileManager.default.moveItem(at: docker.folder.appendingPathComponent("remoto"), to: docker.folder.appendingPathComponent("ssh"))
        await #expect(throws: ActionError("o comando docker está apontado para outra máquina, e não para o Docker deste Mac")) { try await actions.perform(.restartDocker(shown), accepted: question) { _ in } }
        try FileManager.default.removeItem(at: docker.folder.appendingPathComponent("ssh"))
        #expect(!docker.log.contains("desktop"))
        if isStuck {
            try Data().write(to: docker.folder.appendingPathComponent("travado"))
            await #expect(throws: ActionError("o Docker reiniciou, mas nem todos os containers subiram: Error: sem rede")) { try await actions.perform(.restartDocker(shown), accepted: question) { _ in } }
            let entry = try #require(await history.entries().first)
            #expect(entry.undo == .startStack(containers: ["c1", "c3"]) && entry.canUndo)
        } else {
            #expect(try await actions.perform(.restartDocker(shown), accepted: question) { _ in }.undo == .none)
            #expect(docker.up == ["c1", "c3"] && docker.log.contains("desktop restart\n") && docker.log.contains("start c1 c3\n"))
        }
    }

    @Test func dockerWithoutTheDetailsOfEveryContainerIsNotEnded() async throws {
        let docker = try FakeDocker(["c1", "c2"], silent: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let containers = try #require(await DockerCollector.collect(shell: docker.actions.shell)).flatMap(\.containers)
        #expect(MachineApp(pid: 1, name: "Docker", path: "/Applications/Docker.app", startedAt: Date(), memoryBytes: 1, processCount: 1).holding(containers) == nil)
    }

    @Test func partialFailureSaysHowManyAndWhy() async throws {
        let docker = try FakeDocker(["c1", "c2"], failing: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        await #expect(throws: ActionError("1 de 2 não pararam: Error: sem permissão")) { try await docker.actions.stop(["c1", "c2"]) { _ in } }
        #expect(docker.up == ["c2"])
    }
}

@Suite struct SessionActionTests {
    private func process(_ pid: Int32, _ parent: Int32, _ arguments: [String]) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: arguments[0], arguments: arguments, cwd: "/p", startedAt: Date(timeIntervalSince1970: 1), memoryBytes: 1)
    }

    /// Caso real de 30/12/2026: o daemon é filho de uma sessão comum e sustenta outra em segundo plano.
    @Test func closingASessionKeepsTheDaemonAndOtherSessions() throws {
        let processes = [
            process(10, 1, ["/bin/zsh"]), process(20, 10, ["claude"]), process(21, 20, ["node", "/x/mcp.js"]), process(22, 21, ["/bin/sh"]),
            process(30, 20, ["claude", "daemon", "run"]), process(31, 30, ["claude", "bg-pty-host"]), process(32, 31, ["claude"]),
            process(40, 20, ["/bin/zsh"]), process(41, 40, ["claude"]), process(42, 40, ["/bin/sleep"]),
        ]
        let targets = try SessionActions.targets(of: 20, in: processes, sessionPids: [20, 32, 41], own: 99)
        #expect(Set(targets.map(\.pid)) == [20, 21, 22, 42])
    }

    @Test func neverClosesWhatHoldsTheRondaItself() throws {
        let processes = [process(20, 1, ["claude"]), process(21, 20, ["/bin/zsh"]), process(99, 21, ["Ronda"])]
        #expect(throws: ActionError("a Ronda foi aberta por esta sessão")) { try SessionActions.targets(of: 20, in: processes, sessionPids: [20], own: 99) }
    }

    @Test func warnsBeforeInterruptingWork() {
        var session = AgentSession(pid: 1, agent: .claude, startedAt: .now, memoryBytes: 1, processCount: 1)
        session.isResumable = true
        #expect(session.closingWarning == nil)
        session.status = "waiting"
        #expect(session.closingWarning == "Está esperando você. Fechar mesmo assim?")
        session.isResumable = false
        #expect(session.closingWarning == "Está esperando você. A conversa não pode ser retomada pela Ronda. Encerrar mesmo assim?")
    }

    private let id = "0b8f7c1e-3f55-4c0e-9a41-3f1f6f0c2d11"

    @Test func resumeUsesTheAccountOfTheSession() {
        let main = SessionTicket(sessionId: id, cwd: "/p/it's", configDir: "/Users/k/.claude")
        #expect(SessionActions.resumeCommand(main) == "cd '/p/it'\\''s' && unset CLAUDE_CONFIG_DIR && claude --resume \(id)")
        let other = SessionTicket(sessionId: id, cwd: "/p", configDir: "/Users/k/.claude-trabalho")
        #expect(SessionActions.resumeCommand(other) == "cd '/p' && if type claude-trabalho >/dev/null 2>&1; then claude-trabalho --resume \(id); else CLAUDE_CONFIG_DIR='/Users/k/.claude-trabalho' claude --resume \(id); fi")
    }

    @Test func resumeRefusesAnythingThatCouldBecomeACommand() {
        for ticket in [
            SessionTicket(sessionId: "x; rm -rf ~", cwd: "/p", configDir: "/k/.claude"),
            SessionTicket(sessionId: id, cwd: "/p\nrm", configDir: "/k/.claude"),
            SessionTicket(sessionId: id, cwd: "/p", configDir: "/k/.claude-$(x)"),
            SessionTicket(sessionId: id, cwd: "p", configDir: "/k/.claude"),
        ] { #expect(SessionActions.resumeCommand(ticket) == nil) }
    }

    @Test func resumeCommandRunsWithTheShortcutWhenItExists() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ticket = SessionTicket(sessionId: id, cwd: folder.path, configDir: folder.path + "/.claude-trabalho")
        let command = try #require(SessionActions.resumeCommand(ticket))
        let fake = "claude() { echo \"direto $CLAUDE_CONFIG_DIR $*\"; }\n"
        let shell = Shell()
        let without = try await shell.run(path: "/bin/zsh", ["-fc", fake + command])
        #expect(without.trimmed == "direto \(folder.path)/.claude-trabalho --resume \(id)")
        let with = try await shell.run(path: "/bin/zsh", ["-fc", fake + "claude-trabalho() { echo \"atalho $*\"; }\n" + command])
        #expect(with.trimmed == "atalho --resume \(id)")
    }

    /// Árvore de verdade, com um filho que ignora o TERM, montada só com processos do próprio teste.
    @Test func closesTheWholeTreeEvenWhenAChildIgnoresTheSignal() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appendingPathComponent("claude")
        try FileManager.default.createSymbolicLink(at: binary, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        let root = Process()
        root.executableURL = binary
        root.arguments = ["-c", "/bin/sh -c 'trap \"\" TERM; while :; do sleep 1; done' & sleep 60 & wait"]
        root.standardOutput = FileHandle.nullDevice
        root.standardError = FileHandle.nullDevice
        try root.run()
        // Se o teste falhar no meio, nada do que ele abriu pode sobrar.
        defer { for item in ProcessTree(ProcessCollector.collect()).subtree(of: root.processIdentifier) { kill(item.pid, SIGKILL) } }
        try await Task.sleep(for: .milliseconds(400))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        let started = try #require(ProcessCollector.startDate(of: root.processIdentifier)).timeIntervalSince1970 * 1000
        try Data("{\"pid\":\(root.processIdentifier),\"startedAt\":\(started),\"status\":\"idle\"}".utf8)
            .write(to: folder.appendingPathComponent("sessions/1.json"))
        let actions = SessionActions(shell: Shell(), configDirs: { [folder.path] })
        let files = SessionCollector.readFiles(configDirs: [folder.path])
        let shown = try #require(SessionCollector.collect(processes: ProcessCollector.collect(), files: files).sessions.first { $0.pid == root.processIdentifier })
        let tree = ProcessTree(ProcessCollector.collect()).subtree(of: root.processIdentifier)
        #expect(tree.count >= 3)
        #expect(throws: ActionError("Deixou 1 comando aberto. A conversa não pode ser retomada pela Ronda. Encerrar mesmo assim?", needsConfirmation: true)) { try actions.check(shown, accepted: nil) }
        // Aceitou outro aviso: a situação mudou, então pergunta de novo.
        #expect(throws: ActionError.self) { try actions.check(shown, accepted: "Está esperando você. Encerrar mesmo assim?") }
        try await actions.close(actions.check(shown, accepted: shown.closingWarning))
        #expect(tree.allSatisfy { ProcessCollector.startDate(of: $0.pid) != $0.startedAt })
        #expect(throws: ActionError("a sessão já foi encerrada")) { try actions.check(shown, accepted: nil) }
    }

    @Test func backgroundSessionIsClosedByClaudeInItsOwnAccount() async throws {
        let folder = try scratch(), account = folder.path + "/.claude-teste"
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let tool = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho \"$CLAUDE_CONFIG_DIR $*\" > \(folder.path)/log\nkill \(process.processIdentifier)\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        var session = AgentSession(pid: process.processIdentifier, agent: .claude, startedAt: try #require(ProcessCollector.startDate(of: process.processIdentifier)), memoryBytes: 1, processCount: 1)
        session.kind = "bg"
        session.jobId = "abc123"
        session.configDir = account
        try await SessionActions(shell: Shell(tools: Tools(searchPath: [folder.path, "/bin"])), configDirs: { [] }).close(session)
        #expect(try String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8) == "\(account) stop abc123\n")
    }
}
