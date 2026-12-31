import Foundation

/// O retrato que sai da máquina para a IA. Tem campos próprios, em vez dos textos prontos das linhas, para nada entrar por
/// engano: ficam de fora caminhos, linhas de comando, variáveis de ambiente, contas, pids e nomes de arquivos.
struct Brief: Encodable, Sendable, Equatable {
    struct Item: Encodable, Sendable, Equatable {
        /// Só vale nesta conversa. O id real leva pid ou caminho.
        var id: String
        var type: String
        var name: String
        var project: String?
        var memory: String?
        var disk: String?
        var cpu: String?
        var state: String
        /// Alguém está usando agora. Na stack, é uma sessão ativa no projeto, CPU alta ou falta de prova de que parou.
        var inUse = false
        /// Sai sem perda, pela regra do app.
        var canGoSafely: Bool
        /// O que o botão do app faz. Sem ação, o item é só informação.
        var action: String?
        var warning: String?
    }

    struct Project: Encodable, Sendable, Equatable { var id: String; var name: String; var neverSuggested: Bool }

    var usage: [String: String]
    /// Prazos de limpeza, em horas.
    var rules: [String: Int]
    var projects: [Project]
    var items: [Item]
    /// Sem ação no app.
    var repeatedServers: [String]
    var orphans: [String]
    var ports: [String]

    static let projectPrefix = "regra|"

    /// Os maiores apps bastam para explicar o peso da máquina.
    private static let apps = 8

    init(_ snapshot: Snapshot, names: inout OpaqueNames) {
        usage = Dictionary(uniqueKeysWithValues: snapshot.gauges.compactMap { gauge in gauge.percent.map { (gauge.kind.rawValue, Format.percent($0)) } })
        usage["memoryPressure"] = snapshot.memory.pressure.rawValue
        rules = ["sessions": snapshot.rules.sessionHours, "stacks": snapshot.rules.stackHours]
        projects = snapshot.projects.map { Project(id: names.name(for: Self.projectPrefix + $0.id), name: Self.clean($0.name), neverSuggested: $0.isSpared) }
        let batches = [snapshot.sweep].compactMap(\.self) + snapshot.projects.flatMap { project in project.worktrees.compactMap { project.task($0, now: snapshot.generatedAt) } }
        items = batches.map { batch in
            let freed = batch.freed
            return Item(
                id: names.name(for: batch.id), type: batch.kind == .sweep ? "lote com tudo o que está parado" : "tarefa concluída", name: Self.clean(batch.title), project: nil,
                memory: freed.memory > 0 ? Format.size(freed.memory) : nil, disk: freed.disk > 0 ? Format.size(freed.disk) : nil, cpu: nil,
                state: Self.clean(batch.note), canGoSafely: !batch.hasRisk, action: batch.kind == .sweep ? "rever a lista e liberar" : "fechar tarefa", warning: nil
            )
        }
        let worktrees = Dictionary(snapshot.projects.flatMap(\.worktrees).map { (Board.rowId($0), $0) }, uniquingKeysWith: { a, _ in a })
        let catalog = Board.catalog(snapshot), big = catalog.filter { $0.row.kind == .app }.sorted { ($0.row.bytes ?? 0) > ($1.row.bytes ?? 0) }.prefix(Self.apps).map(\.row.id)
        items += catalog.filter { $0.row.kind != .app || big.contains($0.row.id) }.map { project, row in
            let worktree = worktrees[row.id], weight = row.bytes.map(Format.size)
            return Item(
                id: names.name(for: row.id), type: Self.type(row), name: Self.clean(row.title), project: project.map(Self.clean),
                memory: row.isDisk ? nil : weight, disk: row.isDisk ? weight : nil, cpu: row.cpu.map(Format.percent),
                // O motivo de uma worktree sem veredito pode citar caminhos, e o aviso dela cita arquivos.
                state: worktree?.state == .unknown ? "sem veredito" : row.detail, inUse: row.tone == .live,
                canGoSafely: row.action?.isRecommended == true, action: row.action.flatMap { $0.effect == .end ? $0.title.lowercased() : nil },
                warning: worktree.map { $0.ignoredFiles.isEmpty ? nil : "vão junto " + Format.count($0.ignoredFiles.count, "arquivo fora do git", "arquivos fora do git") } ?? row.action.flatMap { $0.effect == .end ? $0.confirmation : nil }
            )
        }
        ports = snapshot.ports.map { "\($0.port): \(Self.program($0.name))" }
        repeatedServers = snapshot.repeatedCommands.map { "\(Self.program($0.name)): \($0.copies) cópias, \(Format.size($0.memoryBytes)) já somados nas sessões" }
        orphans = snapshot.orphans.map { "\(Self.program($0.name)): \(Format.size($0.memoryBytes)), no ar há \(Format.elapsed(from: $0.startedAt, to: snapshot.generatedAt))" }
    }

    private static func type(_ row: Board.Row) -> String {
        switch row.kind {
        case .session: "sessão " + row.provider.title
        case .stack: "stack Docker"
        case .worktree: "worktree git"
        case .app: "app do Mac"
        case .program: "programa em segundo plano"
        case .simulator: "simulador ligado"
        case .background, .orphan, .repeated, .process, .container, .port, .image, .cache, .runtime, .trash: "sistema"
        }
    }

    /// Um processo pode escrever os próprios argumentos no nome. Palavra com `=` pode ser senha.
    private static func program(_ name: String) -> String { clean(name.split(separator: " ").filter { !$0.contains("=") }.joined(separator: " ")) }

    private static func clean(_ text: String) -> String { PlainText.line(text, limit: 90) }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// Apelidos dos itens. O mesmo item mantém o seu durante a conversa, para uma resposta anterior continuar fazendo sentido.
struct OpaqueNames: Sendable, Equatable {
    private var names: [String: String] = [:]
    private var ids: [String: String] = [:]

    mutating func name(for id: String) -> String {
        if let name = names[id] { return name }
        let name = "i\(names.count + 1)"
        (names[id], ids[name]) = (name, id)
        return name
    }

    func id(of name: String) -> String? { ids[name] }
}

/// Texto de fora, pronto para a tela: sem controles, sem caracteres que invertem a leitura e com tamanho limitado.
enum PlainText {
    static func line(_ text: String, limit: Int) -> String {
        cut(clean(text).split(whereSeparator: \.isWhitespace).joined(separator: " "), limit)
    }

    /// Mantém os parágrafos e troca a marcação que o modelo às vezes manda mesmo sem pedido.
    static func paragraphs(_ text: String, limit: Int) -> String {
        let lines = clean(text).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").components(separatedBy: "\n").map { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("- ") || line.hasPrefix("* ") ? "• " + line.dropFirst(2) : line
        }
        var kept: [String] = []
        for line in lines where !(line.isEmpty && kept.last?.isEmpty != false) { kept.append(line) }
        return cut(kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), limit)
    }

    private static func clean(_ text: String) -> String {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || ![.control, .format, .privateUse, .surrogate, .unassigned].contains(scalar.properties.generalCategory)
        }))
    }

    private static func cut(_ text: String, _ limit: Int) -> String { text.count > limit ? text.prefix(limit - 1) + "…" : text }
}
