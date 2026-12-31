import RondaEngine
import SwiftUI

struct ConversationHeader: View {
    let conversation: Conversation
    let back: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            // Esc primeiro para a pergunta em curso, e só depois sai da conversa.
            CircleButton(symbol: "chevron.left", label: "Voltar", hint: conversation.isThinking ? "Voltar (a pergunta continua)" : "Voltar (Esc)", action: back)
            Text("Pergunte à Ronda").font(Theme.rounded(15)).accessibilityAddTraits(.isHeader)
            Spacer()
            if !conversation.turns.isEmpty {
                Button("Nova conversa") { conversation.reset() }
                    .buttonStyle(ActionButtonStyle(kind: .plain))
                    .keyboardShortcut("n")
                    .hint("Apaga esta conversa e começa outra (⌘N)")
            }
        }
        .padding(EdgeInsets(top: 11, leading: 10, bottom: 6, trailing: 10))
        .background {
            Button("") { if conversation.isThinking { conversation.stop() } else { back() } }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }
}

struct ConversationView: View {
    let monitor: RondaMonitor
    let conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if conversation.turns.isEmpty { welcome }
            ForEach(conversation.turns) { TurnView(monitor: monitor, conversation: conversation, turn: $0, isLast: $0.id == conversation.turns.last?.id) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 16, trailing: 16))
        .onAppear { conversation.isShown = true }
        .onDisappear { conversation.isShown = false }
    }

    private static let starters = ["O que está pesando agora?", "O que posso encerrar sem perder nada?", "Por que a memória está assim?"]

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Tire uma dúvida ou peça uma limpeza").font(Theme.rounded(16))
                Text("A resposta usa o estado de agora. Quando houver algo a encerrar, o botão vem junto, e nada roda sem o seu clique.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.starters, id: \.self) { StarterButton(title: $0, ask: conversation.ask) }
            }
            Label {
                Text("Vão para o Claude, na sua conta padrão, os nomes de projetos, sessões, branches, stacks, apps e processos, com peso e estado. Se ele não responder, vão para o Codex. Código, arquivos e o que foi dito nas sessões ficam no Mac.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "lock") }
                .font(.system(size: 11)).foregroundStyle(Theme.mudo)
        }
        .padding(.top, 6)
    }
}

private struct StarterButton: View {
    let title: String
    let ask: (String) -> Void
    @State private var hovering = false

