import Foundation

/// Itens vencidos do dia: a métrica de sucesso da v1.
public struct BaselineRecord: Codable, Sendable, Equatable {
    public var day: String
    public var worktrees: Int
    public var sessions: Int
    public var stacks: Int
    public var total: Int { worktrees + sessions + stacks }

    public init(day: String, worktrees: Int, sessions: Int, stacks: Int) {
        (self.day, self.worktrees, self.sessions, self.stacks) = (day, worktrees, sessions, stacks)
    }
}

public enum Baseline {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ronda/baseline.json")
    }

    public struct Summary: Sendable {
        /// Do mais antigo ao mais recente, sem preencher os dias sem leitura.
        public let records: [BaselineRecord]
        public var withinGoal: Int { records.filter { $0.total <= Baseline.goal }.count }

        public init(records: [BaselineRecord]) { self.records = records }
    }

    /// Itens vencidos por dia que a v1 se propõe a não passar.
    public static let goal = 2

    private static func day(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Sempre pelo prazo de um dia, para os dias poderem ser comparados.
    public static func record(for snapshot: Snapshot, calendar: Calendar = .current) -> BaselineRecord {
        var snapshot = snapshot
        snapshot.apply(CleaningRules())
        return BaselineRecord(
            day: day(snapshot.generatedAt, calendar: calendar),
            worktrees: snapshot.projects.flatMap(\.worktrees).filter { $0.state.isDisposable && $0.isLeftover(at: snapshot.generatedAt) }.count,
            sessions: snapshot.projects.flatMap(\.sessions).filter { $0.isStale(at: snapshot.generatedAt) }.count,
            stacks: snapshot.projects.reduce(0) { total, project in total + project.stacks.filter { project.isStale($0, at: snapshot.generatedAt) }.count }
        )
    }

    /// Guarda um registro por dia; repetir no mesmo dia substitui o anterior.
    public static func save(_ record: BaselineRecord, to url: URL = defaultURL) throws -> [BaselineRecord] {
        try update(record, to: url, automaticAt: nil).records
    }

    static let interval: TimeInterval = 30 * 60

    private static func update(_ record: BaselineRecord, to url: URL, automaticAt now: Date?) throws -> (records: [BaselineRecord], lastWrite: Date?) {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = try acquireLock(url.deletingPathExtension().appendingPathExtension("lock").path, waiting: now == nil)
        defer { releaseLock(fd) }
        let previous = try read(url)
        if let now, let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           now >= modified, now.timeIntervalSince(modified) < interval {
            return (previous, modified)
        }
        if previous.first(where: { $0.day == record.day }) == record { return (previous, nil) }
        let records = (previous.filter { $0.day != record.day } + [record]).sorted { $0.day < $1.day }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: url, options: .atomic)
        return (records, now)
    }

    private static func read(_ url: URL) throws -> [BaselineRecord] {
        do {
            let records = try JSONDecoder().decode([BaselineRecord].self, from: Data(contentsOf: url))
            for record in records {
                let (items, overflow) = record.sessions.addingReportingOverflow(record.stacks)
                guard min(record.sessions, record.stacks, record.worktrees) >= 0, !overflow,
                      !items.addingReportingOverflow(record.worktrees).overflow else { throw CocoaError(.fileReadCorruptFile) }
            }
            return records
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    actor Recorder {
        private let url: URL
        private var lastWrite: Date?
        private var lastCheck: (record: BaselineRecord, at: Date)?

        init(directory: URL) { url = directory.appendingPathComponent("baseline.json") }

        func recent(at now: Date = Date(), calendar: Calendar = .current) throws -> Summary {
            let today = calendar.startOfDay(for: now)
            let first = calendar.date(byAdding: .day, value: -13, to: today) ?? today
            let days = day(first, calendar: calendar)...day(today, calendar: calendar)
            return Summary(records: try read(url).filter { days.contains($0.day) }.sorted { $0.day < $1.day })
        }

        func observe(_ snapshot: Snapshot) {
            let now = snapshot.generatedAt
            if let lastWrite, now.timeIntervalSince(lastWrite) < interval { return }
            // Docker fechado quer dizer zero stacks. Aberto e sem resposta, não se sabe.
            let isDockerOpen = snapshot.docker != nil || snapshot.dockerApp != nil
            guard !(isDockerOpen && snapshot.warnings.contains(SnapshotBuilder.dockerMissing)) else { return }
            for project in snapshot.projects {
                guard project.stacks.allSatisfy({ $0.containers.allSatisfy { $0.startedAt != nil && $0.cpuPercent != nil } }) else { return }
            }
            let current = record(for: snapshot)
            // O CLI também grava aqui. Mesmo sem mudança na tela, volte a conferir o arquivo.
            if let lastCheck, current == lastCheck.record, now.timeIntervalSince(lastCheck.at) < interval { return }
            do {
                let result = try update(current, to: url, automaticAt: now)
                lastWrite = result.lastWrite
                lastCheck = result.lastWrite == nil ? (current, now) : nil
            } catch {
                // O arquivo pode ser recuperado pelo usuário. Uma nova amostra tentará de novo.
            }
        }
    }
}
