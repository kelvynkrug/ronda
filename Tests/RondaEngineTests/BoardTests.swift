import Foundation
import Testing
@testable import RondaEngine

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

private func session(_ pid: Int32, idleFor: TimeInterval? = 60, status: String? = "idle", memory: UInt64 = 100, cpu: Double = 0) -> AgentSession {
    AgentSession(
        pid: pid, agent: .claude, startedAt: now - 9 * day, memoryBytes: memory, processCount: 1, cpuSeconds: cpu,
        status: status, lastActivity: idleFor.map { now - $0 }
    )
}

private func stack(_ name: String, upFor: TimeInterval, memory: UInt64 = 100) -> DockerStack {
    DockerStack(name: name, containers: [DockerContainer(id: "a", name: "a", startedAt: now - upFor, memoryBytes: memory, cpuPercent: 3.6)])
}

private func worktree(_ state: WorktreeState, inside: Int = 0, loose: Int = 0) -> Worktree {
    Worktree(path: "/w/\(state)\(inside)", repository: "/p", branch: "b", state: state, looseFiles: loose, ignoredFiles: [], processesInside: inside)
}

private func snapshot(
    at date: Date = now, pressure: SystemMemory.Pressure = .normal, _ projects: [Project], orphans: [Orphan] = [], repeated: [RepeatedCommand] = []
) -> Snapshot {
    Snapshot(
        generatedAt: date, memory: SystemMemory(totalBytes: 48, usedBytes: 20, swapUsedBytes: 0, pressure: pressure),
        projects: projects, repeatedCommands: repeated, orphans: orphans, warnings: []
    )
}

private func project(_ name: String, sessions: [AgentSession] = [], stacks: [DockerStack] = [], worktrees: [Worktree] = []) -> Project {
    Project(name: name, path: "/" + name, sessions: sessions, stacks: stacks, worktrees: worktrees)
}

@Suite struct BoardTests {
    @Test func onlyPendingItemsStayVisible() {
        let board = Board(snapshot([project(
            "a", sessions: [session(1, idleFor: 3 * day), session(2), session(3, status: "busy")], stacks: [stack("s", upFor: 60)],
            worktrees: [worktree(.dead), worktree(.alive), worktree(.uncommitted, loose: 2), worktree(.uncommitted, inside: 4, loose: 1), worktree(.unknown)]
        )]))
        #expect(board.groups[0].rows.map(\.tone) == [.live, .attention, .safe, .attention])
        #expect(board.groups[0].quietSummary == "2 sessões (1 ativa) e 2 worktrees sem pendência, 1 sem veredito" && board.groups[0].presence == .online)
        #expect(board.groups[0].rows[0].detail == "1 container · no ar há 1 min")
        #expect(board.groups[0].rows[3].detail == "2 arquivos sem commit")
    }

    /// O que o usuário olha para saber se pode fechar.
    @Test func presenceTellsWhatIsRunningNow() {
        func presence(_ sessions: [AgentSession], _ stacks: [DockerStack] = []) -> [Board.Row.Presence?] {
            let groups = Board(snapshot([project("a", sessions: sessions, stacks: stacks)])).groups
            return groups.flatMap { $0.rows + $0.quiet }.map(\.presence)
        }
        #expect(presence([session(1, status: "busy")]) == [.online])
        #expect(presence([session(1, idleFor: 2 * day, status: "shell")]) == [.online])
        #expect(presence([session(1, status: "waiting")]) == [.paused])
        #expect(presence([session(1)]) == [.paused])
        #expect(presence([session(1, idleFor: 2 * day)]) == [.offline])
        #expect(presence([session(1, idleFor: nil, status: nil)]) == [nil])
        #expect(presence([], [stack("s", upFor: 60)]) == [.online])
        #expect(presence([], [stack("s", upFor: 2 * day)]) == [.offline])
    }

    @Test func rowsKeepTheirPlaceWhileOpen() {
        let first = Board(snapshot([project("a", sessions: [session(1, idleFor: 3 * day), session(2, idleFor: 3 * day)]), project("b", stacks: [stack("s", upFor: 60)])]))
        let after = snapshot([
            project("novo", stacks: [stack("n", upFor: 60)]), project("b", stacks: [stack("s", upFor: 60)]),
            project("a", sessions: [session(2, idleFor: 3 * day), session(1, idleFor: 3 * day)]),
        ])
        let kept = Board(after, previous: first)
        #expect(kept.groups.map(\.title) == ["a", "b", "novo"])
        #expect(kept.groups[0].rows.map(\.id) == first.groups[0].rows.map(\.id))
        #expect(Board(after).groups.map(\.title) == ["a", "novo", "b"])
    }

