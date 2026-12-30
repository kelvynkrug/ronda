import RondaEngine
import SwiftUI

/// Processos antigos sem dono. A v1 só lista: o que é conhecido pode ser mantido e deixa de aparecer.
struct OrphansView: View {
    let monitor: RondaMonitor
    let orphans: [Board.Row]
    let kept: [Board.Row]
    @State private var showsKept = false

    var body: some View {
        if !orphans.isEmpty || !kept.isEmpty { SectionHeader(title: "Órfãos").foregroundStyle(Theme.mudo) }
        ForEach(orphans) { row in
            ItemRow(row: row) { _ in button("checkmark.circle", "Manter sempre: não listar de novo") { monitor.setKept(row, true) } }
        }
        if !kept.isEmpty {
            Disclosure(title: Format.count(kept.count, "mantido por você", "mantidos por você"), isExpanded: $showsKept)
            if showsKept {
                ForEach(kept) { row in
                    ItemRow(row: row) { _ in button("arrow.uturn.backward", "Voltar a listar") { monitor.setKept(row, false) } }
                }
            }
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 24, height: 24).contentShape(.rect) }
            .buttonStyle(QuietButtonStyle())
            .help(label)
            .accessibilityLabel(label)
    }
}
