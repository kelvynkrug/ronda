#if DEBUG
import Foundation

/// Um Mac inventado, para testes e capturas que não podem mostrar o de ninguém.
enum SampleMac {
    static func snapshot(hasWorktrees: Bool = false) -> Snapshot {
        // Adiante de agora, para a leitura de verdade não tomar o lugar dele.
        let now = Date() + 86_400, gb = { (value: Double) in UInt64(value * 1_073_741_824) }
        func stack(_ name: String, _ ids: [(String, String, Double)], hours: Double) -> DockerStack {
            var stack = DockerStack(name: name, path: nil, containers: ids.map { DockerContainer(id: $0.0, name: "\(name)-\($0.1)") })
            for index in ids.indices {
                stack.containers[index].memoryBytes = gb(ids[index].2)
                stack.containers[index].cpuPercent = 1
                stack.containers[index].startedAt = now - hours * 3600
            }
            return stack
        }
        func session(_ pid: Int32, _ agent: AgentSession.Agent, _ name: String, _ size: Double, hours: Double, status: String? = "idle", resumable: Bool = true) -> AgentSession {
            var session = AgentSession(pid: pid, agent: agent, startedAt: now - hours * 3600, memoryBytes: gb(size), processCount: 4)
            (session.name, session.status, session.lastActivity, session.isResumable, session.cwd) = (name, status, now - (status == "busy" ? 5 : hours * 3600), resumable, "/Users/eu/projetos")
            (session.sessionId, session.projectDirectory, session.configDir) = ("s\(pid)", "/Users/eu/projetos", "/Users/eu/.claude")
            return session
        }
        func worktree(_ branch: String, _ repository: String, _ state: WorktreeState, days: Double, _ size: Double, loose: Int = 0) -> Worktree {
            var worktree = Worktree(path: "/Users/eu/worktrees/\(branch)", repository: "/Users/eu/\(repository)", branch: branch, head: "abc", state: state, looseFiles: loose, ignoredFiles: [], processesInside: 0, diskBytes: gb(size))
            (worktree.createdAt, worktree.lastTouched, worktree.isInBase, worktree.lastFetch) = (now - (days + 1) * 86_400, now - days * 86_400, state == .dead, now)
            return worktree
        }
        func app(_ pid: Int32, _ name: String, _ bundle: String, _ size: Double, _ processes: Int) -> MachineApp {
            MachineApp(pid: pid, name: name, path: "/Applications/\(name).app", bundleId: bundle, startedAt: now - 80_000, memoryBytes: gb(size), cpuPercent: 2, processCount: processes, canQuit: true)
        }
        let worktrees = hasWorktrees ? ["loja": [worktree("feat/cupom", "loja", .dead, days: 4, 0.9), worktree("fix/frete-gratis", "loja", .uncommitted, days: 6, 0.7, loose: 3)]] : [:]
        var snapshot = Snapshot(
            generatedAt: now, memory: SystemMemory(totalBytes: gb(48), usedBytes: gb(41.3), swapUsedBytes: gb(2), pressure: .warning),
            projects: [
                Project(name: "loja", path: "/Users/eu/loja", sessions: [session(910_001, .claude, "Revisar financeiro", 1.4, hours: 50)],
                        stacks: [stack("padaria", [("c1", "db", 1.2)], hours: 41), stack("loja-social", [("x1", "db", 1.2), ("x2", "studio", 0.64), ("x3", "storage", 0.51), ("x4", "realtime", 0.42), ("x5", "kong", 0.38)], hours: 41)], worktrees: worktrees["loja"] ?? []),
                Project(name: "painel", path: "/Users/eu/painel", sessions: [session(910_002, .claude, "Painel no iPhone com um nome comprido", 1.1, hours: 3, status: "busy"), session(910_003, .codex, "Testes do motor", 0.6, hours: 0.4)], stacks: [], worktrees: []),
                Project(name: "site", path: "/Users/eu/site", sessions: [session(910_004, .codex, "Trocar o banner", 0.9, hours: 70, resumable: false)], stacks: [], worktrees: []),
            ], repeatedCommands: [], orphans: [], warnings: []
        )
        snapshot.apps = [app(920_001, "Google Chrome", "x.chrome", 9.8, 50), app(920_002, "Orca", "com.stablyai.orca", 3.9, 31), app(920_003, "Xcode", "x.xcode", 2.9, 6), app(920_004, "Figma", "x.figma", 1.6, 9), app(920_005, "Tailscale", "io.tailscale.ipn.macsys", 0.1, 2)]
        (snapshot.load.cpuPercent, snapshot.load.cores, snapshot.load.gpuPercent, snapshot.load.chip) = (38, 12, 21, "Apple M5")
        (snapshot.load.diskTotalBytes, snapshot.load.diskFreeBytes) = (gb(926), gb(212))
        return snapshot
    }