    var body: some View {
        Button { ask(title) } label: {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.texto)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(hovering ? Theme.menta : Theme.mudo)
            }
            .padding(.horizontal, 14).frame(height: 36)
            .background(hovering ? Theme.elevado : Theme.cartao, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct TurnView: View {
    let monitor: RondaMonitor
    let conversation: Conversation
    let turn: Conversation.Turn
    let isLast: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: turn.question)
                .font(.system(size: 13)).textSelection(.enabled)
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(Theme.elevado, in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 5, topTrailingRadius: 16, style: .continuous))
                .frame(maxWidth: 330, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("Você: \(turn.question)")
            switch turn.state {
            case .thinking(let provider): thinking(provider)
            case .answered(let text, let suggestions, let provider):
                // Redesenha com o passar do tempo, para o motivo vencer com a conversa aberta.
                TimelineView(.periodic(from: .now, by: 30)) { clock in
                    VStack(alignment: .leading, spacing: 10) { answer(text, suggestions, provider, isOld: turn.answeredAt.map { clock.date.timeIntervalSince($0) > 600 } ?? false) }
                }
            case .failed(let message): retry(message, Theme.coral)
            case .stopped: retry("Você parou esta pergunta.", Theme.mudo)
            }
        }
        .onChange(of: turn.state) {
            switch turn.state {
            case .answered(let text, _, _), .failed(let text): AccessibilityNotification.Announcement(text).post()
            case .thinking, .stopped: break
            }
        }
    }

    private func thinking(_ provider: Provider) -> some View {
        HStack(spacing: 9) {
            SpinningRadar(size: 18)
            Text(provider == .codex ? "O Claude não respondeu. Perguntando ao Codex…" : "Dando uma volta pela máquina…")
                .font(.system(size: 12.5)).foregroundStyle(Theme.mudo)
        }
        .frame(height: 24)
    }

    /// `isOld`: depois de dez minutos a máquina já é outra, e o motivo da IA pode não valer mais.
    @ViewBuilder private func answer(_ text: String, _ suggestions: [Conversation.Suggestion], _ provider: Provider, isOld: Bool) -> some View {
        // Texto puro: nada do que a IA escreve vira link.
        Text(verbatim: text).font(.system(size: 13)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if let rule = turn.rule {
            if isLast { RuleCard(monitor: monitor, change: rule) } else { Text(verbatim: "Propôs: " + rule.title).font(.system(size: 11.5)).foregroundStyle(Theme.mudo) }
        }
        if !suggestions.isEmpty {
            // Só a última resposta age. O motivo das outras pode ter envelhecido.
            if isLast {
                VStack(spacing: 6) { ForEach(suggestions) { SuggestionCard(monitor: monitor, suggestion: $0, isFresh: !isOld) } }
            } else {
                Text(verbatim: "Sugeriu: " + suggestions.map(\.title).joined(separator: ", ")).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).lineLimit(2)
            }
        }
        if isLast, isOld, let date = turn.answeredAt {
            HStack(spacing: 8) {
                Text("Respondido há " + Format.elapsed(from: date, to: Date())).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                Button("Atualizar") { conversation.refresh() }.buttonStyle(ActionButtonStyle(kind: .plain)).hint("Faz a mesma pergunta com o estado de agora")
            }
        }
        if provider == .codex { Text("Respondido pelo Codex").font(.system(size: 11)).foregroundStyle(Theme.mudo) }
    }

    private func retry(_ message: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Text(message).font(.system(size: 12.5)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if isLast { Button("Tentar de novo") { conversation.retry() }.buttonStyle(ActionButtonStyle(kind: .outline)) }
        }
    }
}

/// Item apontado pela IA. O estado, o risco e o botão são os da lista, lidos agora. Da IA vem só o motivo.
private struct SuggestionCard: View {
    let monitor: RondaMonitor
    let suggestion: Conversation.Suggestion
    let isFresh: Bool

    var body: some View {
        if let batch = monitor.batch(suggestion.id) {
            if batch.kind == .sweep, !batch.isActive { SweepCard(monitor: monitor, sweep: batch) } else { BatchCard(monitor: monitor, batch: batch) }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let row = monitor.row(suggestion.id) {
                    ActionRow(monitor: monitor, row: row, value: row.value(row.isDisk ? .disk : .memory), share: nil)
                    if row.opens, monitor.isOpen(row) { RowParts(monitor: monitor, board: nil, row: row) }
                    if monitor.activities[row.id] == nil, isFresh, !suggestion.reason.isEmpty, row.action?.title.lowercased() == suggestion.action { reason }
                } else if let activity = monitor.activities[suggestion.id], !activity.isQuestion {
                    ActivityRow(
                        activity: activity, icon: "checkmark", title: suggestion.title, confirmTitle: "", confirm: {}, dismiss: { monitor.dismiss(suggestion.id) },
                        undo: { monitor.undo($0, on: suggestion.id) }
                    )
                } else {
                    gone
                }
            }
            .padding(4)
            .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var reason: some View {
        // A faísca separa o que a IA disse do que o app mediu.
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.menta).accessibilityLabel("Motivo da IA")
            Text(verbatim: suggestion.reason).font(.system(size: 12)).foregroundStyle(Theme.texto.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
        }
            .padding(EdgeInsets(top: 0, leading: 48, bottom: 8, trailing: 10))
    }

