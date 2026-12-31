import Foundation

/// Quando algo parado entra em "Liberar o que está parado". Só muda o que é sugerido: nada sai sem o clique, e nenhuma trava afrouxa.
public struct CleaningRules: Codable, Sendable, Equatable {
    /// Prazos oferecidos, em horas.
    public static let choices = [4, 8, 24, 72]
    public static let usual = 24

    public var sessionHours = usual
    public var stackHours = usual
    /// Projetos que a limpeza nunca sugere, com o nome para mostrar quando nada dele estiver aberto.
    public internal(set) var spared: [String: String] = [:]

    public init() {}

    var sessionLimit: TimeInterval { Double(sessionHours) * 3600 }
    var stackLimit: TimeInterval { Double(stackHours) * 3600 }

    /// O ícone da barra não acende antes de um dia, para um prazo curto não o deixar aceso toda tarde.
    var forTheIcon: CleaningRules {
        var rules = self
        (rules.sessionHours, rules.stackHours) = (max(sessionHours, Self.usual), max(stackHours, Self.usual))
        return rules
    }

    public static func title(hours: Int) -> String { hours < 24 ? "\(hours) h" : Format.count(hours / 24, "dia", "dias") }

    static func load(_ defaults: UserDefaults, _ key: String) -> CleaningRules {
        guard let data = defaults.data(forKey: key), var rules = try? JSONDecoder().decode(CleaningRules.self, from: data) else { return CleaningRules() }
        if !choices.contains(rules.sessionHours) { rules.sessionHours = usual }
        if !choices.contains(rules.stackHours) { rules.stackHours = usual }
        return rules
    }
}

/// Uma mudança de regra, pedida na tela ou proposta na conversa.
public enum RuleChange: Sendable, Equatable {
    case sessions(hours: Int)
    case stacks(hours: Int)
    case project(id: String, name: String, isSpared: Bool)

    public func applied(to rules: CleaningRules) -> CleaningRules {
        var rules = rules
        switch self {
        case .sessions(let hours): rules.sessionHours = hours
        case .stacks(let hours): rules.stackHours = hours
        case .project(let id, let name, let isSpared): rules.spared[id] = isSpared ? name : nil
        }
        return rules
    }

    public var title: String {
        switch self {
        case .sessions(let hours): "Sessões: sugerir após \(CleaningRules.title(hours: hours)) paradas"
        case .stacks(let hours): "Stacks: sugerir após \(CleaningRules.title(hours: hours)) paradas"
        case .project(_, let name, let isSpared): isSpared ? "Nunca sugerir \(name)" : "Voltar a sugerir \(name)"
        }
    }

    /// O que vale antes de aplicar.
    public func current(in rules: CleaningRules) -> String {
        switch self {
        case .sessions: "Hoje é após " + CleaningRules.title(hours: rules.sessionHours)
        case .stacks(let hours): "Hoje é após " + CleaningRules.title(hours: rules.stackHours) + (hours < CleaningRules.usual ? ". Só conta com a rede dela parada o prazo inteiro" : "")
        case .project(_, _, let isSpared): isSpared ? "Hoje ele entra na limpeza" : "Hoje ele fica de fora da limpeza"
        }
    }
}

extension Snapshot {
    mutating func apply(_ rules: CleaningRules) {
        self.rules = rules
        for index in projects.indices { projects[index].rules = rules }
    }

    /// O prazo de uma stack parada há menos de um dia, em que a rede é a única prova de que ninguém a usa.
    func shortLimit(of target: ActionTarget) -> TimeInterval? {
        guard case .stack(let stack) = target, let project = projects.first(where: { $0.stacks.contains { Board.rowId($0) == Board.rowId(stack) } }) else { return nil }
        return project.idleLimit(of: stack, at: generatedAt).flatMap { $0 < Staleness.limit ? $0 : nil }
    }
}

/// Desde quando cada stack está sem tráfego de rede. O contador é acumulado, então o que houve entre duas leituras também aparece.
struct StackTracker {
    private struct Reading {
        var traffic: [String: UInt64]
        var since: Date
        var readAt: Date
        var wasQuiet = false
        var lastUse: Date?
    }

    /// Duas voltas e pouco da leitura de cinco minutos. Mais velha que isso, ela não diz nada sobre agora.
    private static let validity: TimeInterval = 12 * 60
    private var readings: [String: Reading] = [:]

    /// `traffic` só com o que respondeu: a stack que faltou guarda a leitura anterior.
    mutating func read(_ traffic: [String: UInt64], of stacks: [DockerStack], at now: Date) {
        var current: [String: Reading] = [:]
        for stack in stacks {
            let ids = stack.containers.map(\.id), found = traffic.filter { ids.contains($0.key) }, last = readings[Self.key(stack)]
            guard found.count == ids.count, !ids.isEmpty else { current[Self.key(stack)] = last; continue }
            var reading = Reading(traffic: found, since: now, readAt: now, wasQuiet: last?.wasQuiet == true, lastUse: last?.lastUse)
            // Containers que conversam sem parar nunca ficam quietos, e o tráfego deles não prova uso.
            if let last { if last.traffic == found { (reading.since, reading.wasQuiet) = (last.since, true) } else if last.wasQuiet { reading.lastUse = now } }
            current[Self.key(stack)] = reading
        }
        readings = current
    }

    func mark(_ snapshot: inout Snapshot) {
        for p in snapshot.projects.indices {
            for s in snapshot.projects[p].stacks.indices {
                let stack = snapshot.projects[p].stacks[s]
                // Container que entrou ou saiu depois da leitura: não é mais a mesma stack.
                guard let reading = readings[Self.key(stack)], snapshot.generatedAt.timeIntervalSince(reading.readAt) < Self.validity, Set(reading.traffic.keys) == Set(stack.containers.map(\.id)) else { continue }
                (snapshot.projects[p].stacks[s].quietSince, snapshot.projects[p].stacks[s].lastUse) = (reading.since, reading.lastUse)
                for c in stack.containers.indices { snapshot.projects[p].stacks[s].containers[c].traffic = reading.traffic[stack.containers[c].id] }
            }
        }
    }

    private static func key(_ stack: DockerStack) -> String { Board.rowId(stack) }
}
