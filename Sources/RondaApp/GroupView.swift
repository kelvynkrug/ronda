import RondaEngine
import SwiftUI

struct GroupView: View {
    let monitor: RondaMonitor
    let board: Board
    let group: Board.Group
    var startsExpanded = false
    @State private var showsQuiet = false

    private var isExpanded: Bool { startsExpanded || group.title.isEmpty || monitor.isExpanded(group.id, default: group.hasPending) }

    var body: some View {
        // Sem agrupamento há um grupo só, e ele não precisa de título.
        if !group.title.isEmpty {
            SectionHeader(
                title: group.title, weight: group.weight(board.arrangement.order), isExpanded: isExpanded,
                needsAttention: !isExpanded && group.needsAttention, presence: isExpanded ? nil : group.presence, toggle: { monitor.setExpanded(group.id, !isExpanded) }
            ) {
                if let closing = group.closing, !closing.isActive {
                    CircleButton(symbol: "power", label: "Encerrar projeto \(group.title)", hint: "Encerrar projeto: \(closing.note) sem perda. Mostra a lista antes.") { monitor.start(closing) }
                }
            }
            .help(isExpanded ? "" : group.summary)
        }
        // Aparece mesmo com o projeto recolhido: a pergunta foi pedida pelo título.
        if let closing = group.closing, closing.isActive { BatchCard(monitor: monitor, batch: closing) }
        if isExpanded {
            ForEach(group.tasks) { BatchCard(monitor: monitor, batch: $0) }
            if !(group.rows.isEmpty && group.quiet.isEmpty) {
                Card {
                    ForEach(group.rows) { row($0) }
                    if group.hasPending, !group.quiet.isEmpty { Disclosure(title: group.quietSummary, isExpanded: $showsQuiet) }
                    if !group.hasPending || showsQuiet || startsExpanded { ForEach(group.quiet) { row($0) } }
                }
            }
        }
    }

    @ViewBuilder private func row(_ row: Board.Row) -> some View {
        ActionRow(
            monitor: monitor, row: row,
            value: row.value(board.arrangement.order), share: board.share(of: row)
        )
        if row.action?.effect == .open, monitor.isExpanded(row.id, default: false) { RowParts(monitor: monitor, board: board, row: row) }
    }
}
