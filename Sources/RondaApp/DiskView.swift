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
    /// Listas que ficam atrás de um botão, por quase não pesarem ou por ainda serem pedidas.
    @State var revealed: Set<DiskInventory.Source> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            note(DiskInventory.note).padding(.bottom, 8)
            let single = monitor.diskRows(.npm) + monitor.diskRows(.trash)
            if !single.isEmpty { card(single).padding(.bottom, 6) }
            if monitor.disk.failed.contains(.npm) { note(monitor.disk.note(.npm)).padding(.bottom, 6) }
            section(.simulators)
            section(.images)
            section(.runtimes)
        }
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 16, trailing: 12))
        .task { await monitor.readDisk() }
    }

    @ViewBuilder private func section(_ source: DiskInventory.Source) -> some View {
        let rows = monitor.diskRows(source), rest = rows.filter { DiskInventory.isAside($0, source) }, shown = rows.filter { !DiskInventory.isAside($0, source) }, id = "disco|\(source)", isOpen = monitor.isExpanded(id, default: false)
        SectionHeader(title: DiskInventory.title(source), weight: shown.isEmpty ? "" : Format.size(total(source == .images ? shown : rows)), isExpanded: isOpen, notice: isOpen || source != .simulators ? nil : DiskInventory.idleNotice(rows, at: Date()).map { ($0, false) }) { monitor.setExpanded(id, !isOpen) }
        if isOpen {
            note(monitor.disk.note(source, isEmpty: rows.isEmpty)).padding(.bottom, 6)
            if !monitor.disk.failed.contains(source) {
                if !shown.isEmpty { card(shown) }
                if !rest.isEmpty {
                    let isRevealed = revealed.contains(source)
                    Button(isRevealed ? "Esconder" : DiskInventory.aside(rest.count, source) + ", " + Format.size(total(rest))) { revealed.formSymmetricDifference([source]) }
                        .buttonStyle(ActionButtonStyle(kind: .soft)).padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                    if isRevealed { card(rest) }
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
