import Foundation

/// Uma porta aberta e a linha de quem a ocupa.
struct PortUse: Sendable, Equatable {
    var port: UInt16
    var pid: Int32
    var name: String
    var path: String
    var isLocalOnly: Bool
    /// Id da linha que encerra quem está na porta. `nil` quando não é nada que a Ronda acompanhe.
    var owner: String?
    var isDocker = false

    /// Daqui para cima o macOS sorteia portas para uso interno dos programas.
    private static let firstDynamic: UInt16 = 49152

    static func collect(
        _ ports: [ListeningPort], _ tree: ProcessTree, sessions: [AgentSession], stacks: [DockerStack], apps: AppCollector.Result, inside: [String: [ProcessItem]]
    ) -> [PortUse] {
        let containers = stacks.flatMap(\.containers), items = inside.values.flatMap(\.self)
        func owner(_ pid: Int32) -> String? {
            // Entre o app e o programa que ele abriu, vale o que estiver mais perto da porta.
            if let item = items.filter({ $0.pids.contains(pid) }).min(by: { $0.pids.count < $1.pids.count }) {
                // Peça do próprio app responde por ele. O resto que não pode ser encerrado, como um agente, explica o motivo em vez de oferecer sair do app inteiro.
                let isPiece = item.pid == item.root || apps.apps.contains { Board.rowId($0) == item.owner && item.path.hasPrefix($0.path + "/") }
                if item.question != nil || !isPiece { return item.id }
            }
            let line = [pid] + tree.ancestors(of: pid).map(\.pid)
            for pid in line {
                if let session = sessions.first(where: { $0.pid == pid }) { return Board.rowId(session) }
                if let item = apps.background.items.first(where: { $0.roots.contains { $0.pid == pid } }) { return Board.rowId(item) }
            }
            return apps.apps.first { apps.members[$0.path]?.contains(pid) == true }.map(Board.rowId)
        }
        var seen = Set<String>()
        return ports.compactMap { found in
            guard let process = tree.byPid[found.pid] else { return nil }
            // Processo filho que herdou a porta de quem a abriu.
            let above = Set(tree.ancestors(of: found.pid).map(\.pid))
            guard !ports.contains(where: { $0.port == found.port && above.contains($0.pid) }) else { return nil }
            // Quem escuta por um container é o próprio Docker.
            let container = apps.dockerPids.contains(found.pid) ? containers.first { $0.ports.contains(found.port) } : nil
            guard found.port < firstDynamic || container != nil else { return nil }
            let use = PortUse(
                port: found.port, pid: found.pid, name: container?.name ?? Interior.name(process), path: BackgroundCollector.path(process), isLocalOnly: found.isLocalOnly,
                owner: container.map(Board.rowId) ?? owner(found.pid), isDocker: apps.dockerPids.contains(found.pid)
            )
            // O mesmo programa pode escutar por mais de um processo.
            return seen.insert(Board.rowId(use)).inserted ? use : nil
        }
    }

    /// Por que não dá para liberar a porta por aqui.
    var explanation: String {
        if path.hasPrefix("/System/"), [5000, 7000].contains(port) {
            return "É o Receptor AirPlay do macOS. Para liberar a porta, abra os Ajustes do Sistema, busque por AirPlay e desligue o receptor"
        }
        if isDocker { return "É do próprio Docker. Para liberar, encerre o Docker em Máquina" }
        return path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") ? "Faz parte do macOS, que o abre e fecha sozinho" : "Outro programa o mantém aberto. Feche por ele para liberar a porta"
    }
}
