import Foundation

/// Itens vencidos do dia: a métrica de sucesso da v1.
public struct BaselineRecord: Codable, Sendable, Equatable {
    public var day: String
    public var worktrees: Int
    public var sessions: Int
    public var stacks: Int
    public var total: Int { worktrees + sessions + stacks }
}

public enum Baseline {
    static let staleAfter: TimeInterval = 24 * 3600

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ronda/baseline.json")
    }

    /// Sessão conta pela última atividade registrada, e a sem arquivo fica de fora por não haver como saber.
    /// Stack conta por tempo no ar, porque o Docker não informa o último uso.
    public static func record(for snapshot: Snapshot, calendar: Calendar = .current) -> BaselineRecord {
        func stale(_ date: Date?) -> Bool { date.map { snapshot.generatedAt.timeIntervalSince($0) > staleAfter } ?? false }
        let parts = calendar.dateComponents([.year, .month, .day], from: snapshot.generatedAt)
        return BaselineRecord(
            day: String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
            worktrees: snapshot.projects.flatMap(\.worktrees).filter(\.state.isDisposable).count,
            sessions: snapshot.projects.flatMap(\.sessions).filter { stale($0.lastActivity) }.count,
            stacks: snapshot.projects.flatMap(\.stacks).filter { stale($0.startedAt) }.count
        )
    }

    /// Guarda um registro por dia; repetir no mesmo dia substitui o anterior.
    public static func save(_ record: BaselineRecord, to url: URL = defaultURL) throws -> [BaselineRecord] {
        var records: [BaselineRecord] = []
        if FileManager.default.fileExists(atPath: url.path) {
            records = try JSONDecoder().decode([BaselineRecord].self, from: Data(contentsOf: url))
        }
        records = (records.filter { $0.day != record.day } + [record]).sorted { $0.day < $1.day }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: url, options: .atomic)
        return records
    }
}
