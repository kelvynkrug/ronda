import Foundation
import Testing
@testable import RondaEngine

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func session(_ pid: Int32, in folder: String, status: String = "idle", holds: String? = nil) -> AgentSession {
    var session = AgentSession(pid: pid, agent: .claude, cwd: folder, startedAt: now, memoryBytes: 100, processCount: 1)
    session.name = "s\(pid)"
    session.status = status
    session.isResumable = true
    session.backgroundSession = holds
    return session
}

private func stack(_ name: String, at path: String) -> DockerStack {
    DockerStack(name: name, path: path, containers: [DockerContainer(id: name, name: name, startedAt: now, memoryBytes: 10)])
}

private func worktree(_ name: String, _ state: WorktreeState, ignored: [String] = [], inside: Int = 0, loose: Int = 0) -> Worktree {
    Worktree(path: "/w/" + name, repository: "/p", branch: name, state: state, looseFiles: loose, ignoredFiles: ignored, processesInside: inside, createdAt: now - 200_000)
}

private func project(_ sessions: [AgentSession] = [], _ stacks: [DockerStack] = [], _ worktrees: [Worktree]) -> Project {
    Project(name: "p", path: "/p", sessions: sessions, stacks: stacks, worktrees: worktrees)
}

private func board(_ projects: [Project], batches: [Batch] = [], previous: Board? = nil) -> Board {
    let memory = SystemMemory(totalBytes: 48, usedBytes: 20, swapUsedBytes: 0, pressure: .normal)
    return Board(
        Snapshot(generatedAt: now, memory: memory, projects: projects, repeatedCommands: [], orphans: [], warnings: []),
        batches: Dictionary(uniqueKeysWithValues: batches.map { ($0.id, $0) }), previous: previous
    )
}

@Suite struct TaskBundleTests {
    @Test func bundlesWhatHangsOnAFinishedWorktree() throws {
        var done = worktree("a", .doneInUse, inside: 3)
        done.pullRequest = MergedPullRequest(number: 12, mergedAt: now - 2 * 86_400)
        let project = project([session(1, in: "/w/a/src"), session(2, in: "/w/ab"), session(3, in: "/p")], [stack("x", at: "/w/a"), stack("y", at: "/p")], [done])
        let task = try #require(project.task(done, now: now))
        #expect(task.steps.map(\.title) == ["s1", "x", "a"])
        #expect(task.note == "Tarefa concluída · PR #12 mergeado há 2 d")

        // O cartão substitui as linhas dos itens que ele mostra.
        let group = board([project]).groups[0]
        #expect(group.tasks.map(\.id) == [task.id] && group.notice?.text == "1 pode sair" && group.notice?.isSafe == true)
        #expect((group.rows + group.quiet).map(\.title).sorted() == ["s2", "s3", "y"])
    }

    @Test func noTaskWithoutProofOrWithoutSomethingOpen() {
        let inside = [session(1, in: "/w/a")]
        for state in WorktreeState.allCases where state != .dead && state != .doneInUse {
            #expect(project(inside, [], [worktree("a", state)]).task(worktree("a", state), now: now) == nil)
        }
        #expect(project([], [], [worktree("a", .dead)]).task(worktree("a", .dead), now: now) == nil)
        // Processo que não é sessão nem stack: a Ronda não sabe encerrar.
        #expect(project([], [], [worktree("a", .doneInUse, inside: 1)]).task(worktree("a", .doneInUse, inside: 1), now: now) == nil)
        #expect(project([session(1, in: "/w/a", holds: "outra")], [], [worktree("a", .doneInUse)]).task(worktree("a", .doneInUse), now: now) == nil)
    }

