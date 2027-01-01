import Foundation

/// Textos e escolhas que o popover e o iPhone mostram iguais.
extension Batch {
    /// Apagar worktree só manda para a Lixeira, então disco não entra em "liberar".
    public var offer: String {
        let freed = freed
        if freed.memory > 0 { return "Dá para liberar até " + Format.size(freed.memory) }
        return freed.disk > 0 ? Format.size(freed.disk) + " podem ir para a Lixeira" : "Há itens parados para encerrar"
    }

    public var offerNote: String { note + " sem uso" + (freed.memory > 0 && freed.disk > 0 ? " · \(Format.size(freed.disk)) vão para a Lixeira" : "") }

    public var confirmTitle: String { switch kind { case .task: "Fechar"; case .project: "Encerrar"; case .sweep: "Liberar" } }

    public var status: String {
        switch phase {
        case .ready: note
        case .confirming: hasRisk ? "Confira os avisos. Fechar mesmo assim?" : chosen
        case .running: "Em andamento…"
        case .done(let text), .failed(let text): text
        }
    }

    /// Na conferência, o total acompanha o que está marcado.
    private var chosen: String {
        let freed = freed
        let parts = [freed.memory > 0 ? Format.size(freed.memory) + " de memória" : nil, freed.disk > 0 ? Format.size(freed.disk) + " para a Lixeira" : nil].compactMap(\.self)
        return included.isEmpty ? "Nada marcado." : (parts.isEmpty ? "" : parts.joined(separator: " e ") + ". ") + "Dá para desfazer pelo Histórico."
            + (included.contains { $0.kind == .stack } ? " O Docker pode segurar a parte das stacks até ser reiniciado." : "")
    }
}

extension Batch.Step {
    public var status: String {
        switch state {
        case .waiting: [verb, bytes.map(Format.size)].compactMap(\.self).joined(separator: " · ")
        case .running(let text): text + "…"
        case .done: "feito"
        case .failed: "falhou"
        case .notRun: "não feito"
        }
    }
}

extension Board {
    public static let forgottenNote = "Fora da main e sem ninguém mexer há mais de 3 dias, começando pelo mais antigo. Revise para levar para a main, ou apague a pasta."
    public static let portsNote = "Encerrar quem está na porta a libera. As de programas do sistema que a Ronda não pode ler ficam de fora."
}

extension DiskInventory {
    public static let note = "Um item por vez e sempre com pergunta: o que sai por aqui não tem volta."

    public static func title(_ source: Source) -> String {
        switch source { case .simulators: "Simuladores"; case .images: "Imagens do Docker"; case .runtimes: "Versões do iOS"; case .npm: "Cache do npm"; case .trash: "Lixeira" }
    }

    /// O que dizer da lista, pronta ou não. `isEmpty`: nada a mostrar, já sem o que acabou de ser apagado.
    public func note(_ source: Source, isEmpty: Bool = false) -> String {
        if failed.contains(source) {
            return switch source {
            case .images: "O Docker está fechado ou não respondeu. Abra-o para ver as imagens."
            case .npm: "Não deu para medir o cache do npm."
            default: "Não foi possível ler."
            }
        }
        guard items[source] != nil else { return "Medindo…" }
        if isEmpty { return "Nada para apagar aqui." }
        return switch source {
        case .simulators: "Do que está parado há mais tempo ao mais recente. Vão junto os apps e os dados do aparelho."
        case .images: "Nenhum container usa, nem parado, e não achei projeto que peça a versão nas pastas de projetos. O Docker não guarda o último uso, então vale há quanto tempo ela está no Mac. A mais nova de cada nome fica de fora."
        case .runtimes: "São usadas pelos simuladores. Apagar é pelo Xcode, em Ajustes, Componentes."
        case .npm, .trash: ""
        }
    }

    /// Fica atrás de um botão, por quase não pesar ou por ainda ser pedido por um projeto.
    public static func isAside(_ row: Board.Row, _ source: Source) -> Bool {
        source == .simulators ? row.since == nil && row.presence == nil : source == .images && row.tone == .attention
    }

    public static func aside(_ count: Int, _ source: Source) -> String {
        source == .simulators ? Format.count(count, "nunca foi usado", "nunca foram usados") : Format.count(count, "pedida por projeto", "pedidas por projetos")
    }
}

