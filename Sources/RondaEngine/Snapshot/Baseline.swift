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
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ronda/baseline.json")
    }

    /// Sempre pelo prazo de um dia, para os dias poderem ser comparados.
    public static func record(for snapshot: Snapshot, calendar: Calendar = .current) -> BaselineRecord {
        var snapshot = snapshot
        snapshot.apply(CleaningRules())
        let parts = calendar.dateComponents([.year, .month, .day], from: snapshot.generatedAt)
        return BaselineRecord(
            day: String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
            worktrees: snapshot.projects.flatMap(\.worktrees).filter { $0.state.isDisposable && $0.isLeftover(at: snapshot.generatedAt) }.count,
            sessions: snapshot.projects.flatMap(\.sessions).filter { $0.isStale(at: snapshot.generatedAt) }.count,
            stacks: snapshot.projects.reduce(0) { total, project in total + project.stacks.filter { project.isStale($0, at: snapshot.generatedAt) }.count }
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
