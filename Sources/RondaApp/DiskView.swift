import RondaEngine
import SwiftUI

struct DiskHeader: View {
    let monitor: RondaMonitor
    let back: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            CircleButton(symbol: "chevron.left", label: "Voltar", hint: "Voltar (Esc)", action: back).keyboardShortcut(.cancelAction)
            Text("Disco").font(Theme.rounded(15)).accessibilityAddTraits(.isHeader)
            Spacer()
            if monitor.isReadingDisk {
                Text("Medindo…").font(.system(size: 11.5)).foregroundStyle(Theme.mudo).padding(.trailing, 6)
            } else {
                CircleButton(symbol: "arrow.clockwise", label: "Medir de novo", hint: "Medir tudo de novo (⌘R)") { Task { await monitor.readDisk(fresh: true) } }
                    .keyboardShortcut("r")
            }
        }
        .padding(EdgeInsets(top: 11, leading: 10, bottom: 6, trailing: 10))
    }
}

/// O que ocupa espaço fora das worktrees. Um item por vez, porque nada daqui tem volta.
struct DiskView: View {
    let monitor: RondaMonitor
    @State private var showsUnused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            note("Um item por vez e sempre com pergunta: o que sai por aqui não tem volta.").padding(.bottom, 8)
            let single = monitor.diskRows(.npm) + monitor.diskRows(.trash)
            if !single.isEmpty { card(single).padding(.bottom, 6) }
            if monitor.disk.failed.contains(.npm) { note("Não deu para medir o cache do npm.").padding(.bottom, 6) }
            section(.simulators, "Simuladores", "Do que está parado há mais tempo ao mais recente. Vão junto os apps e os dados do aparelho.")
            section(.images, "Imagens do Docker", "Nenhum container usa, nem parado. Mas um projeto com a stack derrubada pode pedir a dele de novo: confira a versão. A última de cada nome fica de fora" + (monitor.disk.newestImages > 0 ? ", \(monitor.disk.newestImages) ao todo" : "") + ".")
            section(.runtimes, "Versões do iOS", "São usadas pelos simuladores. Apagar é pelo Xcode, em Ajustes, Componentes.")
        }
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 16, trailing: 12))
        .task { await monitor.readDisk() }
    }

    @ViewBuilder private func section(_ source: DiskInventory.Source, _ name: String, _ text: String) -> some View {
        let rows = monitor.diskRows(source), id = "disco|\(source)", isOpen = monitor.isExpanded(id, default: false)
        SectionHeader(title: name, weight: rows.isEmpty ? "" : Format.size(total(rows)), isExpanded: isOpen, notice: isOpen || source != .simulators ? nil : DiskInventory.idleNotice(rows, at: Date()).map { ($0, false) }) { monitor.setExpanded(id, !isOpen) }
        if isOpen {
            if monitor.disk.failed.contains(source) {
                note(source == .images ? "O Docker está fechado ou não respondeu. Abra-o para ver as imagens." : "Não foi possível ler.")
            } else if rows.isEmpty {
                note(monitor.disk.items[source] == nil ? "Medindo…" : "Nada para apagar aqui.")
            } else {
                note(text).padding(.bottom, 6)
                // Os que nunca foram usados quase não pesam e só alongariam a lista.
                let rest = source == .simulators ? rows.filter { $0.since == nil && $0.presence == nil } : []
                card(rows.filter { row in !rest.contains { $0.id == row.id } })
                if !rest.isEmpty {
                    Button(showsUnused ? "Esconder os que nunca foram usados" : Format.count(rest.count, "nunca foi usado", "nunca foram usados") + ", \(Format.size(total(rest)))") { showsUnused.toggle() }
                        .buttonStyle(ActionButtonStyle(kind: .soft)).padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                    if showsUnused { card(rest) }
                }
            }
        }
    }

    private func card(_ rows: [Board.Row]) -> some View {
        VStack(spacing: 0) { ForEach(rows) { ActionRow(monitor: monitor, row: $0, value: $0.bytes.map(Format.size), share: nil) } }
            .padding(4)
            .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func total(_ rows: [Board.Row]) -> UInt64 { rows.reduce(0) { $0 + ($1.bytes ?? 0) } }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
    }
}
