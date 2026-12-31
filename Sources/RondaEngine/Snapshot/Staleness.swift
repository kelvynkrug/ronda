import Foundation

/// Prazo de sempre, de um dia. As regras do usuário mudam o que é sugerido; a métrica diária fica neste.
enum Staleness {
    static let limit: TimeInterval = 24 * 3600

    static func isStale(_ date: Date?, at now: Date, after limit: TimeInterval = limit) -> Bool { date.map { now.timeIntervalSince($0) > limit } ?? false }
}

extension AgentSession {
    /// Trabalhando ou com comando rodando, mesmo que o arquivo da sessão não mude há horas.
    var isRunning: Bool { status == "busy" || status == "shell" }

    /// Conta pela última atividade. Sem esse dado não há como saber, então não é dada como parada.
    func isStale(at now: Date, after limit: TimeInterval = Staleness.limit) -> Bool { !isRunning && Staleness.isStale(lastActivity, at: now, after: limit) }
}

extension Project {
    /// CPU, somada por núcleo, a partir da qual a stack está trabalhando para alguém.
    private static let busyStack = 50.0

    func isStale(_ session: AgentSession, at now: Date) -> Bool { session.isStale(at: now, after: rules.sessionLimit) }
    func isStale(_ stack: DockerStack, at now: Date) -> Bool { idleLimit(of: stack, at: now) != nil }

    /// O prazo pelo qual a stack está parada. `nil` se ela não está.
    /// O Docker não informa o último uso. Vale o tempo no ar, desde que ninguém tenha trabalhado no projeto nesse meio tempo.
    /// Antes de um dia isso não basta, porque ela pode estar servindo só ao navegador: a rede dela precisa ter ficado parada o prazo inteiro.
    func idleLimit(of stack: DockerStack, at now: Date) -> TimeInterval? {
        let limit = rules.stackLimit
        // No ar há dias, mas usada há pouco.
        if limit < Staleness.limit, let used = stack.lastUse, !Staleness.isStale(used, at: now, after: limit) { return nil }
        let needed = limit >= Staleness.limit || Staleness.isStale(stack.quietSince, at: now, after: limit) ? limit : Staleness.limit
        let isIdle = Staleness.isStale(stack.startedAt, at: now, after: needed) && stack.cpuPercent < Self.busyStack && sessions.allSatisfy { $0.isStale(at: now, after: needed) }
        return isIdle ? needed : nil
    }
}

extension Worktree {
    /// Sem commit e aberta há pouco é trabalho começando, não sobra.
    func isLeftover(at now: Date) -> Bool {
        switch state {
        case .doneInUse: true
        // Sem branch, a recém-criada também está no commit da main.
        case .dead: branch != nil || Staleness.isStale(createdAt, at: now)
        case .empty: Staleness.isStale(createdAt, at: now)
        default: false
        }
    }
}

extension Worktree {
    private static let forgottenAfter: TimeInterval = 3 * 24 * 3600

    /// Trabalho que não chegou à main e em que ninguém mexe há dias.
    func isForgotten(at now: Date) -> Bool {
        [.uncommitted, .alive].contains(state) && processesInside == 0 && Staleness.isStale(lastTouched, at: now, after: Self.forgottenAfter)
    }
}

extension Snapshot {
    /// Memória parada que acende o ícone. Disco de worktree não entra.
    var reclaimableBytes: UInt64 {
        var patient = self
        patient.apply(rules.forTheIcon)
        return patient.sweep?.freed.memory ?? 0
    }

    public var needsAttention: Bool {
        reclaimableBytes > 1_073_741_824 || memory.pressure == .warning || memory.pressure == .critical
    }
}

/// Mede a ociosidade de sessões sem arquivo próprio (Codex) pelo consumo de CPU entre amostras.
struct IdleTracker {
    private struct Key: Hashable { var pid: Int32; var startedAt: Date }
    private struct Reading { var cpuSeconds: Double; var at: Date; var lastActive: Date; var wasSeenActive = false }

    private static let activeShare = 0.02
    /// Sem nunca ter visto atividade, só afirma que está parada depois de observar por este tempo.
    private static let minimumObservation: TimeInterval = 3600
    private var readings: [Key: Reading] = [:]

    mutating func update(_ snapshot: inout Snapshot) {
        let now = snapshot.generatedAt
        var current: [Key: Reading] = [:]
        for p in snapshot.projects.indices {
            for s in snapshot.projects[p].sessions.indices where snapshot.projects[p].sessions[s].lastActivity == nil {
                let session = snapshot.projects[p].sessions[s], key = Key(pid: session.pid, startedAt: session.startedAt)
                var reading = Reading(cpuSeconds: session.cpuSeconds, at: now, lastActive: now), isActive = false
                if let last = readings[key] {
                    let interval = now.timeIntervalSince(last.at)
                    // A soma cai quando um processo filho termina, e isso também é atividade.
                    isActive = interval > 0 && abs(session.cpuSeconds - last.cpuSeconds) > interval * Self.activeShare
                    if interval <= 0 {
                        reading = last
                    } else if !isActive {
                        reading.lastActive = last.lastActive
                    }
                    reading.wasSeenActive = last.wasSeenActive || isActive
                }
                current[key] = reading
                if isActive { snapshot.projects[p].sessions[s].status = "busy" }
                if reading.wasSeenActive || now.timeIntervalSince(reading.lastActive) >= Self.minimumObservation {
                    snapshot.projects[p].sessions[s].lastActivity = reading.lastActive
                }
            }
        }
        readings = current
    }
}
