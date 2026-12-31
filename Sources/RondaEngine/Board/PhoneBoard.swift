import Foundation

/// A tela inicial do celular: primeiro o que sai sem perda, depois o que pede uma olhada e o que está em uso.
public struct PhoneBoard: Sendable, Equatable {
    public enum Section: String, Sendable, CaseIterable { case safe, watch, busy }

    public struct Item: Sendable, Equatable, Identifiable {
        public var row: Board.Row
        public var project: String?
        public var section: Section
        /// Já saiu ou está saindo. Fica no lugar para mostrar o retorno, sem contar nas somas.
        public var isLeaving = false
        public var id: String { row.id }
    }

    public var items: [Item]
    public var memory: SystemMemory
    public var cpuPercent: Double?

    public func items(in section: Section) -> [Item] { items.filter { $0.section == section } }
    public func bytes(in section: Section) -> UInt64 { items(in: section).filter { !$0.isLeaving }.reduce(0) { $0 + ($1.row.bytes ?? 0) } }

    init(_ snapshot: Snapshot, activities: [String: RondaMonitor.Activity], previous: PhoneBoard?) {
        memory = snapshot.memory
        cpuPercent = snapshot.load.cpuPercent
        let before = Dictionary((previous?.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let current = Board.catalog(snapshot).filter { [.session, .stack, .app].contains($0.row.kind) }.map { project, row in
            var row = row
            if let refusal = snapshot.target(of: row)?.remoteRefusal { row.action = Board.Action(title: "Ver", effect: .explain(refusal), help: "") }
            let section: Section = row.action?.isRecommended == true ? .safe : row.needsAttention ? .watch : .busy
            // Com pergunta ou retorno na tela, a linha não muda de grupo debaixo do dedo.
            let held = activities[row.id] == nil ? nil : before[row.id]?.section
            return Item(row: row, project: project, section: held ?? section, isLeaving: Self.isLeaving(activities[row.id]))
        }
        let present = Set(current.map(\.id))
        let gone = (previous?.items ?? []).filter { !present.contains($0.id) && activities[$0.id] != nil }.map { item in
            var item = item
            item.isLeaving = true
            return item
        }
        items = Board.stable((current + gone).sorted { ($0.row.bytes ?? 0) > ($1.row.bytes ?? 0) }, previous?.items)
    }

    private static func isLeaving(_ activity: RondaMonitor.Activity?) -> Bool {
        switch activity {
        case .running: true
        case .done(_, let entry): entry != nil
        case .confirming, .failed, .note, nil: false
        }
    }
}