    @Test func keptOrphanStaysHiddenAfterRestart() {
        func orphan(_ pid: Int32, _ cwd: String) -> Orphan { Orphan(pid: pid, name: "worker", cwd: cwd, startedAt: now - 2 * day, memoryBytes: 1) }
        let key = Board.keepKey(of: Board(snapshot([], orphans: [orphan(1, "/p/a")])).orphans[0])
        let board = Board(snapshot([], orphans: [orphan(99, "/p/a"), orphan(5, "/p/b")]), keeping: [key])
        #expect(board.orphans[0].detail == "no ar há 2 d · p/b")
        #expect(board.kept.map(\.tone) == [.quiet] && board.orphans.map(\.id) == ["orfao|5|worker|/p/b|"])
    }

    /// Processos diferentes com o mesmo nome curto na mesma pasta: manter um não esconde o outro.
    @Test func keepingOneOrphanDoesNotHideAnother() {
        func script(_ pid: Int32, _ code: String) -> ProcessSample {
            ProcessSample(pid: pid, parent: 1, path: "/usr/local/bin/python3", arguments: ["python3", "-c", code], cwd: "/", startedAt: now - 3 * day, memoryBytes: 1)
        }
        let orphans = OrphanCollector.collect(processes: [script(11, "a='sk-1'"), script(12, "b")], ownedPids: [], isInsideProject: { _ in false }, now: now)
        let key = Board.keepKey(of: Board(snapshot([], orphans: orphans)).orphans[0])
        #expect(!key.contains("sk-1"))
        #expect(Board(snapshot([], orphans: orphans), keeping: [key]).orphans.count == 1)
    }

    /// Consumo que não foi lido não pode aparecer como zero.
    @Test func unreadUsageIsNotZero() {
        let row = DockerCollector.ContainerRow(id: "a", name: "a", project: "s", workingDir: "/a", supabaseDir: "")
        let stacks = DockerCollector.group(rows: [row], usage: [:], starts: ["a": now - 60])
        let shown = Board(snapshot([project("a", stacks: stacks)])).groups[0].rows[0]
        #expect(shown.bytes == nil && shown.detail == "1 container · no ar há 1 min")
    }

    /// Sessão ocupada não é "sem uso", mas um comando esquecido há dias merece aparecer.
    @Test func longRunningCommandIsShownButNotReclaimable() {
        let s = snapshot([project("a", sessions: [session(1, idleFor: 2 * day, status: "shell", memory: 7)])])
        let board = Board(s)
        #expect(s.reclaimableBytes == 0 && Baseline.record(for: s).sessions == 0)
        #expect(board.groups[0].rows.map(\.detail) == ["rodando um comando há 2 d"])
    }

    @Test func missingFetchIsReported() {
        var fetched = worktree(.alive), never = worktree(.unknown)
        fetched.lastFetch = now
        never.lastFetch = nil
        #expect(Board(snapshot([project("a", worktrees: [never])])).remote == .unconfirmed)
        #expect(Board(snapshot([project("a", worktrees: [never, fetched])])).remote == .read(now))
        #expect(Board(snapshot([])).remote == .none)
    }

    @Test func sameShortNameDoesNotCollide() {
        let twins = [RepeatedCommand(name: "mcp", copies: 2, memoryBytes: 2, sessionPids: [1, 2]), RepeatedCommand(name: "mcp", copies: 3, memoryBytes: 1, sessionPids: [1, 2], fingerprint: "b")]
        #expect(Set(Board(snapshot([], repeated: twins)).repeated.map(\.id)).count == 2)
    }

    @Test func iconLightsUpAboveOneGigabyteOrUnderPressure() {
        let gigabyte: UInt64 = 1_073_741_824
        #expect(!snapshot([project("a", stacks: [stack("s", upFor: 60, memory: 5 * gigabyte)])]).needsAttention)
        #expect(!snapshot([project("a", stacks: [stack("s", upFor: 2 * day, memory: gigabyte)])]).needsAttention)
        var idle = session(1, idleFor: 2 * day, memory: 1)
        idle.isResumable = true
        #expect(snapshot([project("a", sessions: [idle], stacks: [stack("s", upFor: 2 * day, memory: gigabyte)])]).needsAttention)
        // Quem está trabalhando no projeto pode depender da stack, mesmo que ela esteja no ar há dias.
        #expect(!snapshot([project("a", sessions: [session(1, status: "busy")], stacks: [stack("s", upFor: 2 * day, memory: 5 * gigabyte)])]).needsAttention)
        #expect(snapshot(pressure: .warning, []).needsAttention)
    }

