import Foundation
import Testing
@testable import RondaEngine

struct GrowthTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let mb: UInt64 = 1_048_576

    private func snapshot(_ minute: Double, _ megabytes: UInt64) -> Snapshot {
        let session = AgentSession(pid: 1, agent: .claude, cwd: "/p", startedAt: start, memoryBytes: megabytes * mb, processCount: 1)
        return Snapshot(
            generatedAt: start + minute * 60, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal),
            projects: [Project(name: "p", path: "/p", sessions: [session], stacks: [], worktrees: [])], repeatedCommands: [], orphans: [], warnings: []
        )
    }

    /// Uma leitura por minuto, como com o popover fechado.
    private func follow(_ sizes: [(minutes: ClosedRange<Int>, megabytes: (Int) -> UInt64)]) -> Snapshot {
        var tracker = GrowthTracker(), last = snapshot(0, 0)
        for (minutes, megabytes) in sizes {
            for minute in minutes {
                last = snapshot(Double(minute), megabytes(minute))
                tracker.update(&last)
            }
        }
        return last
    }

    private func growth(_ snapshot: Snapshot) -> Growth? { snapshot.projects[0].sessions[0].growth }

    @Test func slowLeakIsPointedOutWithItsSize() throws {
        let last = follow([(10...30, { _ in 200 }), (31...150, { 200 + UInt64($0 - 30) * 10 })])
        let found = try #require(growth(last))
        // O menor valor dos últimos minutos, e não o do instante.
        #expect(found.bytes == 1160 * mb && found.since == start + 30 * 60)
        let row = try #require(Board(last).groups.first?.rows.first)
        #expect(row.isGrowing && row.needsAttention && row.detail.hasPrefix("cresceu 1,1 GB em 2 h · "))
        #expect(Board(last).groups.first?.notice?.text == "1 para olhar")
    }

    @Test func peakAndStartupDoNotCount() {
        #expect(growth(follow([(10...30, { _ in 200 }), (31...33, { _ in 2000 })])) == nil)
        #expect(growth(follow([(0...9, { UInt64($0) * 200 }), (10...60, { _ in 1800 })])) == nil)
        #expect(growth(follow([(10...30, { _ in 200 }), (31...60, { _ in 2000 }), (61...62, { _ in 250 })])) == nil)
    }

    /// Com o Mac dormindo não há leituras, e a primeira depois pode ser um pico.
    @Test func firstReadingAfterSleepIsNotGrowth() {
        #expect(growth(follow([(10...30, { _ in 400 }), (90...92, { _ in 2000 })])) == nil)
        #expect(growth(follow([(10...30, { _ in 400 }), (90...100, { _ in 2000 })])) != nil)
    }

    @Test func backgroundProgramCountsAndASecondCopyDoesNot() throws {
        func run(_ bytes: @escaping (Int) -> UInt64, _ roots: @escaping (Int) -> [Int32]) -> Snapshot {
            var tracker = GrowthTracker(), last = snapshot(0, 0)
            for minute in 10...60 {
                last = snapshot(Double(minute), 200)
                last.background = Background(items: [BackgroundItem(
                    kind: .program, name: "worker", path: "/x/worker", roots: roots(minute).map { .init(pid: $0, startedAt: start) },
                    processCount: 1, memoryBytes: bytes(minute) * mb, startedAt: start
                )])
                tracker.update(&last)
            }
            return last
        }
        let growing = run({ $0 > 30 ? 1400 : 600 }, { _ in [8] })
        let machine = try #require(Board(growing).groups.last)
        #expect(machine.notice?.text == "1 para olhar" && machine.rows.first?.detail.hasPrefix("1 crescendo") == true)
        #expect(run({ $0 > 30 ? 1200 : 600 }, { $0 > 30 ? [8, 9] : [8] }).background.items[0].growth == nil)
    }

    @Test func smallOrOldGrowthIsQuiet() {
        #expect(growth(follow([(10...30, { _ in 200 }), (31...60, { _ in 600 })])) == nil)
        // Grande em número, pequeno perto do que ele já era.
        #expect(growth(follow([(10...30, { _ in 4000 }), (31...60, { _ in 4700 })])) == nil)
        // Estável há mais que a janela, o tamanho novo passa a ser o normal dele.
        #expect(growth(follow([(10...30, { _ in 200 }), (31...400, { _ in 2000 })])) == nil)
    }

    @Test func anotherProcessStartsFromZero() {
        var tracker = GrowthTracker()
        for minute in 10...30 { var data = snapshot(Double(minute), 200); tracker.update(&data) }
        for minute in 31...50 {
            var data = snapshot(Double(minute), 2000)
            data.projects[0].sessions[0].pid = 2
            tracker.update(&data)
            #expect(growth(data) == nil)
        }
    }
}
