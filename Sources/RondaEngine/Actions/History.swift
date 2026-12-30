import Foundation

/// O que foi feito e o que é preciso para voltar atrás.
public struct HistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case running, done, failed, undone }

    public var id = UUID()
    public var date = Date()
    public var title: String
    public var detail: String
    public var state = State.running
    public var undo: Undo

    public init(title: String, detail: String, undo: Undo) {
        self.title = title
        self.detail = detail
        self.undo = undo
    }

    /// Projeto do item: branches de repositórios diferentes podem ter o mesmo nome. A stack já leva o nome dele.
    public var project: String? {
        switch undo {
        case .restoreWorktree(let item): (item.repository as NSString).lastPathComponent
        case .resumeSession(let ticket): (ticket.cwd as NSString).lastPathComponent
        case .startStack, .openApp, .none: nil
        }
    }

    /// Vale também para a que falhou ou foi interrompida: parte dela pode ter acontecido.
    public var canUndo: Bool { (state == .done || state == .failed) && undo != .none }
}

public enum Undo: Codable, Sendable, Equatable {
    case startStack(containers: [String])
    case resumeSession(SessionTicket)
    case restoreWorktree(TrashedWorktree)
    case openApp(path: String)
    case none

    var progress: String {
        switch self {
        case .startStack: "Subindo de novo"
        case .resumeSession: "Abrindo a conversa"
        case .restoreWorktree: "Trazendo de volta"
        case .openApp: "Abrindo"
        case .none: ""
        }
    }

    public var label: String? {
        switch self {
        case .startStack: "Subir de novo"
        case .resumeSession: "Retomar"
        case .restoreWorktree: "Restaurar"
        case .openApp: "Abrir de novo"
        case .none: nil
        }
    }
}

/// Registro local em JSON, legível só pelo usuário.
public actor History {
    public static let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ronda")
    private static let limit = 200

    /// Pasta de dados da Ronda, onde também ficam os registros das worktrees apagadas.
    public nonisolated let directory: URL
    private nonisolated var file: URL { directory.appendingPathComponent("historico.json") }
    /// Ações sendo desfeitas agora. A mesma aparece na linha do item e no histórico.
    private var undoing: Set<UUID> = []

    public init(directory: URL = History.defaultDirectory) { self.directory = directory }

    /// Da mais nova para a mais antiga. Sempre do disco: outra Ronda aberta também grava aqui.
    public func entries() throws -> [HistoryEntry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        // Arquivo ilegível é erro, e não histórico vazio: gravar por cima perderia o que permite desfazer.
        return try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
    }

    func add(_ entry: HistoryEntry) throws { try save([entry] + entries()) }

    func update(_ entry: HistoryEntry) throws { try save(entries().map { $0.id == entry.id ? entry : $0 }) }

    /// Ao abrir o app nada está em curso, então o que ficou `running` parou no meio.
    func closeInterrupted() throws {
        let all = try entries()
        guard all.contains(where: { $0.state == .running }) else { return }
        try save(all.map { entry in
            guard entry.state == .running else { return entry }
            var entry = entry
            entry.state = .failed
            entry.detail = "interrompida no meio"
            return entry
        })
    }

    /// Reserva a ação para desfazer, relida do disco. Quem chama devolve com `endUndo`.
    func beginUndo(_ id: UUID) throws -> HistoryEntry {
        guard let entry = try entries().first(where: { $0.id == id }) else { throw ActionError("a ação não está mais no histórico") }
        guard entry.state != .undone else { throw ActionError("isto já foi desfeito") }
        guard entry.canUndo, undoing.insert(id).inserted else { throw ActionError("a ação ainda está em curso") }
        return entry
    }

    func endUndo(_ id: UUID) { undoing.remove(id) }

    func remove(_ id: UUID) throws { try save(entries().filter { $0.id != id }) }

    private func save(_ entries: [HistoryEntry]) throws {
        let kept = Array(entries.prefix(Self.limit)), manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(kept).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        for case .restoreWorktree(let old) in entries.dropFirst(Self.limit).map(\.undo) { try? manager.removeItem(atPath: old.registryBackup) }
    }
}