    @Test func closingAProjectLeavesWhatIsNotSafe() throws {
        let project = project(
            [session(1, in: "/p"), session(2, in: "/p", status: "busy"), session(3, in: "/p", holds: "bg"), session(4, in: "/w/livre"), session(5, in: "/w/ocupada", status: "waiting")],
            [stack("x", at: "/p")],
            [
                worktree("morta", .dead), worktree("vazia", .empty), worktree("comenv", .dead, ignored: [".env"]), worktree("livre", .doneInUse, inside: 1),
                worktree("ocupada", .doneInUse, inside: 1), worktree("servidor", .doneInUse, inside: 1), worktree("solta", .uncommitted, loose: 2),
                worktree("viva", .alive), worktree("estranha", .unknown),
            ]
        )
        let closing = try #require(project.closing(at: now))
        #expect(closing.steps.map(\.title) == ["s1", "s4", "x", "morta", "vazia", "livre"])
        #expect(!closing.hasRisk)
        #expect(closing.left.map { $0.title + ": " + $0.reason } == [
            "s2: está trabalhando agora", "s3: mantém outra sessão aberta", "s5: está esperando você", "comenv: 1 arquivo fora do git",
            "ocupada: em uso", "servidor: em uso", "solta: 2 arquivos soltos", "viva: commits fora da main", "estranha: estado desconhecido",
        ])
        #expect(Project(name: "Sem projeto", path: nil, sessions: [session(1, in: "/"), session(2, in: "/")], stacks: [], worktrees: []).closing(at: now) == nil)
        #expect(self.project([session(1, in: "/p")]).closing(at: now) == nil)
    }

    private func project(_ sessions: [AgentSession]) -> Project { Project(name: "p", path: "/p", sessions: sessions, stacks: [], worktrees: []) }
    private func project(_ sessions: [AgentSession], _ stacks: [DockerStack], _ worktrees: [Worktree]) -> Project {
        Project(name: "p", path: "/p", sessions: sessions, stacks: stacks, worktrees: worktrees)
    }

    /// O item some da máquina durante a ação, mas o cartão fica no lugar para mostrar o resultado.
    @Test func runningCardStaysAfterTheProjectIsGone() throws {
        let done = worktree("a", .doneInUse), before = project([session(1, in: "/w/a")], [], [done])
        let first = board([before])
        var task = try #require(first.groups[0].tasks.first)
        task.phase = .running
        #expect(board([before], batches: [task], previous: first).groups[0].tasks == [task])
        let gone = board([], batches: [task], previous: first)
        #expect(gone.groups.map(\.title) == ["p"] && gone.groups[0].tasks == [task])
        // O que falhou volta para a lista, com o botão dele.
        task.steps[0].state = .failed("x")
        task.steps[1].state = .notRun
        #expect(board([before], batches: [task], previous: first).groups[0].rows.count + board([before], batches: [task], previous: first).groups[0].quiet.count == 2)
    }
}

@Suite struct IdleTerminalTests {
    private func process(_ pid: Int32, _ parent: Int32, _ arguments: String...) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: arguments[0], arguments: arguments, cwd: "/w", startedAt: now, memoryBytes: 1)
    }

    /// Terminal real de 30/12/2026, com o inshellisense entre os dois shells.
    @Test func promptWithNothingRunningIsIdle() {
        let terminal = [process(1, 0, "-/bin/zsh", "-l"), process(2, 1, "node", "/n/bin/is", "-s", "zsh", "--login"), process(3, 2, "/n/inshellisense-darwin-arm64", "-s", "zsh"), process(4, 3, "zsh", "--login")]
        let tree = ProcessTree(terminal), idle = tree.idleTerminals()
        #expect(idle == [1, 2, 3, 4])
        #expect(tree.openTerminals(idle).map(\.pid) == [1])
        let busy = ProcessTree(terminal + [process(5, 4, "vim", "x")])
        #expect(busy.idleTerminals().isEmpty)
        #expect(busy.idleTerminals(closing: [5]) == [1, 2, 3, 4])
    }

    @Test func shellRunningAScriptIsWork() {
        for arguments in [["zsh", "-c", "while :; do :; done"], ["bash", "build.sh"], ["/bin/zsh", "-lc", "x"], ["sh", "-s"], ["node", "servidor.js"]] {
            let one = ProcessSample(pid: 1, parent: 0, path: arguments[0], arguments: arguments, cwd: "/w", startedAt: now, memoryBytes: 1)
            #expect(ProcessTree([one]).idleTerminals().isEmpty, "\(arguments)")
        }
    }
}

/// Tarefa de verdade em pasta temporária: worktree mergeada, uma "sessão" que é um shell nosso e um Docker de mentira.
private final class TaskBench {
    let box: GitSandbox
    let actions: Actions
    let process = Process()
    let task: Batch
    var isSessionAlive: Bool { process.isRunning }
    var isStackUp: Bool { FileManager.default.fileExists(atPath: box.root + "/up") }
    var trashed: String { box.root + "/lixeira/wt" }

    init() async throws {
        box = try await GitSandbox()
        let root = PathMatch.canonical(box.root), id = UUID().uuidString.lowercased()
        try box.write("f.txt", "a\nmudou\nc\n", in: box.worktree)
        try await box.commitAll("trabalho", in: box.worktree)
        try await box.squashMerge()
        try box.write("docker", """
            #!/bin/sh
            case $1 in
            ps) [ -e \(root)/up ] && echo '{"id":"c1","name":"c1","project":"tarefa","workingDir":"\(root)/wt","supabaseDir":""}'; exit 0;;
            inspect) echo "c1 2026-12-29T10:00:00.5Z false";;
            stop) [ -e \(root)/travado ] && { echo "Error: travado" >&2; exit 1; }; rm \(root)/up;;
            esac
            """, in: root + "/bin")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/bin/docker")
        try box.write("up", "", in: root)
        try FileManager.default.createDirectory(atPath: root + "/lixeira", withIntermediateDirectories: true)

        try FileManager.default.createSymbolicLink(atPath: root + "/claude", withDestinationPath: "/bin/sh")
        process.executableURL = URL(fileURLWithPath: root + "/claude")
        process.arguments = ["-c", "sleep 60 & wait"]
        process.currentDirectoryURL = URL(fileURLWithPath: root + "/wt")
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let pid = process.processIdentifier, started = try #require(ProcessCollector.startDate(of: pid)).timeIntervalSince1970 * 1000
        let account = root + "/.claude"
        try box.write("1.json", "{\"pid\":\(pid),\"startedAt\":\(started),\"status\":\"idle\",\"sessionId\":\"\(id)\",\"cwd\":\"\(root)/wt\",\"name\":\"trabalho\"}", in: account + "/sessions")
        try box.write(id + ".jsonl", "", in: account + "/projects/" + String((root + "/wt").map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }))

