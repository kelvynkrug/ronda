import Foundation

/// Regra única de "sem uso": vale para a métrica, para o selo do cabeçalho e para o ícone.
enum Staleness {
    static let limit: TimeInterval = 24 * 3600

    static func isStale(_ date: Date?, at now: Date) -> Bool { date.map { now.timeIntervalSince($0) > limit } ?? false }
}

extension AgentSession {
    /// Trabalhando ou com comando rodando, mesmo que o arquivo da sessão não mude há horas.
    var isRunning: Bool { status == "busy" || status == "shell" }

    /// Conta pela última atividade. Sem esse dado não há como saber, então não é dada como parada.
    public func isStale(at now: Date) -> Bool { !isRunning && Staleness.isStale(lastActivity, at: now) }
}

extension DockerStack {
    /// Conta por tempo no ar, porque o Docker não informa o último uso.
    public func isStale(at now: Date) -> Bool { Staleness.isStale(startedAt, at: now) }
}

extension Snapshot {
    /// Memória de sessões e stacks sem uso. Disco de worktree não entra.
    public var reclaimableBytes: UInt64 {
        projects.reduce(0) { total, project in
            total + project.sessions.filter { $0.isStale(at: generatedAt) }.reduce(0) { $0 + $1.memoryBytes }
                + project.stacks.filter { $0.isStale(at: generatedAt) }.reduce(0) { $0 + $1.memoryBytes }
        }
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