extension HistoryEntry {
    public func line(at now: Date) -> String {
        let when = ["há " + Format.elapsed(from: date, to: now), project, isRemote == true ? "pelo iPhone" : nil].compactMap(\.self).joined(separator: " · ")
        return switch state {
        case .undone: "\(when) · desfeita"
        case .failed: "\(when) · falhou: \(detail)"
        case .running: "\(when) · em andamento"
        case .done: "\(when) · \(detail)"
        }
    }
}

extension Baseline.Summary {
    public var note: String { "Meta de até \(Baseline.goal), cumprida em \(withinGoal) de " + Format.count(records.count, "dia", "dias") }
}

extension BaselineRecord {
    public var date: String { day.split(separator: "-").dropFirst().reversed().joined(separator: "/") }

    public var parts: [String] {
        let parts = [
            sessions > 0 ? Format.count(sessions, "sessão parada", "sessões paradas") : nil,
            stacks > 0 ? Format.count(stacks, "stack parada", "stacks paradas") : nil,
            worktrees > 0 ? Format.count(worktrees, "worktree para apagar", "worktrees para apagar") : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? ["Nada sobrando"] : parts
    }
}

extension ProjectFolder.State {
    public var text: String {
        switch self {
        case .searching: "Procurando…"
        case .found(0): "Nenhum repositório até 3 pastas abaixo"
        case .found(let count): Format.count(count, "repositório", "repositórios")
        case .missing: "Não está neste Mac agora"
        case .locked: "Sem permissão para ler"
        case .removed: "Fora da Ronda"
        }
    }
}

extension CleaningRules {
    public static let note = "Dizem quando algo entra em “Dá para liberar”. Nada sai sozinho."
    public static let projectsNote = "Desligado, ele nunca é sugerido. Os botões de cada linha continuam."
    public static let sessionNote = "Contando da última atividade."
    public var stackNote: String {
        stackHours < Self.usual ? "Só entra se a rede dela ficou parada o prazo inteiro com a Ronda olhando. Sem isso, vale 1 dia." : "Contando do tempo no ar, sem sessão ativa no projeto."
    }
}

extension RuleChange {
    public func isApplied(in rules: CleaningRules) -> Bool { applied(to: rules) == rules }
    public func status(in rules: CleaningRules) -> String { isApplied(in: rules) ? "Em vigor" : current(in: rules) }

    /// A mudança que devolve só isto ao que vale agora, sem levar junto outra feita no meio tempo.
    public func inverse(in rules: CleaningRules) -> RuleChange {
        switch self {
        case .sessions: .sessions(hours: rules.sessionHours)
        case .stacks: .stacks(hours: rules.stackHours)
        case .project(let id, let name, _): .project(id: id, name: name, isSpared: rules.spared[id] != nil)
        }
    }
}

extension LooseWork {
    /// Quanto do trabalho já está salvo em outro lugar e quanto só existe aqui.
    public struct Place: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case here, twin, main, deleted }
        public var kind: Kind
        public var count: Int
        public var text: String
        public var note: String?
        public var id: Kind { kind }
    }

    public var places: [Place] {
        var places: [Place] = []
        if onlyHere > 0 { places.append(Place(kind: .here, count: onlyHere, text: "só \(onlyHere == 1 ? "existe" : "existem") aqui")) }
        if let twin {
            let loose = twin.count - twin.committed
            places.append(Place(kind: .twin, count: twin.count, text: twin.name.map { "também em " + $0 } ?? "também na pasta principal", note: loose == 0 ? "Lá em commit." : (twin.committed == 0 ? "Lá também" : "\(loose) lá também") + " sem commit. Se aquela pasta for limpa, só \(loose == 1 ? "resta" : "restam") aqui."))
        }
        if inMain > 0 { places.append(Place(kind: .main, count: inMain, text: "já \(inMain == 1 ? "igual" : "iguais") na main")) }
        let deleted = files.count - places.reduce(0) { $0 + $1.count }
        if deleted > 0 { places.append(Place(kind: .deleted, count: deleted, text: deleted == 1 ? "apagado aqui" : "apagados aqui")) }
        return places
    }
}

