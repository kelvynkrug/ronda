import Foundation
import Testing
@testable import RondaEngine

struct PortUseTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func process(_ pid: Int32, _ parent: Int32, _ path: String, _ arguments: [String] = []) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: path, arguments: [path] + arguments, cwd: nil, startedAt: start, memoryBytes: 10)
    }

    private func uses(_ ports: [ListeningPort], _ processes: [ProcessSample], sessions: [AgentSession] = [], stacks: [DockerStack] = [], apps: AppCollector.Result = .init(), inside: [String: [ProcessItem]] = [:]) -> [PortUse] {
        PortUse.collect(ports, ProcessTree(processes), sessions: sessions, stacks: stacks, apps: apps, inside: inside)
    }

    private func snapshot(_ ports: [PortUse], sessions: [AgentSession] = [], stacks: [DockerStack] = [], inside: [String: [ProcessItem]] = [:]) -> Snapshot {
        var data = Snapshot(
            generatedAt: start + 600, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal),
            projects: [Project(name: "p", path: "/p", sessions: sessions, stacks: stacks, worktrees: [])], repeatedCommands: [], orphans: [], warnings: []
        )
        (data.ports, data.inside) = (ports, inside)
        return data
    }

    private var session: AgentSession { AgentSession(pid: 5, agent: .claude, cwd: "/p", startedAt: start, memoryBytes: 10, processCount: 3, name: "Login") }

    /// O servidor que o agente deixou no ar sai pelo comando dele, e não fechando a sessão.
    @Test func serverStartedByASessionEndsAlone() throws {
        let item = ProcessItem(pid: 6, startedAt: start, path: "/bin/zsh", name: "vite", note: "comando", memoryBytes: 10, pids: [6, 7], owner: Board.rowId(session), root: 5, fate: .ends("Para o comando?"))
        let inside = [Board.rowId(session): [item]]
        let found = uses([ListeningPort(port: 3000, pid: 7, isLocalOnly: true)], [process(5, 1, "/x/claude"), process(6, 5, "/bin/zsh"), process(7, 6, "/x/vite")], sessions: [session], inside: inside)
        #expect(found.map(\.owner) == [item.id])
        let data = snapshot(found, sessions: [session], inside: inside), row = try #require(Board(data).ports.first)
        #expect(row.title == "Porta 3000" && row.detail == "vite · Login")
        #expect(row.action?.title == "Encerrar" && row.action?.confirmation == "Para o comando?")
        #expect(data.target(of: row) == .process(item))
    }

    @Test func publishedPortBelongsToTheContainer() throws {
        let container = DockerContainer(id: "c1", name: "app-db-1", startedAt: start, ports: [5432]), stack = DockerStack(name: "app", path: nil, containers: [container])
        var apps = AppCollector.Result()
        apps.dockerPids = [9]
        let docker = process(9, 1, "/Applications/Docker.app/Contents/MacOS/com.docker.backend"), local = process(10, 1, "/x/postgres")
        // A mesma porta pode estar num container e num programa do Mac, em endereços diferentes.
        let found = uses([ListeningPort(port: 5432, pid: 9, isLocalOnly: false), ListeningPort(port: 5432, pid: 10, isLocalOnly: true)], [docker, local], stacks: [stack], apps: apps)
        #expect(found.map(\.owner) == [Board.rowId(container), nil])
        let data = snapshot(found, stacks: [stack]), row = try #require(Board(data).ports.first { $0.action?.title == "Parar" })
        #expect(row.detail == "db · app · aberta na rede")
        #expect(data.target(of: row) == .container(container, stack))
    }

    /// Um agente dentro do app só explica. A peça do próprio app responde por ele.
    @Test func agentInsideAnAppIsNotTheApp() throws {
        let app = MachineApp(pid: 40, name: "Editor", path: "/Applications/Editor.app", startedAt: start, memoryBytes: 10, processCount: 3, canQuit: true), owner = Board.rowId(app)
        func item(_ pid: Int32, _ path: String, _ pids: [Int32]) -> ProcessItem {
            ProcessItem(pid: pid, startedAt: start, path: path, name: "x", note: "", memoryBytes: 1, pids: pids, owner: owner, root: 40, fate: .stays("É um agente e pode estar trabalhando"))
        }
        var apps = AppCollector.Result()
        (apps.apps, apps.members) = ([app], [app.path: [40, 41, 42, 43]])
        let inside = [owner: [item(41, "/opt/codex", [41, 42]), item(43, app.path + "/Contents/Helper", [43])]]
        let list = [process(40, 1, app.path + "/Contents/MacOS/Editor"), process(41, 40, "/opt/codex"), process(42, 41, "/x/vite"), process(43, 40, app.path + "/Contents/Helper")]
        let found = uses([ListeningPort(port: 5173, pid: 42, isLocalOnly: true), ListeningPort(port: 6768, pid: 43, isLocalOnly: true)], list, apps: apps, inside: inside)
        #expect(found.map(\.owner) == [inside[owner]?.first?.id, owner])
        var data = snapshot(found, inside: inside)
        data.apps = [app]
        let rows = Board(data).ports
        guard case .explain(let text)? = rows.first?.action?.effect else { Issue.record("deveria explicar"); return }
        #expect(text.contains("agente") && rows.last?.action?.title == "Sair")
    }

    @Test func dynamicPortsAndInheritedPortsStayOut() {
        let list = [process(20, 1, "/x/server"), process(21, 20, "/x/server")]
        let ports = [ListeningPort(port: 8000, pid: 20, isLocalOnly: true), ListeningPort(port: 8000, pid: 21, isLocalOnly: true), ListeningPort(port: 50_000, pid: 20, isLocalOnly: true)]
        #expect(uses(ports, list).map(\.pid) == [20])
    }

    @Test func systemPortExplainsHowToFreeIt() throws {
        let found = uses([ListeningPort(port: 5000, pid: 30, isLocalOnly: false)], [process(30, 1, "/System/Library/CoreServices/AirPlay Receiver.app/Contents/MacOS/AirPlay Receiver")])
        let data = snapshot(found), row = try #require(Board(data).ports.first)
        guard case .explain(let text)? = row.action?.effect else { Issue.record("deveria explicar"); return }
        #expect(text.contains("Receptor AirPlay") && data.target(of: row) == nil)
    }

    /// Encerrado, o programa solta a porta na hora, e o retorno precisa continuar na tela.
    @Test func freedPortStaysWhileItShowsTheResult() throws {
        let first = Board(snapshot(uses([ListeningPort(port: 8000, pid: 20, isLocalOnly: true)], [process(20, 1, "/x/server")]))), id = try #require(first.ports.first?.id)
        #expect(Board(snapshot([]), holding: [id], previous: first).ports.map(\.id) == [id])
        #expect(Board(snapshot([]), previous: first).ports.isEmpty)
    }

    @Test func portsStayOutOfTheJSON() throws {
        let data = snapshot([PortUse(port: 3000, pid: 1, name: "vite", path: "/x/vite", isLocalOnly: true)])
        #expect(!String(decoding: try JSONEncoder().encode(data), as: UTF8.self).contains("vite"))
    }
}
