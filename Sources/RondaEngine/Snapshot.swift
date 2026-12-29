import Foundation

public struct Snapshot: Codable, Sendable, Equatable {
    public var generatedAt: Date
    public var memory: SystemMemory
    public var projects: [Project]
    public var repeatedCommands: [RepeatedCommand]
    public var orphans: [Orphan]
    /// Fontes que não puderam ser lidas. Lista vazia significa leitura completa.
    public var warnings: [String]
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
    public enum Agent: String, Codable, Sendable { case claude, codex }

    public var pid: Int32
    public var agent: Agent
    public var cwd: String?
    public var startedAt: Date
    public var memoryBytes: UInt64
    public var processCount: Int
    public var cpuSeconds: Double = 0
    /// Aplicativo que hospeda a sessão (Orca, Terminal), quando dá para saber.
    public var host: String?
    // Campos do arquivo de sessão do Claude: ausentes quando não há arquivo.
    public var sessionId: String?
    public var name: String?
    public var kind: String?
    public var status: String?
    public var lastActivity: Date?
    public var configDir: String?
}

public struct DockerContainer: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var startedAt: Date?
    /// `nil` quando o consumo ainda não foi lido.
    public var memoryBytes: UInt64?
    public var cpuPercent: Double?
}

public struct DockerStack: Codable, Sendable, Equatable {
    public var name: String
    public var path: String?
    public var containers: [DockerContainer]

    public var memoryBytes: UInt64 { containers.reduce(0) { $0 + ($1.memoryBytes ?? 0) } }
    public var cpuPercent: Double { containers.reduce(0) { $0 + ($1.cpuPercent ?? 0) } }
    public var hasUsage: Bool { containers.contains { $0.memoryBytes != nil } }
    public var startedAt: Date? { containers.compactMap(\.startedAt).min() }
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
