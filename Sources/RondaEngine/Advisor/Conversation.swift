import Foundation
import Observation

/// Conversa com a IA sobre o que a Ronda vê. Fica na memória até "Nova conversa" ou o app sair, e nunca é guardada.
/// Ela não executa nada: cada sugestão aponta um item, e o clique passa pelo mesmo caminho do botão da lista.
@MainActor @Observable
public final class Conversation {
    public struct Suggestion: Sendable, Equatable, Identifiable {
        /// Linha do quadro ou lote.
        public var id: String
        /// Título e ação de quando foi sugerida, para as respostas antigas.
        public var title: String
        public var action: String
        /// Escrito pela IA. O estado e o risco vêm sempre do app.
        public var reason: String
    }

    public struct Turn: Sendable, Equatable, Identifiable {
        public enum State: Sendable, Equatable {
            case thinking(Provider)
            case answered(String, [Suggestion], by: Provider)
            case failed(String)
            case stopped
        }

        public var id: Int
        public var question: String
        public var state: State
        /// Quando a resposta chegou. O motivo de cada sugestão envelhece com ela.
        public var answeredAt: Date?
        /// Regra proposta. Só vale depois do clique.
        public var rule: RuleChange?
    }

    typealias Answer = @Sendable (Inquiry, @escaping Advisor.Progress) async throws -> (reply: RawReply, by: Provider)

    public private(set) var turns: [Turn] = []
    /// O que está sendo escrito. Sobrevive ao fechar do popover.
    public var draft = ""

    /// Na tela. Fora dela, a lista avisa que a resposta chegou.
    public var isShown = false { didSet { if isShown { hasNews = false } } }
    public private(set) var hasNews = false

    public var isThinking: Bool { if case .thinking? = turns.last?.state { true } else { false } }

    @ObservationIgnored private let answer: Answer
    @ObservationIgnored private let read: @MainActor () async -> Snapshot?
    @ObservationIgnored private var names = OpaqueNames()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var count = 0

    private static let maxSuggestions = 5, remembered = 3

    public convenience init(monitor: RondaMonitor) {
        let advisor = Advisor()
        self.init(read: { await monitor.latest() }, answer: { try await advisor.reply(to: $0, progress: $1) })
    }

    init(read: @escaping @MainActor () async -> Snapshot?, answer: @escaping Answer) {
        self.read = read
        self.answer = answer
    }

    /// Uma pergunta por vez.
    public func ask(_ text: String) {
        let question = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        guard !question.isEmpty, !isThinking else { return }
        let past = turns.compactMap { turn -> Inquiry.Exchange? in
            guard case .answered(let text, let suggestions, _) = turn.state else { return nil }
            return .init(question: turn.question, answer: text, pointed: suggestions.map { names.name(for: $0.id) })
        }.suffix(Self.remembered)
        count += 1
        let id = count
        turns.append(Turn(id: id, question: question, state: .thinking(.claude)))
        work = Task {
            guard let snapshot = await read() else { return settle(id, .failed("A primeira leitura ainda não terminou. Tente de novo em instantes")) }
            // Parada durante a leitura: a IA nem chega a ser chamada.
            guard !Task.isCancelled else { return }
            // O estado vai novo a cada pergunta, para a resposta não falar de algo que já mudou.
            let inquiry = Inquiry(question: question, brief: Brief(snapshot, names: &names), past: Array(past))
            do {
                let (reply, provider) = try await answer(inquiry) { provider in await self.settle(id, .thinking(provider)) }
                let text = PlainText.paragraphs(reply.text, limit: 1500)
                guard !text.isEmpty else { return settle(id, .failed("A resposta veio vazia")) }
                settle(id, .answered(text, suggestions(reply, inquiry.brief), by: provider), rule: rule(reply, snapshot))
            } catch {
                settle(id, .failed((error as? AdvisorError)?.message ?? "Não deu certo"))
            }
        }
    }

    public func stop() {
        guard isThinking, let id = turns.last?.id else { return }
        settle(id, .stopped)
        work?.cancel()
    }

    /// Refaz a última pergunta, se ela falhou ou foi interrompida.
    public func retry() {
        guard let last = turns.last else { return }
        switch last.state {
        case .failed, .stopped:
            turns.removeLast()
            ask(last.question)
        case .thinking, .answered: return
        }
    }

    /// Refaz a última pergunta com o estado de agora.
    public func refresh() { if let last = turns.last { ask(last.question) } }

    public func reset() {
        stop()
        turns = []
        names = OpaqueNames()
    }

    /// Resposta que chega depois de "Parar" ou de "Nova conversa" não tem mais onde entrar.
    private func settle(_ id: Int, _ state: Turn.State, rule: RuleChange? = nil) {
        guard let index = turns.firstIndex(where: { $0.id == id }), case .thinking = turns[index].state else { return }
        (turns[index].state, turns[index].rule) = (state, rule)
        if case .answered = state { turns[index].answeredAt = Date() }
        if !isThinking { hasNews = !isShown }
    }

    /// Só passa prazo que a tela também oferece, projeto do retrato enviado e regra que muda alguma coisa.
    private func rule(_ reply: RawReply, _ snapshot: Snapshot) -> RuleChange? {
        guard let raw = reply.rule else { return nil }
        let change: RuleChange
        switch raw.target {
        case "sessions" where CleaningRules.choices.contains(raw.hours): change = .sessions(hours: raw.hours)
        case "stacks" where CleaningRules.choices.contains(raw.hours): change = .stacks(hours: raw.hours)
        case "project":
            guard let id = names.id(of: raw.project), let project = snapshot.projects.first(where: { Brief.projectPrefix + $0.id == id }) else { return nil }
            change = .project(id: project.id, name: project.name, isSpared: !raw.suggest)
        default: return nil
        }
        return change.applied(to: snapshot.rules) == snapshot.rules ? nil : change
    }

    /// Só passa o que estava no retrato enviado e tem botão no app.
    private func suggestions(_ reply: RawReply, _ brief: Brief) -> [Suggestion] {
        var seen = Set<String>(), found: [Suggestion] = []
        for action in reply.actions {
            guard found.count < Self.maxSuggestions, let item = brief.items.first(where: { $0.id == action.item }), let verb = item.action, let id = names.id(of: item.id), seen.insert(id).inserted else { continue }
            found.append(Suggestion(id: id, title: item.name, action: verb, reason: PlainText.line(action.reason, limit: 140)))
        }
        return found
    }
}
