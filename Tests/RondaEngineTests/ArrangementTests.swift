import Foundation
import Testing
@testable import RondaEngine

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600

private func session(_ pid: Int32, _ agent: AgentSession.Agent = .claude, memory: UInt64, cpu: Double = 0, idle: Double = 1) -> AgentSession {
    var session = AgentSession(pid: pid, agent: agent, cwd: "/p", startedAt: now - 90 * hour, memoryBytes: memory, processCount: 1)
    session.name = "s\(pid)"
    session.cpuPercent = cpu
    session.status = "idle"
    session.lastActivity = now - idle * hour
    session.isResumable = true
    return session
}

private func app(_ name: String, memory: UInt64, bundleId: String? = nil, canQuit: Bool = true, sessions: Int = 0) -> MachineApp {
    MachineApp(pid: Int32(name.hashValue & 0xFFFF), name: name, path: "/Applications/\(name).app", bundleId: bundleId, startedAt: now, memoryBytes: memory, cpuPercent: 1, processCount: 2, canQuit: canQuit, hostedSessions: sessions)
}

private func snapshot(_ projects: [Project], apps: [MachineApp] = []) -> Snapshot {
    var snapshot = Snapshot(
        generatedAt: now, memory: SystemMemory(totalBytes: 100, usedBytes: 60, swapUsedBytes: 0, pressure: .normal),
        projects: projects, repeatedCommands: [], orphans: [], warnings: []
    )
    snapshot.apps = apps
    return snapshot
}

private func sample() -> Snapshot {
    let stack = DockerStack(name: "db", path: "/a", containers: [DockerContainer(id: "c", name: "c", startedAt: now - 30 * hour, memoryBytes: 500, cpuPercent: 0)])
    let done = Worktree(path: "/w/x", repository: "/a", branch: "x", state: .dead, looseFiles: 0, ignoredFiles: [], processesInside: 0, diskBytes: 900)
    return snapshot([
        Project(name: "a", path: "/a", sessions: [session(1, memory: 100, cpu: 9), session(2, .codex, memory: 300, idle: 50)], stacks: [stack], worktrees: [done]),
        Project(name: "b", path: "/b", sessions: [session(3, .grok, memory: 200, cpu: 1)], stacks: [], worktrees: []),
    ], apps: [app("Chrome", memory: 5000), app("ChatGPT", memory: 50, bundleId: "com.openai.codex")])
}

private func titles(_ grouping: Arrangement.Grouping, _ order: Arrangement.Order) -> [[String]] {
    Board(sample(), arrangement: Arrangement(grouping: grouping, order: order)).groups.map { [$0.title] + ($0.rows + $0.quiet).map(\.title) }
}