    /// Já saiu da máquina. Se foi pela Ronda, continua dizendo o que houve e como desfazer.
    private var gone: some View {
        let entry = monitor.outcome(of: suggestion.id)
        let (symbol, color, text): (String, Color, String) = switch monitor.ending(of: suggestion.id) {
        case .done(let text): ("checkmark", Theme.menta, text)
        case .failed(let text): ("exclamationmark", Theme.coral, text)
        default: entry.map { ("checkmark", Theme.menta, $0.detail) } ?? ("minus", Theme.mudo, "Não está mais disponível")
        }
        return HStack(spacing: 10) {
            RowIcon(name: symbol, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: suggestion.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).lineLimit(2)
            }
            Spacer(minLength: 4)
            if let entry, entry.canUndo, let label = entry.undo.label {
                Button(label) { monitor.undo(entry, on: suggestion.id) }.buttonStyle(ActionButtonStyle(kind: .outline)).accessibilityLabel("\(label) \(suggestion.title)")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 44)
    }
}

/// Na lista, parece o campo e leva para a conversa, onde o texto é escrito.
struct AskBar: View {
    let conversation: Conversation
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 9) {
                Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.menta)
                Text(title).font(.system(size: 13)).foregroundStyle(hovering || conversation.hasNews ? Theme.texto : Theme.mudo).lineLimit(1)
                Spacer(minLength: 8)
                Text("⌘K").font(Theme.rounded(11)).foregroundStyle(Theme.mudo).padding(.horizontal, 7).frame(height: 20).background(Theme.elevado, in: Capsule(style: .circular))
            }
            .askField(isFocused: hovering)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut("k")
        .hint("Tirar dúvida ou pedir uma limpeza (⌘K)")
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12))
    }

    private var title: String {
        if conversation.isThinking { return "Respondendo…" }
        if conversation.hasNews { return "A resposta chegou" }
        return conversation.turns.isEmpty ? "Pergunte ou peça algo à Ronda" : "Continuar a conversa"
    }
}

struct AskField: View {
    @Bindable var conversation: Conversation
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.menta)
            TextField("Pergunta", text: $conversation.draft, prompt: Text(""))
                .textFieldStyle(.plain).font(.system(size: 13)).focused($isFocused).onSubmit(send)
                // O texto de exemplo do sistema sai apagado demais neste fundo.
                .overlay(alignment: .leading) {
                    if conversation.draft.isEmpty {
                        Text(conversation.turns.isEmpty ? "Pergunte ou peça algo" : "Pergunte mais").font(.system(size: 13)).foregroundStyle(Theme.mudo).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            if conversation.isThinking {
                round("stop.fill", "Parar", "Parar a pergunta (Esc)", Theme.elevado, Theme.texto) { conversation.stop() }
            } else {
                round("arrow.up", "Enviar", "Enviar (Return)", canSend ? Theme.menta : Theme.elevado, canSend ? Theme.fundo : Theme.mudo, action: send).disabled(!canSend)
            }
        }
        .askField(isFocused: isFocused)
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12))
        .onAppear { isFocused = true }
    }

    private var canSend: Bool { !conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Com uma pergunta em curso o texto fica no campo, para não se perder.
    private func send() {
        guard canSend, !conversation.isThinking else { return isFocused = true }
        conversation.ask(conversation.draft)
        conversation.draft = ""
        isFocused = true
    }

    private func round(_ symbol: String, _ label: String, _ hint: String, _ fill: Color, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(color).frame(width: 26, height: 26).background(fill, in: Circle()).contentShape(.circle)
        }
        .buttonStyle(.plain).hint(hint).accessibilityLabel(label)
        .padding(.trailing, -7)
    }
}

private extension View {
    func askField(isFocused: Bool) -> some View {
        padding(.horizontal, 14).frame(height: 40)
            .background(Theme.cartao, in: Capsule(style: .circular))
            .overlay { Capsule(style: .circular).strokeBorder(isFocused ? Theme.menta.opacity(0.55) : Theme.linha) }
    }
}
