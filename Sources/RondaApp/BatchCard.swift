import RondaEngine
import SwiftUI

/// Cartão de várias ações juntas: o que entra, o que se perde, cada passo andando e o resultado.
struct BatchCard: View {
    let monitor: RondaMonitor
    let batch: Batch

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                leading
                VStack(alignment: .leading, spacing: 1) {
                    Text(batch.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(status.text).font(.system(size: 11.5)).foregroundStyle(status.color).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                buttons
            }
            VStack(alignment: .leading, spacing: 5) { 
                ForEach(batch.steps) { step in
                    BatchStepRow(step: step, toggle: batch.phase == .confirming && batch.canChoose ? { monitor.toggle(step, in: batch) } : nil)
                }
            }
            .padding(.leading, 40)
            if !batch.left.isEmpty, batch.phase == .confirming { left.padding(.leading, 40) }
        }
        .padding(10)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.elevado) }
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .onChange(of: batch.phase) { AccessibilityNotification.Announcement("\(batch.title): \(status.text)").post() }
    }

    @ViewBuilder private var leading: some View {
        switch batch.phase {
        case .ready, .confirming: RowIcon(name: icon, color: batch.kind == .project ? Theme.mudo : Theme.menta)
        case .running: ProgressView().controlSize(.small).frame(width: 30, height: 30)
        case .done: RowIcon(name: "checkmark", color: Theme.menta)
        case .failed: RowIcon(name: "exclamationmark", color: Theme.coral)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch batch.phase {
        case .ready:
            Button("Fechar tarefa") { monitor.start(batch) }
                .buttonStyle(ActionButtonStyle(kind: batch.hasRisk ? .outline : .filled))
                .hint("Faz os passos abaixo em ordem e para no primeiro erro. Cada um pode ser desfeito no Histórico.")
                .accessibilityLabel("Fechar tarefa \(batch.title)")
        case .confirming:
            Button("Cancelar") { monitor.dismiss(batch.id) }.buttonStyle(ActionButtonStyle(kind: .plain))
            Button(confirmTitle) { monitor.confirm(batch) }.buttonStyle(ActionButtonStyle(kind: batch.hasRisk ? .warning : .filled)).disabled(batch.included.isEmpty)
        case .running: EmptyView()
        case .done, .failed: Button("Entendi") { monitor.dismiss(batch.id) }.buttonStyle(ActionButtonStyle(kind: .plain))
        }
    }

    private var icon: String { switch batch.kind { case .task: "checkmark.seal"; case .project: "power"; case .sweep: "sparkles" } }
    private var confirmTitle: String { switch batch.kind { case .task: "Fechar"; case .project: "Encerrar"; case .sweep: "Liberar" } }

    /// Na conferência, o total acompanha o que está marcado.
    private var chosen: String {
        let freed = batch.freed
        let parts = [freed.memory > 0 ? Format.size(freed.memory) + " de memória" : nil, freed.disk > 0 ? Format.size(freed.disk) + " para a Lixeira" : nil].compactMap(\.self)
        return batch.included.isEmpty ? "Nada marcado." : (parts.isEmpty ? "" : parts.joined(separator: " e ") + ". ") + "Dá para desfazer pelo Histórico."
            + (batch.included.contains { $0.kind == .stack } ? " O Docker pode segurar a parte das stacks até ser reiniciado." : "")
    }

    private var status: (text: String, color: Color) {
        switch batch.phase {
        case .ready: (batch.note, Theme.mudo)
        case .confirming: batch.hasRisk ? ("Confira os avisos. Fechar mesmo assim?", Theme.ambar) : (chosen, Theme.mudo)
        case .running: ("Em andamento…", Theme.mudo)
        case .done(let text): (text, Theme.menta)
        case .failed(let text): (text, Theme.coral)
        }
    }

    private var left: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Ficam como estão").font(.system(size: 11, weight: .semibold))
            ForEach(Array(batch.left.prefix(4).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 6) {
                    Text(item.title).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(item.reason).layoutPriority(1)
                }
                .font(.system(size: 11.5)).lineLimit(1)
            }
            if batch.left.count > 4 { Text("e mais \(batch.left.count - 4)").font(.system(size: 11.5)) }
        }
        .foregroundStyle(Theme.mudo)
        .padding(.top, 2)
        .hint(batch.left.map { "\($0.title): \($0.reason)" }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}

private struct BatchStepRow: View {
    let step: Batch.Step
    /// Presente só na conferência, quando o item pode ficar de fora.
    var toggle: (() -> Void)?

    var body: some View {
        if let toggle {
            Button(action: toggle) { content.contentShape(.rect) }
                .buttonStyle(.plain)
                .opacity(step.isIncluded ? 1 : 0.5)
                .accessibilityAddTraits(step.isIncluded ? .isSelected : [])
                .accessibilityHint(step.isIncluded ? "Clique para deixar de fora" : "Clique para incluir")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: toggle == nil ? 10 : 13, weight: .semibold)).foregroundStyle(toggle != nil && step.isIncluded ? Theme.menta : color).frame(width: 14)
                Text(step.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(color).lineLimit(1).layoutPriority(1)
            }
            if case .failed(let text) = step.state { note(text.prefix(1).uppercased() + text.dropFirst(), Theme.coral) }
            else if step.state == .waiting, let risk = step.risk { note(risk, Theme.ambar) }
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(color).lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
    }

    private var icon: String {
        if toggle != nil { return step.isIncluded ? "checkmark.circle.fill" : "circle" }
        return switch step.state {
        case .waiting, .notRun: step.kind.icon
        case .running: "ellipsis"
        case .done: "checkmark"
        case .failed: "xmark"
        }
    }

    private var detail: String {
        switch step.state {
        case .waiting: [step.verb, step.bytes.map(Format.size)].compactMap(\.self).joined(separator: " · ")
        case .running(let text): text + "…"
        case .done: "feito"
        case .failed: "falhou"
        case .notRun: "não feito"
        }
    }

    private var color: Color {
        switch step.state {
        case .waiting, .running, .notRun: Theme.mudo
        case .done: Theme.menta
        case .failed: Theme.coral
        }
    }
}