@Suite struct ArrangementTests {
    @Test func groupsByProviderAndKeepsTheAppsOfEachToolWithIt() {
        #expect(titles(.provider, .memory) == [
            ["Máquina", "Chrome"], ["Docker", "db"], ["Codex", "s2", "ChatGPT"], ["Grok", "s3"], ["Claude", "s1"], ["Worktrees", "x"],
        ])
    }

    @Test func ordersByWhatWasAsked() {
        #expect(titles(.none, .memory) == [["", "Chrome", "db", "s2", "s3", "s1", "ChatGPT", "x"]])
        #expect(titles(.none, .cpu)[0].prefix(2) == ["", "s1"])
        #expect(titles(.none, .disk)[0].prefix(2) == ["", "x"])
        #expect(titles(.none, .idle)[0].prefix(3) == ["", "s2", "db"])
        #expect(titles(.kind, .memory).map(\.first) == ["Apps do Mac", "Sessões de agente", "Docker", "Worktrees"])
    }

    /// Os projetos vêm antes da máquina, mesmo pesando menos: é neles que está o que dá para encerrar.
    @Test func projectsComeBeforeTheMachine() {
        #expect(titles(.project, .memory).map(\.first) == ["a", "b", "Máquina"])
    }

    @Test func rowSaysItsProjectOnlyWhenTheGroupDoesNot() {
        func detail(_ grouping: Arrangement.Grouping) -> String? {
            Board(sample(), arrangement: Arrangement(grouping: grouping)).groups.flatMap { $0.rows + $0.quiet }.first { $0.title == "s3" }?.detail
        }
        #expect(detail(.project) == "parada há 1 h · Grok" && detail(.provider) == "parada há 1 h · Grok · b")
    }

    @Test func eachMeasureHasItsOwnScale() throws {
        let board = Board(sample()), rows = board.groups.flatMap { $0.rows + $0.quiet }
        let chrome = try #require(rows.first { $0.title == "Chrome" }), tree = try #require(rows.first { $0.title == "x" })
        #expect(board.share(of: chrome) == 1 && board.share(of: tree) == 1)
        #expect(tree.value(.cpu) == nil && chrome.value(.disk) == nil && chrome.value(.cpu) == "1%")
    }

    @Test func changingTheViewSortsAgain() {
        let first = Board(sample()), other = Board(sample(), arrangement: Arrangement(grouping: .none, order: .cpu), previous: first)
        #expect(other.groups[0].rows.first?.title == "s1")
    }

    @Test func onlyTheBiggestStayVisibleAndNobodyHidesAlone() {
        func group(_ count: Int32) -> Board.Group {
            Board(snapshot([Project(name: "a", path: "/a", sessions: (1...count).map { session($0, memory: UInt64($0)) }, stacks: [], worktrees: [])]), arrangement: Arrangement(grouping: .provider)).groups[0]
        }
        #expect(group(9).quiet.isEmpty && group(12).rows.count == 8 && group(12).quietSummary == "mais 4 itens")
    }

    @Test func activeProjectBatchStaysVisibleInOtherViews() throws {
        var closing = try #require(sample().projects[0].closing(at: now))
        closing.phase = .running
        let board = Board(sample(), arrangement: Arrangement(grouping: .provider), batches: [closing.id: closing])
        #expect(board.cards == [closing])
        #expect(!board.groups.flatMap(\.rows).contains { $0.title == "db" })
    }

    @Test func finishedTaskIsOfferedInEveryView() throws {
        var data = sample()
        data.projects[0].sessions[1].cwd = "/w/x"
        data.projects[0].worktrees[0].state = .doneInUse
        let task = try #require(Board(data).groups[0].tasks.first)
        for grouping in [Arrangement.Grouping.provider, .kind, .none] {
            let board = Board(data, arrangement: Arrangement(grouping: grouping))
            #expect(board.cards == [task] && !board.groups.flatMap { $0.rows + $0.quiet }.contains { ["s2", "x"].contains($0.title) })
        }
    }

    @Test @MainActor func choiceSurvivesRestart() throws {
        let defaults = try testDefaults()
        let first = RondaMonitor(defaults: defaults)
        #expect(first.arrangement == Arrangement())
        first.arrange(by: .provider)
        first.arrange(order: .cpu)
        #expect(RondaMonitor(defaults: defaults).arrangement == Arrangement(grouping: .provider, order: .cpu))
    }
}

@Suite struct SweepTests {
    /// Projeto em que ninguém trabalha há mais de um dia.
    private func resting() -> Snapshot {
        var data = sample()
        data.projects[0].sessions.removeFirst()
        return data
    }

    @Test func offersOnlyWhatIsIdleAndSafe() throws {
        var data = resting()
        data.projects[0].sessions.append(session(4, memory: 10, idle: 60))
        data.projects[0].sessions[1].isResumable = false
        let sweep = try #require(Board(data).sweep)
        #expect(sweep.steps.map(\.title) == ["s2", "db", "x"] && sweep.left.map(\.title) == ["s4"])
        #expect(sweep.note == "1 sessão, 1 stack e 1 worktree")
        #expect(sweep.freed == (800, 900))
        #expect(Board(snapshot([], apps: [app("Chrome", memory: 1)])).sweep == nil)
    }

    @Test func itemsUnderReviewLeaveTheList() throws {
        var sweep = try #require(Board(resting()).sweep)
        sweep.phase = .confirming
        let board = Board(resting(), batches: [sweep.id: sweep])
        #expect(board.sweep == sweep && !board.groups.flatMap { $0.rows + $0.quiet }.contains { ["s2", "db", "x"].contains($0.title) })
    }