    @Test func sessionWithoutFileFollowsItsCPU() {
        var tracker = IdleTracker()
        func read(after seconds: TimeInterval, cpu: Double) -> String {
            var s = snapshot(at: now + seconds, [project("a", sessions: [session(1, idleFor: nil, status: nil, cpu: cpu)])])
            tracker.update(&s)
            let group = Board(s).groups[0]
            return (group.rows + group.quiet)[0].detail
        }
        // Antes de ver atividade só dá para afirmar há quanto tempo está aberta.
        #expect(read(after: 0, cpu: 500) == "aberta há 9 d")
        #expect(read(after: 60, cpu: 500.1) == "aberta há 9 d")
        #expect(read(after: 120, cpu: 510) == "trabalhando agora")
        #expect(read(after: 300, cpu: 510) == "parada há 3 min")
        // Amostra fora de ordem não conta como atividade.
        #expect(read(after: 299, cpu: 509) != "trabalhando agora")
        #expect(read(after: 360, cpu: 510) == "parada há 4 min")
    }

    @Test func neverActiveSessionIsIdleSinceFirstSeen() {
        var tracker = IdleTracker()
        for hours in [0.0, 2, 25] {
            var s = snapshot(at: now + hours * 3600, [project("a", sessions: [session(1, idleFor: nil, status: nil, cpu: 5)])])
            tracker.update(&s)
            #expect(s.projects[0].sessions[0].isStale(at: s.generatedAt) == (hours == 25))
        }
    }

    @Test func formats() {
        #expect(Format.size(1_073_741_824 * 3 / 2) == "1,5 GB" && Format.size(5_242_880) == "5 MB")
        #expect(Format.elapsed(from: now - 3 * day, to: now) == "3 d" && Format.elapsed(from: now - day - 7200, to: now) == "1 d 2 h")
    }
}

@Suite struct BoardActionTests {
    private func session(_ pid: Int32, status: String = "idle", idleDays: Double = 3) -> AgentSession {
        var session = AgentSession(pid: pid, agent: .claude, startedAt: now - 900_000, memoryBytes: 1, processCount: 1)
        session.status = status
        session.lastActivity = now - idleDays * 86400
        session.isResumable = true
        return session
    }

