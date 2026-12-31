import Foundation
import Testing
@testable import RondaEngine

struct BaselineTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("baseline.json") }
    private let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 12))!

    private func sample(_ date: Date, count: Int = 0, warnings: [String] = []) -> Snapshot {
        let sessions = (0..<count).map {
            AgentSession(pid: Int32(100 + $0), agent: .claude, startedAt: date - 100_000, memoryBytes: 1,
                         processCount: 1, lastActivity: date - 90_000)
        }
        let project = Project(name: "A", path: nil, sessions: sessions, stacks: [], worktrees: [])
        return Snapshot(generatedAt: date, memory: SystemMemory(totalBytes: 10, usedBytes: 5, swapUsedBytes: 0, pressure: .normal),
                        projects: [project], repeatedCommands: [], orphans: [], warnings: warnings)
    }

    @Test func latestChangeWinsAtMostTwiceAnHour() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Baseline.Recorder(directory: directory)
        await recorder.observe(sample(noon))
        await recorder.observe(sample(noon + 1799, count: 1))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [0])
        await recorder.observe(sample(noon + 1800, count: 2))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [2])
        let stamp = try url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        await recorder.observe(sample(noon + 3600, count: 2))
        let same = try url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        #expect(stamp?.isEqual(same) == true)
        await recorder.observe(sample(noon + 3601, count: 3))
        await recorder.observe(sample(noon + 86400, count: 3))
        #expect(try await recorder.recent(at: noon + 86400).records.map(\.total) == [3, 3])
    }

    @Test func restartRespectsThePreviousWrite() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try Baseline.save(Baseline.record(for: sample(noon)), to: url)
        try FileManager.default.setAttributes([.modificationDate: noon], ofItemAtPath: url.path)
        let recorder = Baseline.Recorder(directory: directory)
        await recorder.observe(sample(noon + 60, count: 2))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [0])
        await recorder.observe(sample(noon + 1800, count: 2))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [2])
    }

    @Test func missingSourcesDoNotUndercountButClosedDockerIsValid() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Baseline.Recorder(directory: directory)
        let closed = sample(noon, count: 2, warnings: ["Docker ausente ou parado"])
        var open = closed
        open.docker = Background()
        await recorder.observe(open)
        open.docker = nil
        open.dockerApp = MachineApp(pid: 100, name: "Docker", path: "/Docker.app", startedAt: noon, memoryBytes: 1, processCount: 1, canQuit: true)
        await recorder.observe(open)
        var partial = sample(noon)
        let container = DockerContainer(id: "a", name: "db", startedAt: nil, memoryBytes: nil, cpuPercent: nil)
        partial.projects[0].stacks = [DockerStack(name: "db", path: nil, containers: [container])]
        await recorder.observe(partial)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        await recorder.observe(closed)
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [2])
    }

    /// Um repositório que saiu do servidor avisa para sempre, e não pode calar a métrica.
    @Test func failureToReachTheServerDoesNotSilenceTheMetric() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Baseline.Recorder(directory: directory)
        await recorder.observe(sample(noon, count: 1, warnings: ["não foi possível atualizar A"]))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [1])
    }

    @Test func corruptFileSurvivesAutomaticAndManualWrites() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let damaged = Data("[".utf8)
        try damaged.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: noon - 7200], ofItemAtPath: url.path)
        let recorder = Baseline.Recorder(directory: directory)
        await recorder.observe(sample(noon))
        #expect(throws: DecodingError.self) { try Baseline.save(Baseline.record(for: sample(noon)), to: url) }
        #expect(try Data(contentsOf: url) == damaged)
    }

    @Test func lastFourteenCalendarDaysIncludeTodayAndSkipGaps() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Baseline.Recorder(directory: directory)
        #expect(try await recorder.recent(at: noon).records.isEmpty)
        for (offset, total) in [(-14, 0), (-13, 2), (-3, 3), (0, 1), (1, 2)] {
            let date = try #require(Calendar.current.date(byAdding: .day, value: offset, to: noon))
            _ = try Baseline.save(Baseline.record(for: sample(date, count: total)), to: url)
        }
        let summary = try await recorder.recent(at: noon)
        #expect(summary.records.map(\.total) == [2, 3, 1])
        #expect(summary.withinGoal == 2)
    }

    @Test @MainActor func monitorReadsOnlyItsHistoryDirectory() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let monitor = RondaMonitor(history: History(directory: directory))
        let fresh = sample(Date(), count: 2)
        monitor.present(fresh)
        #expect(try await monitor.recentBaseline().records.isEmpty)
        let record = Baseline.record(for: fresh)
        _ = try Baseline.save(record, to: url)
        #expect(try await monitor.recentBaseline().records == [record])
    }

    @Test func aManualUpdateDoesNotLeaveTheMonitorWithAnOldValue() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Baseline.Recorder(directory: directory)
        await recorder.observe(sample(noon, count: 1))
        _ = try Baseline.save(Baseline.record(for: sample(noon, count: 3)), to: url)
        try FileManager.default.setAttributes([.modificationDate: noon + 600], ofItemAtPath: url.path)
        await recorder.observe(sample(noon + 1800, count: 1))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [3])
        await recorder.observe(sample(noon + 2400, count: 1))
        #expect(try await recorder.recent(at: noon).records.map(\.total) == [1])
    }

    @Test func concurrentWritersPreserveOtherDays() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for day in 1...12 {
                let record = BaselineRecord(day: String(format: "2026-03-%02d", day), worktrees: 1, sessions: 0, stacks: 0)
                group.addTask { _ = try Baseline.save(record, to: url) }
            }
            try await group.waitForAll()
        }
        let result = try await Baseline.Recorder(directory: directory).recent(at: noon)
        #expect(result.records.count == 12)
    }
}
