import Foundation

public struct Snapshot: Codable, Sendable, Equatable {
    public var generatedAt: Date
    public var memory: SystemMemory
    public var projects: [Project]
    public var repeatedCommands: [RepeatedCommand]
    public var orphans: [Orphan]
    /// Fontes que não puderam ser lidas. Lista vazia significa leitura completa.
    public var warnings: [String]
    public var load = MachineLoad()
    public var apps: [MachineApp] = []
    /// Máquina virtual e serviços do Docker, com os containers dentro. `nil` quando ele não está aberto.
    public var docker: Background?
    public var background = Background()

    func target(of row: Board.Row) -> ActionTarget? {
        if let app = apps.first(where: { Board.rowId($0) == row.id }) { return .app(app) }
        for project in projects {
            if let stack = project.stacks.first(where: { Board.rowId($0) == row.id }) { return .stack(stack) }
            if let session = project.sessions.first(where: { Board.rowId($0) == row.id }) { return .session(session) }
            if let worktree = project.worktrees.first(where: { Board.rowId($0) == row.id }) { return .worktree(worktree) }
        }
        return nil
    }
}

public struct SystemMemory: Codable, Sendable, Equatable {
    public enum Pressure: String, Codable, Sendable { case normal, warning, critical, unknown }

    public var totalBytes: UInt64
    public var usedBytes: UInt64
    public var swapUsedBytes: UInt64
    public var pressure: Pressure
}

public struct Project: Codable, Sendable, Equatable {
    public var name: String
    /// `nil` no grupo "Sem projeto".
    public var path: String?
    public var sessions: [AgentSession]
    public var stacks: [DockerStack]
    public var worktrees: [Worktree]

    public var memoryBytes: UInt64 {
        sessions.reduce(0) { $0 + $1.memoryBytes } + stacks.reduce(0) { $0 + $1.memoryBytes }
    }
    public var diskBytes: UInt64 { worktrees.reduce(0) { $0 + ($1.diskBytes ?? 0) } }
}

public struct AgentSession: Codable, Sendable, Equatable {
    public enum Agent: String, Codable, Sendable { case claude, codex, grok }

    public var pid: Int32
    public var agent: Agent
    public var cwd: String?
    public var startedAt: Date
    public var memoryBytes: UInt64
    public var processCount: Int
    public var cpuSeconds: Double = 0
    /// Fatia da CPU inteira da máquina, de 0 a 100.
    public var cpuPercent: Double?
    /// Aplicativo que hospeda a sessão (Orca, Terminal), quando dá para saber.
    public var host: String?
    // Campos do arquivo de sessão do Claude: ausentes quando não há arquivo.
    public var sessionId: String?
    public var name: String?
    public var kind: String?
    public var status: String?
    public var lastActivity: Date?
    public var configDir: String?
    /// Identificador que o `claude stop` aceita, só nas sessões em segundo plano.
    public var jobId: String?
    /// A conversa está gravada em disco e pode ser aberta de novo.
    public var isResumable = false

    /// Pasta em que a conversa foi aberta, que é onde ela pode ser retomada.
    public var projectDirectory: String?

    /// Sessão em segundo plano que depende do serviço aberto por esta. Não há garantia de que ela sobreviva sem esta.
    public var backgroundSession: String?
    /// Comandos que o agente deixou rodando.
    public var openCommands = 0

    var displayName: String { name ?? "Sessão \(Provider(agent).title)" }

    /// O que o usuário precisa saber antes de encerrar. `nil` quando não há risco.
    var closingRisk: String? {
        let doing: String? = switch status {
        case "busy": "Está trabalhando agora"
        case "shell": "Tem um comando rodando"
        case "waiting": "Está esperando você"
        default: openCommands > 0 ? "Deixou " + Format.count(openCommands, "comando aberto", "comandos abertos") : nil
        }
        let warnings = [doing, isResumable ? nil : "A conversa não pode ser retomada pela Ronda"].compactMap(\.self)
        return warnings.isEmpty ? nil : warnings.joined(separator: ". ")
    }

    var closingWarning: String? { closingRisk.map { $0 + (isResumable ? ". Hibernar mesmo assim?" : ". Encerrar mesmo assim?") } }
}

public struct DockerContainer: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var startedAt: Date?
    /// `nil` quando o consumo ainda não foi lido.
    public var memoryBytes: UInt64?
    public var cpuPercent: Double?
    /// Criado com `--rm`: o Docker o apaga ao parar.
    public var isTemporary = false
}

public struct DockerStack: Codable, Sendable, Equatable {
    public var name: String
    public var path: String?
    public var containers: [DockerContainer]

    public var memoryBytes: UInt64 { containers.reduce(0) { $0 + ($1.memoryBytes ?? 0) } }
    /// Como o Docker informa: 100 é um núcleo inteiro.
    public var cpuPercent: Double { containers.reduce(0) { $0 + ($1.cpuPercent ?? 0) } }
    public var hasUsage: Bool { containers.contains { $0.memoryBytes != nil } }
    public var startedAt: Date? { containers.compactMap(\.startedAt).min() }

    var stoppingRisk: String? {
        let lost = containers.filter(\.isTemporary).count
        return lost == 0 ? nil : Format.count(lost, "container temporário será apagado", "containers temporários serão apagados") + " ao parar"
    }

    var stoppingWarning: String? { stoppingRisk.map { $0 + ". Parar mesmo assim?" } }
}

public struct Worktree: Codable, Sendable, Equatable {
    public var path: String
    public var repository: String
    public var branch: String?
    public var head: String?
    public var state: WorktreeState
    /// Explica o estado quando ele sozinho não basta (sobretudo em `unknown`).
    public var reason: String?
    public var looseFiles: Int
    public var ignoredFiles: [String]
    public var processesInside: Int
    public var diskBytes: UInt64?
    public var lastFetch: Date?
    /// Terminais abertos nela sem nada rodando. Não contam como uso.
    public var idleTerminals = 0
    public var pullRequest: MergedPullRequest?
    public var createdAt: Date?

    /// Arquivos ignorados não estão no git: depois de esvaziar a Lixeira, não há outra cópia.
    var ignoredSummary: String? {
        guard !ignoredFiles.isEmpty else { return nil }
        return ignoredFiles.prefix(3).joined(separator: ", ") + (ignoredFiles.count > 3 ? " e mais \(ignoredFiles.count - 3)" : "")
    }
}

public struct RepeatedCommand: Codable, Sendable, Equatable {
    public var name: String
    public var copies: Int
    public var memoryBytes: UInt64
    public var sessionPids: [Int32]
}

public struct Orphan: Codable, Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var cwd: String?
    public var startedAt: Date
    public var memoryBytes: UInt64
    /// Distingue processos de mesmo nome na mesma pasta. Vem dos argumentos, então não sai no JSON.
    var fingerprint = ""

    private enum CodingKeys: String, CodingKey { case pid, name, cwd, startedAt, memoryBytes }
}