    /// A stack no ar há dias pode ser o banco de quem está trabalhando agora.
    @Test func stackOfAProjectInUseIsNotOffered() throws {
        var data = sample()
        data.projects[0].sessions[0].lastActivity = now - 50 * hour
        #expect(data.sweep?.steps.map(\.title).contains("db") == true)
        data.projects[0].stacks[0].containers[0].cpuPercent = 80
        #expect(data.sweep?.steps.map(\.title).contains("db") == false)
        data.projects[0].stacks[0].containers[0].cpuPercent = 0
        data.projects[0].sessions[0].status = "busy"
        #expect(data.sweep?.steps.map(\.title).contains("db") == false)
        let row = try #require(Board(data).groups[0].rows.first { $0.title == "db" })
        #expect(row.action?.isRecommended == false && row.tone == .live)
    }

    @Test func freshWorktreeIsNotALeftover() {
        var data = sample()
        data.projects[0].worktrees[0].state = .empty
        #expect(data.sweep?.steps.contains { $0.kind == .worktree } == false)
        data.projects[0].worktrees[0].createdAt = now - hour
        #expect(data.sweep?.steps.contains { $0.kind == .worktree } == false)
        data.projects[0].worktrees[0].createdAt = now - 30 * hour
        #expect(data.sweep?.steps.contains { $0.kind == .worktree } == true)
    }

    @Test func freshWorktreeIsNotSuggestedAnywhere() throws {
        var data = resting()
        data.projects[0].worktrees[0].state = .empty
        data.projects[0].worktrees[0].createdAt = now - 60
        let group = Board(data).groups[0], row = try #require(group.quiet.first { $0.title == "x" })
        #expect(row.action?.isRecommended == false && row.detail == "criada há pouco · ainda sem commit")
        #expect(group.closing?.left.map(\.reason) == ["criada há pouco"] && Baseline.record(for: data).worktrees == 0)
    }

    /// A sessão voltou a ser usada depois da confirmação: o banco do projeto dela também fica.
    @Test func stackStaysWhenTheSessionOfItsProjectDoes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-teste-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var data = resting()
        data.projects[0].worktrees = []
        let end = await Actions(shell: Shell(tools: Tools(searchPath: [])), history: History(directory: folder)).run(try #require(data.sweep)) { _ in }
        #expect(end.steps.map(\.state) == [.failed("a sessão já foi encerrada"), .failed("uma sessão do projeto continua aberta")])
    }

    @Test func worktreeFollowsTheSessionThatIsInIt() throws {
        var data = resting()
        data.projects[0].sessions[0].cwd = "/w/x/src"
        data.projects[0].worktrees[0].state = .doneInUse
        var sweep = try #require(data.sweep)
        let session = sweep.steps[0].id, tree = try #require(sweep.steps.last).id
        sweep.toggle(session)
        #expect(!sweep.included.map(\.id).contains(tree))
        sweep.toggle(tree)
        #expect(sweep.included.count == sweep.steps.count)
        sweep.leave([session], "x")
        #expect(sweep.steps.map(\.title) == ["db"] && sweep.left.map(\.title) == ["s2", "x"])
    }

    @Test @MainActor func itemUsedAgainLeavesTheListBeforeRunning() throws {
        let defaults = try testDefaults()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-teste-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let monitor = RondaMonitor(builder: SnapshotBuilder(roots: [], shell: Shell(tools: Tools(searchPath: []))), defaults: defaults, history: History(directory: folder))
        var data = resting()
        monitor.present(data)
        let sweep = try #require(monitor.board?.sweep)
        monitor.start(sweep)
        let asked = try #require(monitor.board?.sweep)
        data.projects[0].sessions[0].lastActivity = now
        data.projects[0].worktrees = []
        data.projects[0].stacks = []
        monitor.present(data)
        monitor.confirm(asked)
        #expect(monitor.board?.sweep?.steps.isEmpty == true)
        #expect(monitor.board?.sweep?.phase == .failed("Nada foi feito: o que estava na lista não está mais parado"))
    }

    /// O projeto pode sumir da lista antes de o lote acabar; o resultado continua à vista em qualquer agrupamento.
    @Test func resultStaysVisibleWhenTheProjectIsGone() {
        var batch = Batch(id: "projeto|/p", kind: .project, group: "/p", title: "Encerrar p", note: "", steps: [])
        batch.phase = .failed("1 de 2 feitos")
        for grouping in [Arrangement.Grouping.project, .provider, .none] {
            #expect(Board(snapshot([]), arrangement: Arrangement(grouping: grouping), batches: [batch.id: batch]).cards == [batch])
        }
        let own = Batch(id: "projeto|/a", kind: .project, group: "/a", title: "Encerrar a", note: "", steps: [], phase: .running)
        #expect(Board(sample(), batches: [own.id: own]).cards.isEmpty)
    }

