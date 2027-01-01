import Foundation

/// Quem está por trás de um item: a ferramenta de IA, o Docker, o git ou o próprio Mac.
public enum Provider: String, Sendable, CaseIterable {
    case claude, codex, grok, docker, git, machine

    public var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .grok: "Grok"
        case .docker: "Docker"
        case .git: "Worktrees"
        case .machine: "Máquina"
        }
    }

    init(_ agent: AgentSession.Agent) {
        self = switch agent { case .claude: .claude; case .codex: .codex; case .grok: .grok }
    }

    /// Os apps de mesa das ferramentas de IA contam com elas, e não com o resto do Mac.
    init(_ app: MachineApp) {
        let id = app.bundleId ?? ""
        self = if id.hasPrefix("com.anthropic.") || app.path.contains("/claude/versions/") { .claude }
            else if id.hasPrefix("com.openai.") { .codex }
            else if app.name.hasPrefix("Grok") { .grok }
            else { .machine }
    }
}

/// Como o usuário quer ver a lista.
public struct Arrangement: Sendable, Equatable {
    public enum Grouping: String, Codable, Sendable, CaseIterable {
        case project, provider, kind, none

        public var title: String {
            switch self {
            case .project: "Projeto"
            case .provider: "Provider"
            case .kind: "Tipo"
            case .none: "Sem grupo"
            }
        }
    }

    public enum Order: String, Codable, Sendable, CaseIterable {
        case memory, cpu, disk, idle

        public var title: String {
            switch self {
            case .memory: "Memória"
            case .cpu: "CPU"
            case .disk: "Disco"
            case .idle: "Parado há mais tempo"
            }
        }
    }

    public var grouping: Grouping
    public var order: Order

    public init(grouping: Grouping = .project, order: Order = .memory) {
        self.grouping = grouping
        self.order = order
    }
}
