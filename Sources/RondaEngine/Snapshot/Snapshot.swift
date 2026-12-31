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
    /// O aplicativo do Docker, com o que para junto se ele for encerrado.
    var dockerApp: MachineApp?
    public var background = Background()
    /// O que há dentro de cada linha, processo por processo. Fica fora do JSON.
    var inside: [String: [ProcessItem]] = [:]
    var ports: [PortUse] = []
    var rules = CleaningRules()

    private enum CodingKeys: String, CodingKey {
        case generatedAt, memory, projects, repeatedCommands, orphans, warnings, load, apps, docker, dockerApp, background
    }

    func process(_ id: String) -> ProcessItem? {
        guard id.hasPrefix(ProcessItem.prefix) else { return nil }
        return inside.values.lazy.flatMap(\.self).first { $0.id == id }
    }

    func portOwner(_ id: String) -> String? { ports.first { Board.rowId($0) == id }?.owner }

    func copies(of command: RepeatedCommand) -> [(session: AgentSession, item: ProcessItem)] {
        projects.flatMap(\.sessions).flatMap { session in
            (inside[Board.rowId(session)] ?? []).filter { command.pids.contains($0.pid) }.map { (session, $0) }
        }
    }

    func container(_ id: String) -> (container: DockerContainer, stack: DockerStack)? {
        for stack in projects.flatMap(\.stacks) { if let container = stack.containers.first(where: { Board.rowId($0) == id }) { return (container, stack) } }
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
    var rules = CleaningRules()

    private enum CodingKeys: String, CodingKey { case name, path, sessions, stacks, worktrees }

    public var id: String { path ?? ProjectGrouper.noProject }
    /// O usuário pediu para nunca sugerir a limpeza dele.
    var isSpared: Bool { rules.spared[id] != nil }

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
    public var growth: Growth?

    var displayName: String { name ?? "Sessão \(Provider(agent).title)" }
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
    /// Portas publicadas no Mac.
    var ports: [UInt16] = []
    /// Bytes que já passaram pela rede dele, na última leitura.
    var traffic: UInt64?

    private enum CodingKeys: String, CodingKey { case id, name, startedAt, memoryBytes, cpuPercent, isTemporary }
}

public struct DockerStack: Codable, Sendable, Equatable {
    public var name: String
    public var path: String?
    public var containers: [DockerContainer]
    /// Desde quando a Ronda vê a rede dela parada. `nil` sem leitura de todos os containers.
    var quietSince: Date?
    /// Última vez que a rede dela andou depois de ter ficado parada.
    var lastUse: Date?

    private enum CodingKeys: String, CodingKey { case name, path, containers }

    public var memoryBytes: UInt64 { containers.reduce(0) { $0 + ($1.memoryBytes ?? 0) } }
    /// Como o Docker informa: 100 é um núcleo inteiro.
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
    /// Terminais abertos nela sem nada rodando. Não contam como uso.
    public var idleTerminals = 0
    public var pullRequest: MergedPullRequest?
    public var createdAt: Date?
    /// Os commits dela já estão na branch padrão.
    public var isInBase = false
    /// Commits que ficaram para trás e só o histórico dela segura.
    public var oldCommits = 0
    /// Por que a pasta não pode ir para a Lixeira. `nil` quando pode, com confirmação.
    public var folderRefusal: String?
    /// Último commit ou edição.
    public var lastTouched: Date?

    /// Sem branch vale o nome da pasta, que pode ser o mesmo do repositório.
    public var title: String {
        let name = (path as NSString).lastPathComponent
        return branch ?? (name == (repository as NSString).lastPathComponent ? path.split(separator: "/").suffix(2).joined(separator: "/") : name)
    }

    /// Pergunta antes de apagar a pasta de um trabalho que não chegou à main.
    var folderQuestion: String {
        [
            "Mover a pasta para a Lixeira?",
            looseFiles == 0 ? nil : Format.count(looseFiles, "arquivo sem commit vai junto", "arquivos sem commit vão junto") + " e só dá para recuperar enquanto a Lixeira não for esvaziada.",
            isInBase ? nil : branch.map { "Os commits ficam na branch \($0): não a apague antes de levá-los para a main." } ?? "Os commits continuam no repositório.",
            oldCommits == 0 ? nil : Format.count(oldCommits, "commit antigo, fora de qualquer branch, fica guardado", "commits antigos, fora de qualquer branch, ficam guardados") + " no repositório.",
            ignoredSummary.map { "Vão junto arquivos fora do git: \($0)." },
        ].compactMap(\.self).joined(separator: " ")
    }

    /// Arquivos ignorados não estão no git: depois de esvaziar a Lixeira, não há outra cópia.
    var ignoredSummary: String? {
        guard !ignoredFiles.isEmpty else { return nil }
        // Primeiro o que pode ser trabalho: resultado de build e de teste se refaz.
        let generated: Set = ["dist", "dist-e2e", "build", "out", "coverage", ".vite", "test-results", "playwright-report", ".temp", ".branches", "target"]
        func isGenerated(_ path: String) -> Bool { path.split(separator: "/").contains { generated.contains(String($0)) } }
        let ignoredFiles = ignoredFiles.filter { !isGenerated($0) } + ignoredFiles.filter(isGenerated)
        return ignoredFiles.prefix(3).joined(separator: ", ") + (ignoredFiles.count > 3 ? " e mais \(ignoredFiles.count - 3)" : "")
    }
}

public struct RepeatedCommand: Codable, Sendable, Equatable {
    public var name: String
    public var copies: Int
    public var memoryBytes: UInt64
    public var sessionPids: [Int32]
    /// Cada cópia, pelo processo dela.
    var pids: Set<Int32> = []
    /// Separa comandos diferentes com o mesmo nome curto, sem expor os argumentos.
    var fingerprint = ""

    private enum CodingKeys: String, CodingKey { case name, copies, memoryBytes, sessionPids }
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