    @Test @MainActor func nothingRunsBeforeConfirmingAndUnmarkedItemsStayOut() async throws {
        let defaults = try testDefaults()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-teste-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let builder = SnapshotBuilder(roots: [], shell: Shell(tools: Tools(searchPath: []))), monitor = RondaMonitor(builder: builder, defaults: defaults, history: History(directory: folder))
        var data = sample()
        data.generatedAt = .distantFuture
        for index in data.projects[0].sessions.indices { data.projects[0].sessions[index].lastActivity = now }
        monitor.present(data)
        monitor.start(try #require(monitor.board?.sweep))
        let sweep = try #require(monitor.board?.sweep)
        #expect(sweep.phase == .confirming)
        for step in sweep.steps { monitor.toggle(step, in: sweep) }
        monitor.confirm(sweep)
        #expect(monitor.board?.sweep?.phase == .confirming, "sem nada marcado não há o que rodar")
        monitor.toggle(sweep.steps[0], in: sweep)
        monitor.confirm(sweep)
        #expect(monitor.board?.sweep?.steps.map(\.id) == [sweep.steps[0].id])
        for _ in 0..<100 where monitor.board?.sweep?.phase == .running { try await Task.sleep(for: .milliseconds(50)) }
        // O processo não existe: a ação relê e recusa.
        #expect(monitor.board?.sweep?.steps.first?.state == .failed("a sessão já foi encerrada"))
        guard case .failed? = monitor.ending(of: sweep.id) else { Issue.record("deveria guardar a falha"); return }
    }
}

@Suite struct AppCollectorTests {
    private func process(_ pid: Int32, _ path: String, parent: Int32 = 1, memory: UInt64 = 200 << 20) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: path, arguments: [path], cwd: "/", startedAt: now, memoryBytes: memory)
    }

    /// Processo pode escrever os argumentos no próprio título, e um deles pode ser senha. Sem saber qual é o programa, ele não é listado.
    @Test func programWithArgumentsInItsTitleIsNotListed() {
        let result = AppCollector.collect(processes: [process(10, "servico --token abc123"), process(2, "/bin/sleep", memory: 1)], excluded: [], sessions: [], running: [], own: 99, responsible: { $0 })
        #expect(result.background.items.map(\.name) == ["sleep"] && result.background.asideBytes > 0)
    }

    private func running(_ pid: Int32, _ path: String, regular: Bool = true) -> RunningApp {
        RunningApp(pid: pid, name: AppCollector.name(of: path), path: path, bundleId: nil, isRegular: regular)
    }

    /// Aba do navegador e VM do Docker são abertas pelo launchd: só o responsável liga cada uma ao dono.
    @Test func everyProcessCountsOnceForItsOwner() {
        let docker = "/Applications/Docker.app/Contents/MacOS/com.docker.backend"
        let processes = [
            process(10, "/Applications/Web.app/Contents/MacOS/Web"), process(11, "/System/X/Tab.xpc/Contents/MacOS/Tab"),
            process(12, "/Applications/Web.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", parent: 10),
            process(20, docker), process(21, "/System/Library/Frameworks/Virtualization.framework/VM"),
            process(30, "/usr/libexec/coisa"), process(31, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"),
            process(40, "/Applications/Pequeno.app/Contents/MacOS/Pequeno", memory: 1), process(50, "/x/claude"),
        ]
        let owners: [Int32: Int32] = [11: 10, 21: 20]
        let result = AppCollector.collect(
            processes: processes, excluded: [50], sessions: [], running: [running(10, "/Applications/Web.app"), running(31, "/System/Library/CoreServices/Dock.app", regular: false)],
            shares: [10: 1, 11: 2, 12: 3], own: 99, responsible: { owners[$0] ?? $0 }
        )
        #expect(result.apps.map(\.name) == ["Web"])
        #expect(result.apps[0].processCount == 3 && result.apps[0].memoryBytes == 600 << 20 && result.apps[0].cpuPercent == 6 && result.apps[0].canQuit)
        #expect(result.docker?.processCount == 2 && result.background.processCount == 1 && result.background.asideBytes == 400 << 20)
    }

    @Test func appInsideAnotherAnswersForItself() {
        let outer = "/Applications/Fora.app", inner = outer + "/Contents/Applications/Dentro.app"
        let result = AppCollector.collect(
            processes: [process(1, outer + "/Contents/MacOS/Fora"), process(2, inner + "/Contents/MacOS/Dentro"), process(3, outer + "/Contents/Helper.app/Contents/MacOS/Helper", parent: 1)],
            excluded: [], sessions: [], running: [running(1, outer), running(2, inner)], own: 99, responsible: { $0 }
        )
        #expect(result.apps.map { "\($0.name) \($0.processCount) \($0.canQuit)" } == ["Fora 2 true", "Dentro 1 true"])
    }

    /// Sair pela janela do Docker derrubaria os containers.
    @Test func dockerWindowIsStillDocker() {
        let outer = "/Applications/Docker.app", window = outer + "/Contents/MacOS/Docker Desktop.app"
        let result = AppCollector.collect(
            processes: [process(1, outer + "/Contents/MacOS/com.docker.backend"), process(2, window + "/Contents/MacOS/Docker Desktop")],
            excluded: [], sessions: [], running: [running(2, window)], own: 99, responsible: { $0 }
        )
        #expect(result.apps.isEmpty && result.docker?.processCount == 2)
    }

    /// O `login` é do sistema e não vem na leitura dos processos do usuário.
    @Test func hostIsFoundAcrossTheSystemLogin() {
        let processes = [process(5, "/Applications/Term.app/Contents/MacOS/Term"), process(7, "/bin/zsh", parent: 6), process(8, "/x/claude", parent: 7)]
        #expect(SessionCollector.collect(processes: processes, files: [], parent: { $0 == 6 ? 5 : nil }).sessions.map(\.host) == ["Term"])
        #expect(SessionCollector.collect(processes: processes, files: [], parent: { _ in nil }).sessions.map(\.host) == [nil])
        #expect(ProcessCollector.parent(of: getpid()) == getppid())
    }

    @Test func menuBarAppAsksBeforeQuittingAndServicesExplainThemselves() {
        let result = AppCollector.collect(
            processes: [
                process(1, "/Applications/Vpn.app/Contents/MacOS/Vpn"), process(2, "/Users/x/Servico.app/Contents/MacOS/Servico"),
                process(3, "/System/Applications/Siri AI.app/Contents/MacOS/Siri AI"),
            ],
            excluded: [], sessions: [],
            running: [running(1, "/Applications/Vpn.app", regular: false), running(3, "/System/Applications/Siri AI.app", regular: false)], own: 99, responsible: { $0 }
        )
        let actions = Dictionary(uniqueKeysWithValues: Board(snapshot([], apps: result.apps)).groups[0].rows.map { ($0.title, $0.action) })
        #expect(actions["Vpn"]??.effect == .end)
        #expect(actions["Vpn"]??.confirmation == "Ele roda em segundo plano, e o que depende dele para de funcionar. Sair mesmo assim?")
        for name in ["Servico", "Siri AI"] {
            guard case .explain? = actions[name]??.effect else { Issue.record("\(name) deveria só explicar"); continue }
        }
    }

    @Test func quittingAHostOfSessionsAsksFirst() throws {
        let row = Board(snapshot([], apps: [app("iTerm", memory: 9, sessions: 2)])).groups[0].rows[0]
        #expect(row.action?.confirmation == "Pode encerrar junto 2 sessões de agente abertas nele. Sair mesmo assim?")
    }

    private func docker(_ data: Snapshot, _ arrangement: Arrangement = Arrangement(grouping: .provider)) throws -> Board.Row {
        try #require(Board(data, arrangement: arrangement).groups.flatMap { $0.rows + $0.quiet }.first { $0.title == "Docker, além dos containers" })
    }

    @Test func dockerRowShowsOnlyWhatTheContainersDoNotUse() throws {
        var data = sample()
        data.docker = Background(memoryBytes: 1500, cpuPercent: 2, processCount: 3)
        let row = try docker(data)
        #expect(row.bytes == 1000 && row.action?.effect == .open)
        // Sem saber quais containers param, só dá para mexer nas stacks.
        #expect(row.parts.map(\.title) == ["db"] && data.target(of: row) == nil)
    }

    @Test func dockerOpensToShowWhatFillsItAndWhatCanBeStopped() throws {
        var data = sample(), app = app("Docker", memory: 9)
        data.docker = Background(memoryBytes: 1500, cpuPercent: 2, processCount: 3)
        #expect(app.quittingWarning == "Encerra o Docker inteiro. Encerrar mesmo assim?" && app.restartingWarning == "O Docker fecha e abre de novo. Reiniciar?")
        (app.containers, app.temporaryContainers) = (12, 1)
        data.dockerApp = app
        let row = try docker(data, Arrangement())
        #expect(row.parts.map(\.title) == ["db", "Memória guardada", "Docker inteiro"] && row.parts.map(\.bytes) == [500, 1000, 1500])
        #expect(row.parts.map(\.action?.title) == ["Parar", "Reiniciar", "Encerrar"] && row.parts.allSatisfy { $0.action?.effect == .end && $0.action?.isRecommended != true || $0.kind == .stack })
        #expect(row.parts[0].detail == "c " + Format.size(500))
        #expect(row.parts[1].action?.confirmation == "12 containers param e sobem de novo, menos 1 temporário, que será apagado. Quem depende deles espera enquanto isso. Reiniciar mesmo assim?")
        #expect(row.parts[2].action?.confirmation == "Para 12 containers. 1 container temporário será apagado, e para voltar é preciso abrir o Docker e subir as stacks. Encerrar mesmo assim?")
        #expect(data.target(of: row.parts[1]) == .restartDocker(app) && data.target(of: row.parts[2]) == .app(app))
        // A IA e a confirmação enxergam os itens de dentro, sem repetir a stack do projeto.
        let ids = Board.catalog(data).map(\.row.id)
        #expect(ids.contains(Board.dockerMemoryId) && ids.contains(Board.dockerId) && !ids.contains(row.id) && Set(ids).count == ids.count)
    }

    @Test func backgroundOpensIntoProgramsThatCanBeEnded() throws {
        func item(_ name: String, _ megabytes: UInt64, _ kind: BackgroundItem.Kind = .program) -> BackgroundItem {
            BackgroundItem(kind: kind, name: name, path: "/x/" + name, roots: [.init(pid: 7, startedAt: now - hour)], processCount: 2, memoryBytes: megabytes << 20, cpuPercent: nil, startedAt: now - hour)
        }
        var data = sample()
        #expect(!Board(data).groups.flatMap { $0.rows + $0.quiet }.contains { $0.id == "segundo-plano" })
        data.background.items = [item("iPhone 17 Pro", 900, .simulator(udid: "U")), item("GoogleUpdater", 160), item("adb", 3), item("deno", 1)]
        (data.background.memoryBytes, data.background.asideBytes) = (1064 << 20, 4 << 30)
        let row = try #require(Board(data).groups.flatMap { $0.rows + $0.quiet }.first { $0.id == "segundo-plano" })
        #expect(row.detail == "1 simulador ligado · 3 programas" && row.action?.effect == .open)
        #expect(row.parts.map(\.title) == ["iPhone 17 Pro", "GoogleUpdater"] && row.parts.map(\.action?.title) == ["Desligar", "Encerrar"])
        #expect(row.parts.map(\.detail) == ["simulador ligado há 1 h · 2 processos", "no ar há 1 h · 2 processos"])
        #expect(row.parts.allSatisfy { $0.action?.confirmation != nil })
        #expect(row.footnote?.hasPrefix("Mais 2 programas pequenos, 4 MB. Fora desta conta: 4,") == true)
        #expect(data.target(of: row.parts[0]) == .background(data.background.items[0]))
    }

    @Test func unreadUsageIsNotTakenAsIdleMemory() throws {
        var data = sample()
        data.docker = Background(memoryBytes: 1500, processCount: 3)
        data.dockerApp = app("Docker", memory: 9)
        data.projects[0].sessions = []
        data.projects[0].stacks[0].containers[0].memoryBytes = nil
        let row = try docker(data)
        #expect(row.detail == "medindo os containers" && row.parts[1].detail == "medindo os containers" && row.parts[1].bytes == nil && row.parts[0].presence == nil)
        data.projects[0].stacks = []
        data.warnings = ["Docker ausente ou parado"]
        #expect(try docker(data).detail == "o Docker não respondeu")
    }

    /// Encerrar o Docker passa por três retratos: no ar, mudo com os processos ainda vivos e sem nada.
    @Test func dockerKeepsItsFeedbackWhileItShutsDown() throws {
        var data = sample()
        data.docker = Background(memoryBytes: 9 << 30, processCount: 3)
        data.dockerApp = app("Docker", memory: 9)
        func held(_ board: Board) -> Bool { board.groups.flatMap { $0.rows + $0.quiet }.flatMap(\.parts).contains { $0.id == Board.dockerId } }
        let first = Board(data)
        #expect(held(first))
        data.projects = data.projects.map { var project = $0; project.stacks = []; return project }
        data.dockerApp = nil
        let second = Board(data, holding: [Board.dockerId], previous: first)
        #expect(held(second))
        data.docker = nil
        #expect(held(Board(data, holding: [Board.dockerId], previous: second)))
    }

    /// Ao terminar, o item some do retrato, mas o retorno e o "desfazer" precisam continuar onde ele estava.
    @Test func partWithAnActionStaysUntilItsFeedbackLeaves() throws {
        var data = sample()
        let item = BackgroundItem(kind: .simulator(udid: "U"), name: "iPhone", path: "/s", roots: [], processCount: 1, memoryBytes: 9 << 20, cpuPercent: nil, startedAt: now)
        var other = item
        (other.kind, other.name) = (.program, "adb")
        func parts(_ board: Board) -> [String]? { board.groups.flatMap { $0.rows + $0.quiet }.first { $0.id == "segundo-plano" }?.parts.map(\.title) }
        data.background.items = [item, other]
        let before = Board(data), id = Board.rowId(item)
        data.background.items = [other]
        #expect(parts(Board(data, holding: [id], previous: before)) == ["iPhone", "adb"])
        #expect(parts(Board(data, previous: before)) == ["adb"])
        // A linha muda de recolhida para à vista com a pergunta aberta dentro dela.
        data.apps = (1...6).map { app("App\($0)", memory: UInt64($0) << 30) }
        (data.background.items, data.background.memoryBytes) = ([item, other], 18 << 20)
        let folded = Board(data)
        #expect(folded.groups.last?.quiet.contains { $0.id == "segundo-plano" } == true)
        data.apps = []
        #expect(Board(data, holding: [id], previous: folded).groups.flatMap { $0.rows + $0.quiet }.filter { $0.id == "segundo-plano" }.count == 1)
        data.background.items = []
        #expect(parts(Board(data, holding: [id], previous: before))?.contains("iPhone") == true)
        #expect(parts(Board(data, previous: before)) == nil)
    }
}

