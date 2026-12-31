import Foundation

extension Interior {
    func items(ofSimulator simulator: BackgroundItem) -> [ProcessItem] {
        guard case .simulator = simulator.kind else { return [] }
        let owner = Board.rowId(simulator)
        let app = #/\/data\/Containers\/Bundle\/Application\/[^\/]+\/([^\/]+)\.app\/[^\/]+$/#
        var items: [ProcessItem] = []
        var seen = Set<Int32>()
        for root in simulator.roots {
            guard tree.byPid[root.pid]?.startedAt == root.startedAt else { continue }
            var pending = tree.children(of: root.pid)
            while let process = pending.popLast() {
                guard seen.insert(process.pid).inserted else { continue }
                guard let match = BackgroundCollector.path(process).firstMatch(of: app) else {
                    pending += tree.children(of: process.pid)
                    continue
                }
                let question = "O app fecha no simulador e o teste que o usa falha. Encerrar mesmo assim?"
                items.append(make(process, String(match.1), "app no simulador", .ends(question), owner: owner, root: root.pid))
            }
        }
        return items
    }
}
