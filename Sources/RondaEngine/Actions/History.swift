import Darwin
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
    /// Pedida pelo celular. Ausente nos registros antigos.
    public var isRemote: Bool?

    public init(title: String, detail: String, undo: Undo) {
        self.title = title
        self.detail = detail
        self.undo = undo
    }

    /// Projeto do item: branches de repositórios diferentes podem ter o mesmo nome. A stack já leva o nome dele.
    public var project: String? {
        switch undo {
        case .restoreWorktree(let item): (item.repository as NSString).lastPathComponent
        case .restoreFiles(let item): (item.repository as NSString).lastPathComponent
        case .resumeSession(let ticket): (ticket.cwd as NSString).lastPathComponent
        case .startStack, .openApp, .bootSimulator, .none: nil
        }
    }

    /// Vale também para a que falhou ou foi interrompida: parte dela pode ter acontecido.
    public var canUndo: Bool { (state == .done || state == .failed) && undo != .none }
}

public enum Undo: Codable, Sendable, Equatable {
    case startStack(containers: [String])
    case resumeSession(SessionTicket)
    case restoreWorktree(TrashedWorktree)
    case restoreFiles(DiscardedWork)
    case openApp(path: String)
    case bootSimulator(udid: String)
    case none

    var progress: String {
        switch self {
        case .startStack: "Subindo de novo"
        case .resumeSession: "Abrindo a conversa"
        case .restoreWorktree, .restoreFiles: "Trazendo de volta"
        case .openApp: "Abrindo"
        case .bootSimulator: "Ligando"
        case .none: ""
        }
    }

    /// O que volta aparece na tela do Mac, e não na do iPhone.
    public var opensOnMac: Bool { switch self { case .resumeSession, .openApp: true; default: false } }

    public var label: String? {
        switch self {
        case .startStack: "Subir de novo"
        case .resumeSession: "Retomar"
        case .restoreWorktree, .restoreFiles: "Restaurar"
        case .openApp: "Abrir de novo"
        case .bootSimulator: "Ligar de novo"
        case .none: nil
        }
    }
}

/// O descritor fica aberto até o fim da operação, sem passar para os filhos.
func acquireLock(_ path: String, waiting: Bool) throws -> Int32 {
    let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    while flock(fd, waiting ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
        let code = errno
        if code == EINTR { continue }
        close(fd)
        if code == EWOULDBLOCK { throw ActionError("a ação ainda está em curso") }
        throw POSIXError(.init(rawValue: code) ?? .EIO)
    }
    return fd
}

func releaseLock(_ fd: Int32) {
    flock(fd, LOCK_UN)
    close(fd)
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

    private let trash: @Sendable (URL) throws -> Void

    public init(directory: URL = History.defaultDirectory, trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.directory = directory
        self.trash = trash
    }

    /// Da mais nova para a mais antiga. Sempre do disco: outra Ronda aberta também grava aqui.
    public func entries() throws -> [HistoryEntry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        // Arquivo ilegível é erro, e não histórico vazio: gravar por cima perderia o que permite desfazer.
        return try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
    }

    private func edit(_ change: ([HistoryEntry]) -> [HistoryEntry]?) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let updated: [HistoryEntry]
        do {
            let fd = try acquireLock(directory.appendingPathComponent("historico.lock").path, waiting: true)
            defer { releaseLock(fd) }
            guard let changed = change(try entries()) else { return }
            updated = changed
            try save(updated)
        }
        prune(updated.dropFirst(Self.limit))
    }

    func add(_ entry: HistoryEntry) throws { try edit { [entry] + $0 } }

    func update(_ entry: HistoryEntry) throws { try edit { all in all.map { $0.id == entry.id ? entry : $0 } } }

    func closeInterrupted() throws {
        try edit { all in
            guard all.contains(where: { $0.state == .running }) else { return nil }
            return all.map { entry in
                guard entry.state == .running else { return entry }
                if case .restoreFiles(let item) = entry.undo, FileManager.default.fileExists(atPath: item.folder) {
                    guard let fd = try? acquireLock(item.folder + "/acao.lock", waiting: false) else { return entry }
                    releaseLock(fd)
                }
                var entry = entry
                entry.state = .failed
                entry.detail = "interrompida no meio"
                return entry
            }
        }
    }

    /// Reserva a ação para desfazer, relida do disco. Quem chama devolve com `endUndo`.
    func beginUndo(_ id: UUID) throws -> HistoryEntry {
        guard let entry = try entries().first(where: { $0.id == id }) else { throw ActionError("a ação não está mais no histórico") }
        guard entry.state != .undone else { throw ActionError("isto já foi desfeito") }
        guard entry.canUndo, undoing.insert(id).inserted else { throw ActionError("a ação ainda está em curso") }
        return entry
    }

    func endUndo(_ id: UUID) { undoing.remove(id) }

    func remove(_ id: UUID) throws { try edit { all in all.filter { $0.id != id } } }

    private func save(_ entries: [HistoryEntry]) throws {
        let kept = Array(entries.prefix(Self.limit)), manager = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(kept).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func prune(_ expired: ArraySlice<HistoryEntry>) {
        for old in expired {
            switch old.undo {
            case .restoreWorktree(let item): try? FileManager.default.removeItem(atPath: item.registryBackup)
            case .restoreFiles(let item):
                guard let fd = try? acquireLock(item.folder + "/acao.lock", waiting: false) else { continue }
                defer { releaseLock(fd) }
                try? trash(URL(fileURLWithPath: item.folder))
            case .startStack, .resumeSession, .openApp, .bootSimulator, .none: break
            }
        }
    }
}
