import Foundation

/// Quanto a memória de um item subiu sem voltar.
public struct Growth: Codable, Sendable, Equatable {
    public var bytes: UInt64
    /// Quando ele ainda estava no tamanho menor.
    public var since: Date
}

/// Acompanha o peso de sessões, apps e programas para apontar o que cresce e não devolve.
struct GrowthTracker {
    private struct Reading { var at: Date; var bytes: UInt64 }

    static let window: TimeInterval = 6 * 3600
    /// Pico de compilação ou de página pesada passa antes disto.
    static let settling: TimeInterval = 5 * 60
    /// Todo programa cresce ao abrir.
    static let warmup: TimeInterval = 10 * 60
    private static let interval: TimeInterval = 55
    private static let smallest: UInt64 = 500 * 1_048_576

    private var readings: [String: [Reading]] = [:]

    mutating func update(_ snapshot: inout Snapshot) {
        let now = snapshot.generatedAt
        var current: [String: [Reading]] = [:]
        func follow(_ id: String, _ startedAt: Date, _ bytes: UInt64) -> Growth? {
            guard now.timeIntervalSince(startedAt) >= Self.warmup else { return nil }
            var list = (readings[id] ?? []).filter { now.timeIntervalSince($0.at) < Self.window }
            if list.last.map({ now.timeIntervalSince($0.at) >= Self.interval }) ?? true { list.append(Reading(at: now, bytes: bytes)) }
            current[id] = list
            return Self.growth(list, bytes, now)
        }
        for p in snapshot.projects.indices {
            for s in snapshot.projects[p].sessions.indices {
                let session = snapshot.projects[p].sessions[s]
                snapshot.projects[p].sessions[s].growth = follow(Board.rowId(session), session.startedAt, session.memoryBytes)
            }
        }
        for index in snapshot.apps.indices {
            let app = snapshot.apps[index]
            snapshot.apps[index].growth = follow("\(Board.rowId(app))|\(app.pid)", app.startedAt, app.memoryBytes)
        }
        for index in snapshot.background.items.indices where snapshot.background.items[index].kind == .program {
            let item = snapshot.background.items[index]
            snapshot.background.items[index].growth = follow("\(Board.rowId(item))|\(item.roots.map(\.pid).sorted())", item.startedAt, item.memoryBytes)
        }
        readings = current
    }

    /// Vale o menor peso dos últimos minutos, para um pico não contar, contra o menor de antes.
    private static func growth(_ list: [Reading], _ bytes: UInt64, _ now: Date) -> Growth? {
        // Depois de o Mac dormir, os últimos minutos têm uma leitura só, e ela pode ser um pico.
        guard let split = list.firstIndex(where: { now.timeIntervalSince($0.at) < settling }), split > 0,
              now.timeIntervalSince(list[split].at) >= settling - 2 * interval else { return nil }
        let held = min(bytes, list[split...].map(\.bytes).min() ?? bytes)
        // Entre iguais vale o mais recente: foi dali que ele subiu.
        guard let low = list[..<split].reversed().min(by: { $0.bytes < $1.bytes }), held > low.bytes else { return nil }
        let grown = held - low.bytes
        return grown >= smallest && Double(held) >= Double(low.bytes) * 1.5 ? Growth(bytes: grown, since: low.at) : nil
    }
}
