import Foundation
import Testing
@testable import RondaEngine

struct CleaningRulesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    private func session(_ age: Double, status: String = "idle", pid: Int32 = 101) -> AgentSession {
        AgentSession(pid: pid, agent: .claude, cwd: "/a", startedAt: now - 100 * hour,
                     memoryBytes: 2 << 30, processCount: 1, name: "s\(pid)", status: status,
                     lastActivity: now - age * hour, isResumable: true)
    }

    private func stack(_ age: Double, quiet: Double? = nil, cpu: Double = 0, ids: [String] = ["a1"]) -> DockerStack {
        let containers = ids.map {
            DockerContainer(id: $0, name: $0, startedAt: now - age * hour, memoryBytes: 2 << 30, cpuPercent: cpu)
        }
        return DockerStack(name: "db", path: "/a", containers: containers, quietSince: quiet.map { now - $0 * hour })
    }

    private func snapshot(_ sessions: [AgentSession] = [], _ stacks: [DockerStack] = [], changes: [RuleChange] = []) -> Snapshot {
        let project = Project(name: "A", path: "/a", sessions: sessions, stacks: stacks, worktrees: [])
        var data = Snapshot(generatedAt: now, memory: SystemMemory(totalBytes: 16 << 30, usedBytes: 8 << 30, swapUsedBytes: 0, pressure: .normal),
                            projects: [project], repeatedCommands: [], orphans: [], warnings: [])
        data.apply(changes.reduce(CleaningRules()) { $1.applied(to: $0) })
        return data
    }

    private func spare(_ value: Bool) -> RuleChange { .project(id: "/a", name: "A", isSpared: value) }

    @Test func defaultsRequireMoreThanOneDay() {
        #expect(snapshot([session(24)], [stack(24)]).sweep == nil)
        #expect(snapshot([session(25)], [stack(25)]).sweep?.steps.map(\.title) == ["s101", "db"])
    }

    @Test func shortSessionLimitOnlyOffersIdleSessions() throws {
        let sessions = ["idle", "busy", "shell", "waiting"].enumerated().map {
            session(5, status: $0.element, pid: Int32(101 + $0.offset))
        }
        let data = snapshot(sessions, changes: [.sessions(hours: 4)])
        #expect(data.sweep?.steps.map(\.title) == ["s101"])
        let row = try #require(Board(data).groups.flatMap { $0.rows + $0.quiet }.first { $0.title == "s104" })
        #expect(row.detail.contains("esperando você"))
        #expect(!row.detail.contains("parada"))
    }

    @Test func earlyStackRequiresQuietNetworkLowCPUAndNoRecentWork() {
        let rules: [RuleChange] = [.stacks(hours: 4)]
        #expect(snapshot([], [stack(6, quiet: 5)], changes: rules).sweep?.steps.first?.idleLimit == 4 * hour)
        for candidate in [stack(6), stack(6, quiet: 4), stack(6, quiet: 5, cpu: 80), stack(3, quiet: 5)] {
            #expect(snapshot([], [candidate], changes: rules).sweep == nil)
        }
        for active in [session(2), session(6, status: "busy"), session(6, status: "shell")] {
            #expect(snapshot([active], [stack(6, quiet: 5)], changes: rules).sweep == nil)
        }
        #expect(snapshot([], [stack(25)], changes: rules).sweep?.steps.first?.idleLimit == 24 * hour)
        #expect(snapshot([], [stack(30, quiet: 30)], changes: [.stacks(hours: 72)]).sweep == nil)
    }

    @Test func independentLimits() {
        let sessions = [session(5)], stacks = [stack(6, quiet: 5)]
        #expect(snapshot(sessions, stacks, changes: [.sessions(hours: 4)]).sweep?.steps.map(\.title) == ["s101"])
        #expect(snapshot(sessions, stacks, changes: [.stacks(hours: 4)]).sweep?.steps.map(\.title) == ["db"])
    }

    @Test func trafficTracksAllMembersAcrossIncompleteReadings() {
        var tracker = StackTracker()
        let pair = stack(30, ids: ["a1", "b2"]), single = stack(30)
        /// Como a lista estaria logo depois da leitura.
        func marked(_ stack: DockerStack, at hours: Double, late: TimeInterval = 60) -> DockerStack {
            var data = snapshot([], [stack])
            data.generatedAt = now + hours * hour + late
            tracker.mark(&data)
            return data.projects[0].stacks[0]
        }
        tracker.read(["a1": 1, "b2": 2], of: [pair], at: now)
        tracker.read(["a1": 1, "b2": 2], of: [pair], at: now + hour)
        #expect(marked(pair, at: 1).quietSince == now)
        tracker.read(["a1": 1], of: [pair], at: now + 2 * hour)
        #expect(marked(pair, at: 1).quietSince == now && marked(pair, at: 1).containers.map(\.traffic) == [1, 2], "a leitura parcial guarda a anterior")
        #expect(marked(pair, at: 2).quietSince == nil, "que vence")
        tracker.read(["a1": 2, "b2": 1], of: [pair], at: now + 3 * hour)
        #expect(marked(pair, at: 3).quietSince == now + 3 * hour)
        #expect(marked(single, at: 3).quietSince == nil)
        tracker.read(["a1": 2], of: [single], at: now + 4 * hour)
        #expect(marked(single, at: 4).quietSince == now + 4 * hour)
        #expect(marked(pair, at: 4).quietSince == nil)
        tracker.read(["a1": 2, "b2": 1], of: [pair], at: now + 5 * hour)
        #expect(marked(pair, at: 5).quietSince == now + 5 * hour)
    }

    /// Quem ficou quieta e voltou a ser usada sai da sugestão, mesmo no ar há dias. A que nunca se cala não prova nada.
    @Test func recentUseCountsOnlyAfterSilence() {
        func offered(_ counters: [UInt64], hours: Int = 4) -> Bool {
            var tracker = StackTracker()
            let shown = stack(60, ids: ["a1"])
            for (index, bytes) in counters.enumerated() { tracker.read(["a1": bytes], of: [shown], at: now + Double(index) * 300) }
            var data = snapshot([], [shown], changes: [.stacks(hours: hours)])
            data.generatedAt = now + Double(counters.count - 1) * 300 + 1
            tracker.mark(&data)
            return data.sweep != nil
        }
        #expect(offered([1]) && offered([1, 1, 1]), "no ar há mais de um dia, sem uso visto")
        #expect(!offered([1, 1, 2]) && !offered([1, 1, 2, 2]))
        #expect(offered([1, 2, 3, 4]), "containers que conversam sem parar")
        #expect(offered([1, 1, 2], hours: 24))
    }

    @Test func sparingHidesSuggestionsButKeepsManualActions() throws {
        var data = snapshot([session(30)], [stack(30)])
        data.projects[0].sessions[0].cwd = "/w/x"
        data.projects[0].worktrees = [Worktree(path: "/w/x", repository: "/a", branch: "x", state: .doneInUse,
                                              looseFiles: 0, ignoredFiles: [], processesInside: 1)]
        data.projects.append(Project(name: "B", path: "/b", sessions: [session(30, pid: 102)], stacks: [], worktrees: []))
        let before = Board(data)
        #expect(before.groups.flatMap(\.tasks).count == 1)
        data.apply(spare(true).applied(to: data.rules))
        let board = Board(data)
        #expect(board.sweep?.steps.map(\.title) == ["s102"])
        #expect(board.groups.flatMap(\.tasks).isEmpty && board.cards.isEmpty)
        let rows = board.groups.flatMap { $0.rows + $0.quiet }
        for title in ["s101", "db", "x"] {
            let row = try #require(rows.first { $0.title == title })
            #expect(row.action?.isRecommended == false)
            #expect(row.tone == .quiet, "Linha poupada: \(title)")
        }
        #expect(rows.first { $0.title == "s102" } == before.groups.flatMap { $0.rows + $0.quiet }.first { $0.title == "s102" })
        data.apply(spare(false).applied(to: data.rules))
        #expect(Board(data).sweep == before.sweep)
        #expect(Board(data).groups.flatMap(\.tasks) == before.groups.flatMap(\.tasks))
    }

    @Test func iconWaitsADayAndAlwaysShowsPressure() {
        let changes: [RuleChange] = [.sessions(hours: 4), .stacks(hours: 4)]
        let young = snapshot([session(5)], [stack(6, quiet: 5)], changes: changes)
        #expect(young.sweep != nil && !young.needsAttention)
        var old = snapshot([session(30)], [stack(30)], changes: changes)
        #expect(old.needsAttention)
        old.apply(spare(true).applied(to: old.rules))
        #expect(!old.needsAttention)
        for pressure in [SystemMemory.Pressure.warning, .critical] {
            old.memory.pressure = pressure
            #expect(old.needsAttention)
        }
    }

    @Test func rulesDoNotChangeBaselineOrJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for age in [5.0, 30.0] {
            var data = snapshot([session(age)], [stack(age, quiet: age)])
            let baseline = Baseline.record(for: data), json = try encoder.encode(data)
            #expect(baseline.total == (age == 5 ? 0 : 2))
            #expect(!String(decoding: json, as: UTF8.self).contains("\"rules\""))
            for change in [RuleChange.sessions(hours: 4), .stacks(hours: 4), .sessions(hours: 72), .stacks(hours: 72), spare(true)] {
                data.apply(change.applied(to: data.rules))
                #expect(Baseline.record(for: data) == baseline)
                #expect(try encoder.encode(data) == json)
            }
        }
    }

    @Test @MainActor func rulesSurviveReopeningAndInvalidSettingsFallBack() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = RondaMonitor(defaults: defaults)
        first.present(snapshot([session(5)]))
        first.change(.sessions(hours: 4))
        #expect(first.board?.sweep != nil)
        first.change(.stacks(hours: 8))
        first.change(spare(true))
        #expect(first.board?.sweep == nil)
        let reopened = RondaMonitor(defaults: defaults)
        reopened.present(snapshot([session(5)]))
        #expect(reopened.rules.sessionHours == 4 && reopened.rules.stackHours == 8)
        #expect(reopened.board?.sweep == nil)
        var empty = snapshot()
        empty.projects = []
        reopened.present(empty)
        #expect(reopened.ruleProjects.contains { $0.id == "/a" && $0.name == "A" })
        for change in [RuleChange.sessions(hours: 24), .stacks(hours: 24), spare(false)] { reopened.change(change) }
        #expect(RondaMonitor(defaults: defaults).rules == CleaningRules())
        defaults.set(Data("inválido".utf8), forKey: "regras")
        #expect(RondaMonitor(defaults: defaults).rules == CleaningRules())
        var invalid = CleaningRules()
        invalid.sessionHours = 0
        invalid.stackHours = 48
        defaults.set(try JSONEncoder().encode(invalid), forKey: "regras")
        #expect(RondaMonitor(defaults: defaults).rules == CleaningRules())
    }

    @Test(arguments: ["igual", "mudou", "indisponível"])
    func shortSweepRechecksTrafficBeforeStopping(_ scenario: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func tool(_ name: String, _ body: String) throws {
            let path = folder.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: path)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        }
        try tool("docker", """
            case "$1" in
              ps) echo '{"id":"a1","name":"db","project":"db","workingDir":"/a","supabaseDir":""}' ;;
              inspect) echo 'a1 2020-01-01T00:00:00Z false' ;;
              context) echo 'unix:///tmp/fixture.sock' ;;
              stop) echo "$*" > "$0.stopped" ;;
              *) exit 1 ;;
            esac
            """)
        let bytes = scenario == "igual" ? 10 : 11
        try tool("curl", scenario == "indisponível" ? "exit 1" : """
            echo '{"networks":{"eth0":{"rx_bytes":\(bytes),"tx_bytes":5}}}'
            """)
        let shell = Shell(tools: Tools(searchPath: [folder.path]), temporaryDirectory: folder)
        var actions = Actions(shell: shell, history: History(directory: folder))
        actions.stacks.curl = folder.appendingPathComponent("curl").path
        var shown = stack(6, quiet: 5)
        shown.containers[0].traffic = 15
        let batch = try #require(snapshot([], [shown], changes: [.stacks(hours: 4)]).sweep)
        let result = await actions.run(batch) { _ in }
        let step = try #require(result.steps.first)
        let stopped = folder.appendingPathComponent("docker.stopped")
        if scenario == "igual" {
            guard case .done = step.state else { Issue.record("A stack não parou: \(step.state)"); return }
            #expect(try String(contentsOf: stopped, encoding: .utf8).contains("stop --time 30 a1"))
        } else {
            #expect(!FileManager.default.fileExists(atPath: stopped.path))
            #expect(step.state == .failed(scenario == "mudou" ? "foi usada agora há pouco" : "não deu para conferir se ela está em uso"))
        }
    }

    /// O botão da linha também relê a rede, e pergunta em vez de derrubar o que pode estar em uso.
    @Test @MainActor func rowButtonAsksWhenTheNetworkCannotBeConfirmed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let docker = folder.appendingPathComponent("docker")
        try Data("""
            #!/bin/sh
            case "$1" in
              ps) echo '{"id":"a1","name":"db","project":"db","workingDir":"/a","supabaseDir":""}' ;;
              inspect) echo 'a1 2020-01-01T00:00:00Z false' ;;
              context) echo 'unix://\(folder.path)/nenhum.sock' ;;
              stop) echo "$*" > "$0.stopped" ;;
              *) exit 1 ;;
            esac

            """.utf8).write(to: docker)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: docker.path)
        let monitor = RondaMonitor(builder: SnapshotBuilder(shell: Shell(tools: Tools(searchPath: [folder.path]))), defaults: try testDefaults(), history: History(directory: folder))
        monitor.change(.stacks(hours: 4))
        monitor.present(snapshot([], [stack(6, quiet: 5)]))
        let id = Board.rowId(stack(6)), stopped = docker.path + ".stopped"
        #expect(monitor.row(id)?.action?.isRecommended == true)
        func settle() async throws { for _ in 0..<200 where monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(20)) } }
        monitor.act(on: id)
        try await settle()
        #expect(monitor.activities[id] == .confirming("Não deu para conferir se ela está em uso. Parar mesmo assim?"))
        #expect(!FileManager.default.fileExists(atPath: stopped))
        monitor.confirm(id)
        try await settle()
        #expect(FileManager.default.fileExists(atPath: stopped))
    }
}
