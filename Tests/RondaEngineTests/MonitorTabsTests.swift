#if DEBUG
import Foundation
import Testing
@testable import RondaEngine

@MainActor
struct MonitorTabsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let tab = BrowserTab(id: "7", title: "Extrato reservado", site: "banco.example")
    private var calls: URL { root.appendingPathComponent("calls") }

    private func open(_ permission: BrowserTabs.Permission) throws -> (RondaMonitor, Snapshot, String) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("osascript")
        let body = """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        echo x >> calls
        if [ -f closed ]; then
            echo '{"tabs":[],"hidden":1}'
        elif [ "$#" -eq 6 ]; then
            touch closed
            echo ok
        else
            echo '{"tabs":[{"id":"7","title":"Extrato reservado","url":"https://banco.example"}],"hidden":0}'
        fi
        """
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let monitor = RondaMonitor(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)), history: History(directory: root))
        monitor.useSampleTabs(script.path) { _ in permission }
        let app = MachineApp(pid: 123, name: "Chrome", path: "/Applications/Chrome.app", bundleId: "com.google.Chrome",
                             startedAt: Date(), memoryBytes: 500 << 20, processCount: 2, canQuit: true)
        var snapshot = Snapshot(generatedAt: Date(), memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal),
                                projects: [], repeatedCommands: [], orphans: [], warnings: [], apps: [app])
        snapshot.inside[Board.rowId(app)] = [ProcessItem(
            pid: 124, startedAt: Date(), path: "/Chrome/Helper", name: "Página", note: "", memoryBytes: 100,
            pids: [124], owner: Board.rowId(app), root: app.pid, fate: .ends("Encerrar?"), isPage: true
        )]
        monitor.present(snapshot)
        let rows = try #require(monitor.board).groups.flatMap { $0.rows + $0.quiet }
        let row = try #require(rows.first { $0.id == Board.rowId(app) })
        try #require(row.opens)
        monitor.toggle(row)
        return (monitor, snapshot, row.id)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    /// O estado das linhas abertas mora num objeto próprio, e a tela só redesenha se ele também avisar.
    @Test func screenIsWarnedOfOpenRows() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (monitor, _, id) = try open(.granted)
        #expect(try await warns({ _ = monitor.tabs[id] }) { try await waitFor { if case .ready = monitor.tabs[id]?.state { true } else { false } } })
        let row = try #require(monitor.row(id))
        #expect(await warns({ _ = monitor.isOpen(row) }) { monitor.toggle(row) })
    }

    @Test func listsOnlyAfterUnlock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (monitor, _, id) = try open(.unasked)
        try await waitFor { monitor.tabs[id]?.state == .locked }
        #expect(!FileManager.default.fileExists(atPath: calls.path))
        monitor.unlockTabs(id)
        try await waitFor { monitor.tabs[id]?.state == .ready(BrowserListing(tabs: [tab], hidden: 0)) }
    }

    @Test func deniedExplainsPermission() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (monitor, _, id) = try open(.denied)
        try await waitFor { monitor.tabs[id]?.state == .failed(BrowserTabs.deniedText) }
        #expect(!FileManager.default.fileExists(atPath: calls.path))
    }

    @Test func closingKeepsFeedbackAndOmitsTitleFromHistory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (monitor, snapshot, id) = try open(.granted)
        try await waitFor { monitor.tabs[id]?.state == .ready(BrowserListing(tabs: [tab], hidden: 0)) }
        let key = RondaMonitor.tabRow(tab, id)
        monitor.close(tab, in: id)
        try await waitFor { monitor.activities[key]?.isBusy == false && monitor.history?.count == 1 }
        guard case .done = monitor.activities[key] else {
            Issue.record("Falha ao fechar a aba: \(String(describing: monitor.activities[key]))")
            return
        }
        #expect(monitor.history?.map(\.title) == ["Aba do navegador"])
        let saved = try String(contentsOf: root.appendingPathComponent("historico.json"), encoding: .utf8)
        #expect(!saved.contains(tab.title) && !saved.contains(tab.site))

        // A contagem de abas anônimas muda para confirmar que chegou uma nova leitura.
        try await Task.sleep(for: .milliseconds(4100))
        monitor.present(snapshot)
        try await waitFor { monitor.tabs[id]?.state == .ready(BrowserListing(tabs: [tab], hidden: 1)) }
        monitor.dismiss(key)
        try await Task.sleep(for: .milliseconds(4100))
        monitor.present(snapshot)
        try await waitFor { monitor.tabs[id]?.state == .ready(BrowserListing(tabs: [], hidden: 1)) }
    }
}
#endif
