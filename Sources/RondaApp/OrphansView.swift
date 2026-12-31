import RondaEngine
import SwiftUI

/// Processos antigos sem dono. O que é conhecido pode ser mantido e deixa de aparecer. Aberta, a linha mostra o que dá para encerrar.
struct OrphansView: View {
    let monitor: RondaMonitor
    let orphans: [Board.Row]
    let kept: [Board.Row]
    @State private var showsKept = false

    private var isExpanded: Bool { monitor.isExpanded("orfaos", default: !orphans.isEmpty) }

    var body: some View {
        if !orphans.isEmpty || !kept.isEmpty {
            SectionHeader(title: "Órfãos", weight: Format.size(orphans.reduce(0) { $0 + ($1.bytes ?? 0) }), isExpanded: isExpanded, notice: isExpanded || orphans.isEmpty ? nil : ("\(orphans.count) para olhar", false)) {
                monitor.setExpanded("orfaos", !isExpanded)
            }
            if isExpanded { Card { items } }
        }
    }

    @ViewBuilder private var items: some View {
        ForEach(orphans) { row in
            OpenableRow(monitor: monitor, row: row, share: share(row)) { button("Manter", "Continua no ar e deixa de aparecer nesta lista.", row, true) }
        }
        if !kept.isEmpty {
            Disclosure(title: Format.count(kept.count, "mantido por você", "mantidos por você"), isExpanded: $showsKept)
            if showsKept {
                ForEach(kept) { row in
                    OpenableRow(monitor: monitor, row: row, share: share(row)) { button("Listar", "Volta a aparecer entre os órfãos.", row, false) }
                }
            }
        }
    }

    private func button(_ title: String, _ hint: String, _ row: Board.Row, _ keep: Bool) -> some View {
        Button(title) { monitor.setKept(row, keep) }.buttonStyle(ActionButtonStyle(kind: .soft)).hint(hint).accessibilityLabel("\(title) \(row.title)")
    }

    private func share(_ row: Board.Row) -> Double {
        let peak = (orphans + kept).compactMap(\.bytes).max() ?? 0
        return peak == 0 ? 0 : (Double(row.bytes ?? 0) / Double(peak)).squareRoot()
    }
}