@Suite struct AppActionTests {
    private func opened(_ process: Process) throws -> MachineApp {
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        var app = app("Teste", memory: 1)
        app.pid = process.processIdentifier
        app.startedAt = try #require(ProcessCollector.startDate(of: app.pid))
        return app
    }

    @Test func waitsForTheAppToLeave() async throws {
        let process = Process(), app = try opened(process)
        defer { process.terminate() }
        let actions = AppActions(shell: Shell(), askToQuit: { kill($0, SIGTERM) == 0 })
        try await actions.quit(await actions.check(app, accepted: nil))
        process.waitUntilExit()
        #expect(!process.isRunning)
        await #expect(throws: ActionError("o app já foi fechado")) { try await actions.check(app, accepted: nil) }
    }

    @Test func readsTheSessionsAgainBeforeQuitting() async throws {
        let process = Process(), app = try opened(process)
        defer { process.terminate() }
        var actions = AppActions(shell: Shell()), hosted = session(1, memory: 1)
        hosted.host = "Teste"
        actions.sessions = { [hosted] in [hosted, hosted] }
        let question = "Pode encerrar junto 2 sessões de agente abertas nele. Sair mesmo assim?"
        await #expect(throws: ActionError(question, needsConfirmation: true)) { try await actions.check(app, accepted: nil) }
        #expect(try await actions.check(app, accepted: question).hostedSessions == 2)
    }

