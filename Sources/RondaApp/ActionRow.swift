import RondaEngine
import SwiftUI

/// Linha de um item com a ação dele. Pergunta, andamento e retorno aparecem no lugar da própria linha.
struct ActionRow: View {
    let monitor: RondaMonitor
    let row: Board.Row
    let tint: Color
    let value: String?
    let share: Double

    var body: some View {
        if let activity = monitor.activities[row.id] {
            ActivityRow(
                activity: activity, icon: row.kind.icon, title: row.title, confirmTitle: row.action?.title ?? "Seguir",
                confirm: { monitor.confirm(row) }, dismiss: { monitor.dismiss(row.id) }, undo: { monitor.undo($0, on: row.id) }
            )
        } else {
            ItemRow(row: row, tint: tint, value: value, share: share) { button($0) }
        }
    }

    @ViewBuilder private func button(_ hovering: Bool) -> some View {
        // Em item sem pendência o botão só aparece quando o mouse chega, mas o VoiceOver o encontra sempre.
        let isVisible = row.needsAttention || row.kind == .stack || row.kind == .app || hovering
        if let action = row.action {
            Button(action.title) { monitor.act(on: row) }
                .buttonStyle(ActionButtonStyle(kind: action.isRecommended ? .filled : .outline))
                .help(action.help)
                .accessibilityLabel("\(action.title) \(row.title)")
                .frame(width: isVisible ? nil : 1)
                .opacity(isVisible ? 1 : 0.001)
        }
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
                Text(text).font(.system(size: 11.5)).foregroundStyle(color).lineLimit(3).fixedSize(horizontal: false, vertical: true)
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
        case .failed:
            Button("Entendi", action: dismiss).buttonStyle(ActionButtonStyle(kind: .plain))
        }
    }

    private var text: String {
        switch activity {
        case .confirming(let text), .done(let text, _): text
        case .running(let text): text + "…"
        case .failed(let text): text.prefix(1).uppercased() + text.dropFirst()
        }
    }

    private var color: Color {
        switch activity {
        case .confirming: Theme.ambar
        case .running: Theme.mudo
        case .done: Theme.menta
        case .failed: Theme.coral
        }
    }
}
