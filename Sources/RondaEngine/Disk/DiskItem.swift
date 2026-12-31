import Foundation

/// Algo que ocupa espaço fora das worktrees. O que dá para apagar não tem volta, então sempre pergunta.
public struct DiskItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case simulator(udid: String)
        case image(id: String, references: [String])
        case npmCache(path: String)
        /// Só mostra o tamanho e abre o lugar certo.
        case runtime(id: String)
        case trash(path: String)
    }

    public var kind: Kind
    public var name: String
    /// Versão e trecho do identificador, porque há aparelhos com o mesmo nome.
    public var version: String?
    /// `nil` quando o macOS não deixa medir.
    public var bytes: UInt64?
    /// Quando o simulador foi ligado ou desligado pela última vez, ou quando a imagem foi criada.
    public var date: Date?
    public var isRunning = false

    public var id: String {
        switch kind {
        case .simulator(let udid): "disk|simulator|" + udid
        case .image(let id, _): "disk|image|" + id
        case .npmCache: "disk|npm"
        case .runtime(let id): "disk|runtime|" + id
        case .trash: "disk|trash"
        }
    }

    /// Todos os nomes da imagem, com o endereço de onde vieram: o comando tira todos.
    var references: String? {
        guard case .image(_, let references) = kind, !references.isEmpty else { return nil }
        return references.joined(separator: " e ")
    }

    /// `nil` no que a Ronda não apaga.
    var question: String? {
        let size = bytes.map { ", " + Format.size($0) } ?? ""
        return switch kind {
        case .simulator: "Apaga “\(name)” (\(version ?? "sem versão")) com os apps e os dados dele\(size). Não dá para desfazer. Apagar?"
        case .image: "Apaga \(references ?? "a imagem sem nome")\(size). Nem toda imagem dá para baixar de novo, e a que foi feita aqui só volta sendo refeita. O projeto que a pede não sobe sem ela. Apagar?"
        case .npmCache: "Apaga os pacotes guardados\(size). O npm baixa de novo o que precisar, e as próximas instalações demoram mais. Apagar?"
        case .runtime, .trash: nil
        }
    }

    var outcome: String {
        let size = bytes.map { " · liberou até " + Format.size($0) } ?? ""
        return switch kind {
        case .simulator: "Simulador apagado" + size
        // O nome inteiro, para saber o que baixar de novo.
        case .image: "Imagem apagada" + size + (references.map { " · " + $0 } ?? "")
        default: "Cache apagado" + size
        }
    }
}

/// O que cada fonte respondeu. `nil` enquanto ela não foi lida ou quando falhou.
public struct DiskInventory: Sendable, Equatable {
    public enum Source: Sendable, CaseIterable { case simulators, images, npm, runtimes, trash }

    public internal(set) var items: [Source: [DiskItem]] = [:]
    public internal(set) var failed: Set<Source> = []
    /// Imagens sem container que são a criada por último de cada nome, ou sem data confiável. Ficam de fora da lista.
    public internal(set) var newestImages = 0

    public subscript(source: Source) -> [DiskItem] { items[source] ?? [] }

    private static let idleAfter: TimeInterval = 7 * 24 * 3600

    /// Quantos dos simuladores mostrados estão parados há mais de uma semana, para o título recolhido.
    public static func idleNotice(_ simulators: [Board.Row], at now: Date) -> String? {
        let idle = simulators.filter { $0.presence == nil && Staleness.isStale($0.since, at: now, after: idleAfter) }.count
        return idle > 0 ? Format.count(idle, "parado", "parados") + " há 7 d" : nil
    }

    func item(_ id: String) -> DiskItem? { items.values.lazy.joined().first { $0.id == id } }
}