    @Test func menuBarAppAlsoTellsAboutTheSessionsInside() {
        var bar = app("Term", memory: 1, sessions: 4)
        bar.isAccessory = true
        #expect(bar.quittingWarning == "Ele roda em segundo plano, e o que depende dele para de funcionar. Pode encerrar junto 4 sessões de agente abertas nele. Sair mesmo assim?")
    }

    /// App com documento aberto pergunta e continua lá: a Ronda não força e nada vai para o histórico.
    @Test func neverForcesAnAppThatStays() async throws {
        let process = Process(), app = try opened(process)
        defer { process.terminate() }
        let actions = AppActions(shell: Shell(), askToQuit: { _ in true }, patience: 0.3)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-teste-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = History(directory: folder)
        var all = Actions(history: history)
        all.apps = actions
        all.apps.sessions = { [] }
        await #expect(throws: ActionError.self) { try await all.perform(.app(app), accepted: nil) { _ in } }
        #expect(process.isRunning)
        #expect(try await history.entries().isEmpty)
        var fixed = app
        fixed.canQuit = false
        await #expect(throws: ActionError.self) { try await actions.check(fixed, accepted: nil) }
    }
}

@Suite struct LoadMeterTests {
    @Test func shareComparesTwoReadingsOfTheSameProcess() async {
        func process(_ pid: Int32, cpu: Double, started: Date = now) -> ProcessSample {
            ProcessSample(pid: pid, parent: 1, path: "/x", arguments: [], cwd: nil, startedAt: started, memoryBytes: 0, cpuSeconds: cpu)
        }
        let meter = LoadMeter()
        #expect(await meter.shares([process(1, cpu: 100), process(2, cpu: 5)], cores: 4, now: now).isEmpty)
        // 20 s de CPU em 20 s de relógio é um núcleo de quatro. O pid 2 foi reaproveitado por outro processo.
        let shares = await meter.shares([process(1, cpu: 120), process(2, cpu: 90, started: now + 1)], cores: 4, now: now + 20)
        #expect(shares == [1: 25])
    }

