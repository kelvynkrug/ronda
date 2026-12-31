import Foundation
import Testing
@testable import RondaEngine

struct InteriorSimulatorTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let container = "/Devices/A/data/Containers/Bundle/Application/01234567-89AB-CDEF-0123-456789ABCDEF"

    private func process(_ pid: Int32, _ parent: Int32, _ path: String) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: path, arguments: [path, "--senha=segredo"], cwd: nil, startedAt: start, memoryBytes: 100)
    }

    private var simulator: BackgroundItem {
        BackgroundItem(kind: .simulator(udid: "A"), name: "iPhone", path: "/sbin/launchd_sim",
                       roots: [.init(pid: 10, startedAt: start)], processCount: 1, memoryBytes: 100, startedAt: start)
    }

    private func items(_ processes: [ProcessSample]) -> [ProcessItem] {
        let tree = ProcessTree([process(10, 1, simulator.path)] + processes)
        return Interior(tree, sessions: [], running: [], shares: [12: 2, 13: 3], own: 9999, parent: { _ in nil }).items(ofSimulator: simulator)
    }

    @Test func groupsOnlyAppsInThisSimulator() throws {
        let rows = items([
            process(11, 10, "/usr/libexec/service"),
            process(12, 11, "\(container)/Loja.app/LojaDev"),
            process(13, 12, "\(container)/Loja.app/Helper"),
            process(14, 13, "/usr/bin/tool"),
            process(15, 10, "\(container)2/Mapa.app/Mapa"),
            process(16, 1, "\(container)/Outro.app/Outro"),
        ])
        #expect(rows.map(\.name).sorted() == ["Loja", "Mapa"])
        let loja = try #require(rows.first { $0.pid == 12 })
        #expect(loja.owner == Board.rowId(simulator))
        #expect(loja.root == 10)
        #expect(loja.pids.sorted() == [12, 13, 14])
        #expect(loja.memoryBytes == 300)
        #expect(loja.cpuPercent == 5)
        let question = try #require(loja.question)
        #expect(question.contains("simulador") && question.contains("teste"))
        #expect(![loja.name, loja.note, question].joined().contains("segredo"))
    }

    @Test func openingTheSimulatorListsItsApps() {
        let tree = ProcessTree([process(10, 1, simulator.path), process(11, 10, "\(container)/Loja.app/Loja")])
        var apps = AppCollector.Result()
        apps.background.items = [simulator]
        let read = Interior(tree, sessions: [], running: [], own: 9999, parent: { _ in nil }).read(apps, orphans: [])
        #expect(read[Board.rowId(simulator)]?.map(\.name) == ["Loja"])
    }

    @Test func systemAndExtensionsDoNotBecomeApps() {
        #expect(items([
            process(11, 10, "/Applications/Safari.app/Safari"),
            process(12, 10, "\(container)/Loja.app/PlugIns/Widget.appex/Widget"),
            process(13, 10, "/usr/libexec/backboardd"),
        ]).isEmpty)
    }
}