    /// Com um pouco de tudo o que a lista mostra. `worktree` é uma pasta de verdade, para a folha ter o que ler.
    static func complete(worktree: String, repository: String) -> Snapshot {
        var snapshot = snapshot(hasWorktrees: true)
        let now = snapshot.generatedAt
        (snapshot.projects[0].worktrees[1].path, snapshot.projects[0].worktrees[1].repository) = (worktree, repository)
        snapshot.orphans = [Orphan(pid: 930_001, name: "vite", cwd: "/Users/eu/loja", startedAt: now - 3 * 86_400, memoryBytes: 410 << 20), Orphan(pid: 930_002, name: "watchman", cwd: nil, startedAt: now - 9 * 86_400, memoryBytes: 88 << 20)]
        snapshot.repeatedCommands = [RepeatedCommand(name: "playwright-mcp", copies: 4, memoryBytes: 610 << 20, sessionPids: [910_001, 910_002, 910_003, 910_004], pids: [940_001, 940_002, 940_003, 940_004])]
        snapshot.ports = [PortUse(port: 5173, pid: 930_001, name: "vite", path: "/usr/local/bin/node", isLocalOnly: true, owner: nil), PortUse(port: 54322, pid: 940_010, name: "db", path: "", isLocalOnly: false, owner: "stack|loja-social", isDocker: true)]
        return snapshot
    }

    static var disk: [DiskInventory.Source: [DiskItem]] {
        func item(_ kind: DiskItem.Kind, _ name: String, _ version: String?, _ gigabytes: Double, days: Double, projects: [String] = []) -> DiskItem {
            var item = DiskItem(kind: kind, name: name, version: version, bytes: UInt64(gigabytes * 1_073_741_824), date: Date() - days * 86_400)
            item.demand.projects = projects
            return item
        }
        return [
            .simulators: [item(.simulator(udid: "A1"), "iPhone 17 Pro", "iOS 26.2", 7.4, days: 41), item(.simulator(udid: "A2"), "iPad Air", "iOS 26.2", 3.1, days: 88), item(.simulator(udid: "A3"), "iPhone SE", "iOS 18.4", 2.2, days: 2)],
            .images: [item(.image(id: "i1", references: ["postgres:16"]), "postgres", "16", 0.6, days: 30, projects: ["loja"]), item(.image(id: "i2", references: ["node:20"]), "node", "20", 1.6, days: 120), item(.image(id: "i3", references: ["redis:7"]), "redis", "7", 0.2, days: 64)],
            .npm: [item(.npmCache(path: "/Users/eu/.npm/_cacache"), "Cache do npm", nil, 2.8, days: 1)],
            .runtimes: [item(.runtime(id: "r1"), "iOS 18.4", nil, 7.1, days: 200), item(.runtime(id: "r2"), "iOS 26.2", nil, 8.3, days: 50)],
            .trash: [item(.trash(path: "/Users/eu/.Trash"), "Lixeira", nil, 5.9, days: 1)],
        ]
    }
}
#endif