    @Test func readsThisMachine() async {
        let meter = LoadMeter()
        #expect(await meter.read([]).load.cpuPercent == nil)
        // O contador do sistema às vezes só anda depois de meio segundo.
        try? await Task.sleep(for: .seconds(1.2))
        let load = await meter.read([]).load
        #expect(load.cpuPercent.map { (0...100).contains($0) } == true && load.cores > 0)
        #expect(load.diskTotalBytes.map { $0 > load.diskFreeBytes ?? .max } == true)
    }

    @Test func memoryCountsDockerOnceAndLeavesOutRepeatedCommandsAndSystemProcesses() {
        let gb: UInt64 = 1 << 30
        let container = DockerContainer(id: "1", name: "db", startedAt: now, memoryBytes: gb, cpuPercent: 0)
        let stack = DockerStack(name: "db", path: nil, containers: [container])
        let project = Project(name: "p", path: nil, sessions: [session(1, memory: 2 * gb)], stacks: [stack], worktrees: [])
        var data = snapshot([project], apps: [app("Chrome", memory: gb)])
        data.memory.totalBytes = 16 * gb
        data.memory.usedBytes = 12 * gb
        data.docker = Background(memoryBytes: 3 * gb)
        data.background = Background(memoryBytes: gb, asideBytes: 2 * gb)
        data.orphans = [Orphan(pid: 4, name: "tool", cwd: nil, startedAt: now, memoryBytes: gb)]
        data.repeatedCommands = [RepeatedCommand(name: "mcp", copies: 2, memoryBytes: gb, sessionPids: [1], pids: [2, 3])]
        let info = data.gauges[0].info
        #expect(info.contains("12,0 GB de 16,0 GB"))
        #expect(info.contains("somam 8,0 GB"))
        #expect(info.contains("macOS") && info.contains("recolhe quando precisa"))
        data.docker = nil
        #expect(data.gauges[0].info.contains("somam 6,0 GB"))
    }

    @Test func memoryExplainsOnlyTheDifference() {
        var data = snapshot([], apps: [app("Editor", memory: 80 << 20)])
        data.memory.totalBytes = 100 << 20
        data.memory.usedBytes = 60 << 20
        let info = data.gauges[0].info
        #expect(info.contains("somam 80 MB"))
        #expect(info.contains("comprimida") && info.contains("disco"))
    }

    @Test func missingMemoryOmitsTheSum() {
        var data = sample()
        data.memory.usedBytes = 0
        #expect(data.gauges[0].info == "Sem leitura de memória.")
    }

    @Test func missingReadingIsNotZeroAndPressureRaisesTheColor() {
        var data = sample()
        #expect(data.gauges.map(\.percent) == [60, nil, nil, nil])
        data.memory.pressure = .critical
        #expect(data.gauges[0].severity == 100 && data.gauges[0].status == "Pressão crítica")
    }
}
