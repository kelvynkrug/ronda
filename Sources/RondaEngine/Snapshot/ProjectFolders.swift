import Foundation
import Synchronization

/// Uma pasta onde a Ronda procura projetos, como aparece em Ajustes.
public struct ProjectFolder: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        case searching
        case found(repositories: Int)
        /// Disco externo desligado, ou pasta apagada.
        case missing
        /// O macOS não deixou ler.
        case locked
        /// Achada sozinha, mas a pessoa tirou.
        case removed
    }

    public var path: String
    public var state: State
    /// Achada pela Ronda, e não escolhida à mão. Ao ser tirada, continua na lista para poder voltar.
    var isAutomatic: Bool
    public var id: String { path }
    public var name: String { (path as NSString).abbreviatingWithTildeInPath }
}

/// Onde ficam os projetos: as pastas que a Ronda acha sozinha, menos as que a pessoa tirou e mais as que ela pôs.
public final class ProjectFolders: Sendable {
    private struct Choice: Codable { var added: [String] = [], removed: [String] = [] }

    /// Olhar as três primeiras faz o macOS pedir permissão, então só entram se a pessoa puser. As outras não guardam projetos.
    private static let skipped: Set<String> = ["Desktop", "Documents", "Downloads", "Applications", "Library", "Movies", "Music", "Pictures", "Public"]
    private static let key = "pastas"

    private let choice = Mutex(Choice())
    private let home: String
    /// O que achou e se conseguiu olhar tudo.
    private let detect: @Sendable () -> (found: [String], isComplete: Bool)

    public init(home: String = NSHomeDirectory()) {
        self.home = PathMatch.canonical(home)
        detect = { [home = self.home] in Self.detect(in: home) }
    }

    init(fixed: [String]) {
        home = PathMatch.canonical(NSHomeDirectory())
        detect = { (fixed.map(PathMatch.canonical), true) }
    }

    /// Pastas da pasta pessoal com algum repositório até a profundidade em que a varredura procura.
    static func detect(in home: String) -> (found: [String], isComplete: Bool) {
        var isComplete = true
        func entries(_ folder: String) -> [(name: String, isFolder: Bool)] {
            guard let entries = ImageDemand.entries(folder) else { isComplete = false; return [] }
            return entries
        }
        func hasRepository(_ folder: String, _ level: Int) -> Bool {
            let entries = entries(folder)
            // Arquivo no lugar da pasta é worktree ligada, que chega pelo repositório dela.
            if let git = entries.first(where: { $0.name == ".git" }) { return git.isFolder }
            return level < WorktreeCollector.depth && entries.contains { $0.isFolder && !$0.name.hasPrefix(".") && $0.name != "node_modules" && hasRepository(folder + "/" + $0.name, level + 1) }
        }
        let found = entries(home).filter { $0.isFolder && !$0.name.hasPrefix(".") && !skipped.contains($0.name) }
            .map { home + "/" + $0.name }.filter { hasRepository($0, 0) }.sorted()
        return (found, isComplete)
    }

    func paths() -> [String] { list().watched }

    /// Que projeto pede cada imagem. Com algo fora da vista, a falta de pedido não prova nada.
    func imageDemand() -> ImageDemand {
        let (folders, isComplete) = look()
        return ImageDemand(roots: folders.watched, isIncomplete: !isComplete || folders.contains { $0.state == .removed })
    }

    /// Tudo o que aparece em Ajustes, ainda sem contar os repositórios.
    func list() -> [ProjectFolder] { look().folders }

    private func look() -> (folders: [ProjectFolder], isComplete: Bool) {
        let (found, isComplete) = detect(), choice = choice.withLock { $0 }
        let folders = found.map { ProjectFolder(path: $0, state: choice.removed.contains($0) ? .removed : .searching, isAutomatic: true) }
            + choice.added.filter { !found.contains($0) }.map { ProjectFolder(path: $0, state: .searching, isAutomatic: false) }
        return (folders.sorted { $0.path < $1.path }, isComplete)
    }

    func check(_ path: String) throws -> String {
        let path = PathMatch.canonical(path)
        guard path != "/", !PathMatch.contains(path, home) else { throw ActionError("Escolha só a pasta dos projetos, e não a pasta pessoal inteira.") }
        return path
    }

    func add(_ path: String) throws -> String {
        let path = try check(path)
        choice.withLock {
            $0.removed.removeAll { $0 == path }
            if !$0.added.contains(path) { $0.added.append(path) }
        }
        return path
    }

    func remove(_ path: String) {
        choice.withLock {
            $0.added.removeAll { $0 == path }
            if !$0.removed.contains(path) { $0.removed.append(path) }
        }
    }

    public func load(_ defaults: UserDefaults?) {
        guard let data = defaults?.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Choice.self, from: data) else { return }
        choice.withLock { $0 = saved }
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(choice.withLock { $0 }) { defaults.set(data, forKey: Self.key) }
    }
}

extension [ProjectFolder] {
    var watched: [String] { filter { $0.state != .removed }.map(\.path) }
}