        let shell = Shell(tools: Tools(searchPath: [root + "/bin", "/opt/homebrew/bin", "/usr/bin", "/bin"]))
        var trees = WorktreeActions(shell: shell, registries: URL(fileURLWithPath: root + "/registros"))
        trees.configDirs = { [account] }
        trees.patience = 1
        trees.moveToTrash = { path in
            try FileManager.default.moveItem(atPath: path, toPath: root + "/lixeira/wt")
            return root + "/lixeira/wt"
        }
        var all = Actions(shell: shell, history: History(directory: URL(fileURLWithPath: root + "/dados")), worktrees: trees)
        all.sessions.configDirs = { [account] }
        actions = all

        let list = try await box.entry(), facts = try await box.facts()
        let shown = Worktree(path: PathMatch.canonical(list.path), repository: root + "/repo", branch: facts.branch, head: facts.head, state: .doneInUse, looseFiles: 0, ignoredFiles: [], processesInside: 1)
        let sessions = SessionCollector.collect(processes: ProcessCollector.collect(), files: SessionCollector.readFiles(configDirs: [account])).sessions.filter { $0.pid == pid }
        let stacks = try #require(await DockerCollector.collect(shell: shell))
        task = try #require(Project(name: "repo", path: root + "/repo", sessions: sessions, stacks: stacks, worktrees: [shown]).task(shown, now: Date()))
    }

    deinit { for item in ProcessTree(ProcessCollector.collect()).subtree(of: process.processIdentifier) where process.isRunning { kill(item.pid, SIGKILL) } }
}

@Suite struct CloseTaskTests {
    @Test func closesEverythingInOrderAndEachStepCanBeUndone() async throws {
        let bench = try await TaskBench()
        #expect(bench.task.steps.map(\.kind) == [.session, .stack, .worktree] && !bench.task.hasRisk)
        let end = await bench.actions.run(bench.task) { _ in }
        guard case .done(let text) = end.phase else { Issue.record("\(end.phase) \(end.steps.map(\.state))"); return }
        #expect(text.hasPrefix("Tarefa fechada"))
        #expect(!bench.isSessionAlive && !bench.isStackUp && FileManager.default.fileExists(atPath: bench.trashed))
        let entries = try await bench.actions.history.entries()
        #expect(entries.map(\.detail).map { $0.prefix(8) } == ["Na Lixei", "Stack pa", "Fechada "])
        #expect(entries.filter { !$0.canUndo }.isEmpty)
        _ = try await bench.actions.undo(entries[0])
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
    }

    /// Fechar a sessão para depois não conseguir apagar a pasta seria à toa.
    @Test func touchesNothingWhenTheWorktreeWouldBeRefused() async throws {
        let bench = try await TaskBench()
        try bench.box.write("novo.txt", "x", in: bench.box.worktree)
        let end = await bench.actions.run(bench.task) { _ in }
        #expect(end.phase == .failed("Nada foi feito: agora tem 1 arquivo solto"))
        #expect(bench.isSessionAlive && bench.isStackUp)
        #expect(try await bench.actions.history.entries().isEmpty)

        try FileManager.default.removeItem(atPath: bench.box.worktree + "/novo.txt")
        _ = try await bench.box.shell.run(path: "/bin/sh", ["-c", "(exec /bin/sleep 15) >/dev/null 2>&1 &"], cwd: bench.box.worktree)
        let refused = await bench.actions.run(bench.task) { _ in }
        #expect(refused.phase == .failed("Nada foi feito: há processo aberto nela: sleep"))
        #expect(bench.isSessionAlive && bench.isStackUp)
    }

    @Test func stopsAtTheFirstError() async throws {
        let bench = try await TaskBench()
        try bench.box.write("travado", "", in: bench.box.root)
        let end = await bench.actions.run(bench.task) { _ in }
        #expect(end.phase == .failed("1 de 3 feitos. Dá para desfazer no Histórico"))
        #expect(end.steps[1].state == .failed("1 de 1 não pararam: Error: travado") && end.steps[2].state == .notRun)
        #expect(FileManager.default.fileExists(atPath: bench.box.worktree))
    }

    @Test @MainActor func monitorKeepsTheChoiceOfOpenSections() throws {
        let defaults = try testDefaults()
        let first = RondaMonitor(defaults: defaults)
        #expect(first.isExpanded("/p", default: true) && !first.isExpanded("/q", default: false))
        first.setExpanded("/p", false)
        #expect(!RondaMonitor(defaults: defaults).isExpanded("/p", default: true))
    }
}
