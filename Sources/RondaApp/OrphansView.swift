import RondaEngine
import SwiftUI

/// Processos antigos sem dono. A v1 só lista: o que é conhecido pode ser mantido e deixa de aparecer.
struct OrphansView: View {
    let monitor: RondaMonitor
    let orphans: [Board.Row]
    let kept: [Board.Row]
    @State private var showsKept = false

    private var isExpanded: Bool { monitor.isExpanded("orfaos", default: !orphans.isEmpty) }

    var body: some View {
        if !orphans.isEmpty || !kept.isEmpty {
            SectionHeader(title: "Órfãos", weight: Format.size(orphans.reduce(0) { $0 + ($1.bytes ?? 0) }), isExpanded: isExpanded, needsAttention: !isExpanded && !orphans.isEmpty) {
                monitor.setExpanded("orfaos", !isExpanded)
            }
            if isExpanded { Card { items } }
        }
    }

    @ViewBuilder private var items: some View {
        ForEach(orphans) { row in
            ItemRow(row: row, value: row.value(.memory), share: share(row)) { _ in CircleButton(symbol: "checkmark.circle", label: "Manter sempre: não listar de novo") { monitor.setKept(row, true) } }
        }
        if !kept.isEmpty {
            Disclosure(title: Format.count(kept.count, "mantido por você", "mantidos por você"), isExpanded: $showsKept)
            if showsKept {
                ForEach(kept) { row in
                    ItemRow(row: row, value: row.value(.memory), share: share(row)) { _ in CircleButton(symbol: "arrow.uturn.backward", label: "Voltar a listar") { monitor.setKept(row, false) } }
                }
            }
        }
    }

    private func share(_ row: Board.Row) -> Double {
        let peak = (orphans + kept).compactMap(\.bytes).max() ?? 0
        return peak == 0 ? 0 : (Double(row.bytes ?? 0) / Double(peak)).squareRoot()
    }
}
