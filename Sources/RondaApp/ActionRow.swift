import RondaEngine
import SwiftUI

/// Linha de um item com a ação dele. Pergunta, andamento e retorno aparecem no lugar da própria linha.
struct ActionRow: View {
    let monitor: RondaMonitor
    let row: Board.Row
    let value: String?
    /// `nil` tira a barra de comparação.
    let share: Double?

    var body: some View {
        if let activity = monitor.activity(row.id) {
            ActivityRow(
                activity: activity, icon: row.kind.icon, title: row.title, confirmTitle: monitor.confirmTitle(row.id) ?? row.action?.title ?? "Seguir",
                confirm: { monitor.confirm(row.id) }, dismiss: { monitor.dismiss(row.id) }, undo: { monitor.undo($0, on: row.id) }
            )
        } else {
            ItemRow(row: row, value: value, share: share, isOpen: row.opens ? monitor.isOpen(row) : nil, open: canOpen ? { monitor.toggle(row) } : nil) { button }
        }
    }

    private var canOpen: Bool { row.opens || row.kind == .worktree }

    @ViewBuilder private var button: some View {
        HStack(spacing: 2) {
            if let removal = row.removal {
                CircleButton(symbol: "trash", label: "\(removal.title) \(row.title)", hint: removal.help) { monitor.trashFolder(on: row.id) }
            }
            main
        }
    }

    @ViewBuilder private var main: some View {
        if let action = row.action {
            let isOpen = action.effect == .open && monitor.isOpen(row)
            Button(isOpen ? "Recolher" : action.title) { if action.effect == .open { monitor.toggle(row) } else { monitor.act(on: row.id) } }
                .buttonStyle(ActionButtonStyle(kind: action.isRecommended ? .filled : .soft))
                .hint(action.help)
                .accessibilityLabel("\(isOpen ? "Recolher" : action.title) \(row.title)")
        }
    }
}

/// Linha com botão próprio que também abre no que há dentro dela.
struct OpenableRow<Accessory: View>: View {
    let monitor: RondaMonitor
    let row: Board.Row
    let share: Double
    @ViewBuilder var accessory: Accessory

    var body: some View {
        ItemRow(row: row, value: row.value(.memory), share: share, isOpen: row.opens ? monitor.isOpen(row) : nil, open: row.opens ? { monitor.toggle(row) } : nil) { accessory }
        if row.opens, monitor.isOpen(row) { RowParts(monitor: monitor, board: nil, row: row) }
    }
}

/// Os itens de uma linha aberta, num bloco recuado logo abaixo dela.
struct RowParts: View {
    let monitor: RondaMonitor
    /// `nil` fora da lista, onde vale a memória.
    let board: Board?
    let row: Board.Row
    @State private var showsAll = false
    @State private var showsPieces = false

    private static let visible = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let story = monitor.stories[row.id] { StoryView(story: story) { monitor.revealFolder(of: row.id) } }
            if let tabs = monitor.tabs[row.id] { TabsView(monitor: monitor, id: row.id, tabs: tabs) }
            if !row.parts.isEmpty, monitor.stories[row.id] != nil || monitor.tabs[row.id] != nil { PartsTitle(text: "Processos") }
            // Esconder um item só gastaria a mesma linha.
            let pieces = row.parts.filter(\.isPiece), items = pieces.count > 1 ? row.parts.filter { !$0.isPiece } : row.parts
            let shown = showsAll || items.count <= Self.visible + 1 ? items : Array(items.prefix(Self.visible))
            ForEach(shown) { line($0) }
            if shown.count < items.count || showsAll {
                Disclosure(title: showsAll ? "Mostrar só os maiores" : "Ver todos os \(items.count)", isExpanded: $showsAll)
            }
            // O que não dá para encerrar sozinho ficaria repetindo "Ver" na frente do que dá.
            if pieces.count > 1 {
                Disclosure(title: "\(items.isEmpty ? "" : "mais ")\(pieces.count) que fazem parte dele · \(Format.size(pieces.reduce(0) { $0 + ($1.bytes ?? 0) }))", isExpanded: $showsPieces)
                if showsPieces { ForEach(pieces) { line($0) } }
            }
            if let footnote = row.footnote, !footnote.isEmpty {
                Text(footnote).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 4, leading: 10, bottom: 8, trailing: 10))
            }
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 6, trailing: 0))
    }

    @ViewBuilder private func line(_ part: Board.Row) -> some View {
        ActionRow(monitor: monitor, row: part, value: part.value(board?.arrangement.order ?? .memory), share: board.map { $0.share(of: part, in: row) })
        if part.opens, monitor.isOpen(part) { AnyView(RowParts(monitor: monitor, board: board, row: part)) }
    }
}

struct ActivityRow: View {
    let activity: RondaMonitor.Activity
    let icon: String
    let title: String
    let confirmTitle: String
    let confirm: () -> Void
    let dismiss: () -> Void
    let undo: (HistoryEntry) -> Void

    var body: some View {
        HStack(spacing: 10) {
            leading
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(text).font(.system(size: 11.5)).foregroundStyle(color).lineLimit(12).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .onChange(of: text, initial: true) { AccessibilityNotification.Announcement("\(title): \(text)").post() }
    }

    @ViewBuilder private var leading: some View {
        switch activity {
        case .confirming: RowIcon(name: icon)
        case .running: ProgressView().controlSize(.small).frame(width: 30, height: 30)
        case .done: RowIcon(name: "checkmark", color: Theme.menta)
        case .failed: RowIcon(name: "exclamationmark", color: Theme.coral)
        case .note: RowIcon(name: icon)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch activity {
        case .confirming:
            Button("Cancelar", action: dismiss).buttonStyle(ActionButtonStyle(kind: .plain))
            Button(confirmTitle, action: confirm).buttonStyle(ActionButtonStyle(kind: .warning))
        case .running: EmptyView()
        case .done(_, let entry):
            if let entry, let label = entry.undo.label {
                Button(label) { undo(entry) }.buttonStyle(ActionButtonStyle(kind: .outline))
            }
        case .failed, .note:
            Button("Entendi", action: dismiss).buttonStyle(ActionButtonStyle(kind: .plain))
        }
    }

    private var text: String {
        switch activity {
        case .confirming(let text), .done(let text, _), .note(let text): text
        case .running(let text): text + "…"
        case .failed(let text): text.prefix(1).uppercased() + text.dropFirst()
        }
    }

    private var color: Color {
        switch activity {
        case .confirming: Theme.ambar
        case .running, .note: Theme.mudo
        case .done: Theme.menta
        case .failed: Theme.coral
        }
    }
}