extension LooseFile {
    public var numbers: String? {
        let parts = [added.flatMap { $0 > 0 ? "+\($0)" : nil }, removed.flatMap { $0 > 0 ? "−\($0)" : nil }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

extension Review {
    /// A ação principal da folha.
    public enum Main: Sendable { case delete, trash, take }

    public var hasWork: Bool { work.map { !$0.files.isEmpty || !$0.commits.isEmpty || $0.base == nil } ?? false }

    /// `canDelete`: sem nada pendente, a lista já oferece apagar.
    public func main(canDelete: Bool) -> Main { canDelete ? .delete : canTrashFolder && work?.base == nil ? .trash : .take }

    /// Nenhum commit depende da pasta: dá para apagar só ela.
    public var canTrashFolder: Bool { worktree.folderRefusal == nil && work?.files.isEmpty == true }
    public var folderTitle: String { worktree.branch == nil ? "Apagar a pasta" : "Apagar a pasta e manter a branch" }

    /// O que dizer no lugar da lista de arquivos. `wasTrashedHere`: pela própria folha, e não por fora.
    public func notice(wasTrashedHere: Bool) -> (title: String, text: String)? {
        if isGone {
            return ("A pasta não está mais aqui", worktree.branch.flatMap { !wasTrashedHere || worktree.state.isDisposable ? nil : "Os commits continuam na branch \($0). Não a apague antes de levá-los para a main." } ?? "Ela foi movida ou apagada.")
        }
        switch reading {
        case .loading: return ("Lendo os arquivos", "Comparando com a main e com as outras worktrees do projeto.")
        case .failed: return ("Não deu para ler tudo", "Pode haver um conflito por resolver ou outro repositório dentro dela. Abra a pasta para ver de perto.")
        case .ready(let work):
            guard work.files.isEmpty, work.commits.isEmpty else { return nil }
            guard work.base == nil else { return ("Nada pendente aqui", "Nenhum arquivo solto e nenhum commit fora da main.") }
            // A pasta também pode ter saído por fora, e aí nada garante que a branch continue.
            return ("Nenhum arquivo solto", "Sem uma main remota conhecida, não há como saber se falta levar algum commit." + (worktree.folderRefusal == nil && worktree.branch != nil ? " Tudo está na branch, que continua mesmo sem a pasta." : ""))
        }
    }
}

extension RondaMonitor {
    /// Só aparece quando há algo a dizer: no dia a dia a leitura é sempre de agora.
    public var freshness: String? {
        if isScanning { return "varrendo worktrees…" }
        return switch board?.remote {
        case .unconfirmed: "main remota sem leitura"
        case .read(let date) where Date().timeIntervalSince(date) > 600: "main lida há \(Format.elapsed(from: date, to: Date()))"
        case .some(.none), .read, nil: nil
        }
    }

    public func reviewDetail(_ review: Review) -> String {
        [review.project, row(review.row)?.detail.components(separatedBy: " · ").first, review.worktree.diskBytes.map { Format.size($0) + " em disco" }].compactMap(\.self).joined(separator: " · ")
    }

    /// Sem nada pendente na folha, e com a lista já oferecendo apagar.
    public func canDelete(_ review: Review) -> Bool { review.work?.files.isEmpty == true && row(review.row)?.action?.effect == .end }
}

extension SessionStory {
    public struct Line: Sendable, Identifiable {
        public var title: String
        public var text: String
        public var id: String { title }
    }
    public var lines: [Line] { [("Assunto", subject), ("Seu último pedido", request), ("Onde parou", reply)].compactMap { title, text in text.map { Line(title: title, text: $0) } } }
}

extension RondaMonitor.Story {
    /// No lugar da conversa, enquanto ela não chega ou quando não há.
    public var note: String? { story != nil ? nil : isReading ? "Lendo a conversa…" : "Não há conversa gravada que a Ronda saiba ler." }
}

extension Conversation {
    public static let starters = ["O que está pesando agora?", "O que posso encerrar sem perder nada?", "Por que a memória está assim?"]
    public static let privacy = "Vão para o Claude, na sua conta padrão, os nomes de projetos, sessões, branches, stacks, apps e processos, com peso e estado. Se ele não responder, vão para o Codex. Código, arquivos e o que foi dito nas sessões ficam no Mac."

    public static let stopped = "Você parou esta pergunta."
    public static let gone = "Não está mais disponível"
    public static let fromCodex = "Respondido pelo Codex"

    public static func thinking(_ provider: Provider) -> String { provider == .codex ? "O Claude não respondeu. Perguntando ao Codex…" : "Dando uma volta pela máquina…" }
}

extension Conversation.Turn {
    /// Depois de dez minutos a máquina já é outra, e o motivo da IA pode não valer mais.
    public func isOld(at now: Date) -> Bool { answeredAt.map { now.timeIntervalSince($0) > 600 } ?? false }
}