    private func board(_ sessions: [AgentSession], _ worktrees: [Worktree] = [], holding: Set<String> = [], previous: Board? = nil) -> Board {
        let project = Project(name: "p", path: "/p", sessions: sessions, stacks: [], worktrees: worktrees)
        let memory = SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal)
        return Board(Snapshot(generatedAt: now, memory: memory, projects: sessions.isEmpty && worktrees.isEmpty ? [] : [project], repeatedCommands: [], orphans: [], warnings: []), holding: holding, previous: previous)
    }

    @Test func worktreeWithWorkOffersTheTrashWithAQuestion() {
        var one = Worktree(path: "/p/repo/docs/repo", repository: "/p/repo", state: .uncommitted, looseFiles: 2, ignoredFiles: ["dist/", "a/dist/", ".vite/", "docs/specs/"], processesInside: 0, isInBase: true)
        #expect(one.title == "docs/repo" && one.ignoredSummary == "docs/specs/, dist/, a/dist/ e mais 1")
        #expect(one.folderQuestion.hasPrefix("Mover a pasta para a Lixeira? 2 arquivos sem commit vão junto") && !one.folderQuestion.contains("branch"))
        func removal(_ worktree: Worktree) -> Board.Action? { board([], [worktree]).groups[0].rows.first?.removal ?? board([], [worktree]).groups[0].quiet.first?.removal }
        #expect(removal(one)?.effect == .end)
        one.folderRefusal = WorktreeFacts.strayRefusal
        guard case .explain? = removal(one)?.effect else { Issue.record("deveria explicar"); return }
        one.state = .dead
        #expect(removal(one) == nil)
    }

    @Test func collapsedGroupSaysWhatItHolds() {
        func tree(_ name: String, _ state: WorktreeState) -> Worktree { Worktree(path: "/w/" + name, repository: "/p", branch: name, state: state, looseFiles: state == .uncommitted ? 1 : 0, ignoredFiles: [], processesInside: 0) }
        func notice(_ trees: [Worktree]) -> String? { board([], trees).groups[0].notice.map { "\($0.text)|\($0.isSafe)" } }
        #expect(notice([tree("a", .alive)]) == nil)
        #expect(notice([tree("a", .dead), tree("b", .dead)]) == "2 podem sair|true")
        #expect(notice([tree("a", .dead), tree("b", .uncommitted), tree("c", .alive)]) == "2 para olhar|false")
    }

    /// Sem branch, a worktree recém-criada está no commit da main e pareceria pronta para sair.
    @Test func newDetachedWorktreeIsNotLeftover() {
        var one = Worktree(path: "/w/a", repository: "/p", state: .dead, looseFiles: 0, ignoredFiles: [], processesInside: 0)
        one.createdAt = now.addingTimeInterval(-60)
        let row = board([], [one]).groups[0].quiet[0]
        #expect(row.detail == "criada há pouco · na main" && row.action?.isRecommended == false && !one.isLeftover(at: now))
        one.createdAt = now.addingTimeInterval(-2 * 86400)
        #expect(one.isLeftover(at: now))
    }

    @Test func onlySafeActionsAreRecommendedAndRiskAsksFirst() throws {
        let idle = try #require(board([session(1)]).groups[0].rows[0].action)
        #expect(idle.title == "Fechar" && idle.isRecommended && idle.confirmation == nil)
        let running = try #require(board([session(1, status: "shell")]).groups[0].rows[0].action)
        #expect(!running.isRecommended && running.confirmation == "Tem um comando rodando. Fechar mesmo assim?")
        var holder = session(1)
        holder.backgroundSession = "outra"
        guard case .explain? = board([holder]).groups[0].rows[0].action?.effect else { Issue.record("não pode ser encerrada"); return }
    }

    @Test func onlyDisposableWorktreeCanBeDeletedAndItNamesWhatGitDoesNotKeep() throws {
        func worktree(_ state: WorktreeState, _ ignored: [String] = []) -> Worktree {
            Worktree(path: "/w", repository: "/p", branch: "b", state: state, looseFiles: 0, ignoredFiles: ignored, processesInside: 0)
        }
        for state in WorktreeState.allCases {
            let group = board([], [worktree(state)]).groups[0]
            // Com trabalho dentro abre a folha. Pronta, mas em uso, a pasta só é mostrada.
            #expect((group.rows + group.quiet)[0].action?.effect == (state.isDisposable ? .end : state == .doneInUse ? .reveal("/w") : .review))
        }
        let row = board([], [worktree(.dead, [".env", "a", "b", "c", "d"])]).groups[0].rows[0]
        #expect(row.detail == "já na main · 5 ignorados")
        #expect(row.action?.isRecommended == false && row.action?.confirmation == "Vão junto arquivos fora do git: .env, a, b e mais 2. Apagar?")
    }

    @Test func rowInActionStaysInPlaceAfterTheItemIsGone() {
        let before = board([session(1), session(2), session(3)]), held = before.groups[0].rows[1]
        let after = board([session(1), session(3)], holding: [held.id], previous: before)
        #expect(after.groups[0].rows == before.groups[0].rows)
        #expect(board([], holding: [held.id], previous: before).groups.map(\.rows) == [[held]])
        #expect(board([session(1), session(3)], previous: after).groups[0].rows.count == 2)
    }
}

@Suite struct SettledDirectoriesTests {
    @Test func passingCommandDoesNotCountAsOpenProcess() {
        func process(_ pid: Int32, age: TimeInterval) -> ProcessSample {
            ProcessSample(pid: pid, parent: 1, path: "/x", arguments: [], cwd: "/w/\(pid)", startedAt: now - age, memoryBytes: 0)
        }
        #expect(SnapshotBuilder.settledDirectories([process(1, age: 0.2), process(2, age: 30)], now: now) == ["/w/2"])
    }
}

@Suite struct LiveStreamTests {
    @Test func linesArriveAndTheCommandDiesWithTheReader() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = folder.appendingPathComponent("docker")
        try Data("#!/bin/sh\necho $$\nprintf 'um\\nmeia'\nsleep 0.2\necho ' linha'\nexec sleep 30\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let shell = Shell(tools: Tools(searchPath: [folder.path, "/usr/bin", "/bin"]))

        let reader = Task {
            var lines: [String] = []
            for await line in shell.lines(.docker, []) { lines.append(line); if lines.count == 3 { break } }
            return lines
        }
        let lines = await reader.value
        #expect(Array(lines.dropFirst()) == ["um", "meia linha"])
        let pid = try #require(Int32(lines[0]))
        for _ in 0..<50 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(kill(pid, 0) != 0)
    }
}
