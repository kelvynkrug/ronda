import RondaEngine
import SwiftUI

/// O que a Ronda já fez, com o caminho de volta de cada ação.
struct HistoryView: View {
    let monitor: RondaMonitor
    var sampleMetric: Baseline.Summary?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MetricCard(monitor: monitor, sample: sampleMetric)
            if let entries = monitor.history, !entries.isEmpty {
                ForEach(entries) { row($0) }
            } else {
                VStack(spacing: 6) {
                    Text(monitor.history == nil ? "Não foi possível ler o histórico" : "Nada por aqui ainda").font(.system(size: 13, weight: .semibold))
                    Text(monitor.history == nil ? "As ações ficam bloqueadas até o arquivo voltar a abrir." : "O que você fechar, parar ou apagar aparece aqui, com como desfazer.")
                        .font(.system(size: 12)).foregroundStyle(Theme.mudo).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .padding(.horizontal, 24)
            }
        }
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 12, trailing: 12))
    }

    @ViewBuilder private func row(_ entry: HistoryEntry) -> some View {
        let id = RondaMonitor.historyRow(entry)
        if let activity = monitor.activities[id] {
            ActivityRow(activity: activity, icon: entry.icon, title: entry.title, confirmTitle: "", confirm: {}, dismiss: { monitor.dismiss(id) }, undo: { _ in })
        } else {
            HStack(spacing: 10) {
                RowIcon(name: entry.icon, color: entry.state == .failed ? Theme.coral : Theme.mudo)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(detail(entry)).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                Spacer(minLength: 4)
                if entry.canUndo, let label = entry.undo.label {
                    Button(label) { monitor.undo(entry, on: id) }
                        .buttonStyle(ActionButtonStyle(kind: .outline))
                        .accessibilityLabel("\(label) \(entry.title)")
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .opacity(entry.state == .undone ? 0.7 : 1)
            .hint("\(entry.title)\n\(detail(entry))\n\(entry.date.formatted(date: .abbreviated, time: .shortened))")
        }
    }

    private func detail(_ entry: HistoryEntry) -> String {
        let when = ["há " + Format.elapsed(from: entry.date, to: Date()), entry.project, entry.isRemote == true ? "pelo iPhone" : nil].compactMap(\.self).joined(separator: " · ")
        return switch entry.state {
        case .undone: "\(when) · desfeita"
        case .failed: "\(when) · falhou: \(entry.detail)"
        case .running: "\(when) · em andamento"
        case .done: "\(when) · \(entry.detail)"
        }
    }
}

private extension HistoryEntry {
    var icon: String {
        switch undo {
        case .startStack: "shippingbox"
        case .restoreWorktree: "arrow.triangle.branch"
        case .restoreFiles: "doc.on.doc"
        case .openApp: "macwindow"
        case .bootSimulator: "iphone"
        case .resumeSession, .none: "terminal"
        }
    }
}
