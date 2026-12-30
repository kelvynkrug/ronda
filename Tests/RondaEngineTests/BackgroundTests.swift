import Foundation
import Testing
@testable import RondaEngine

@Suite struct BackgroundTests {
    private let id = "12345678-1234-1234-1234-123456789ABC"

    private func process(_ pid: Int32, _ path: String, _ parent: Int32 = 1, args: [String] = []) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: path, arguments: [path] + args, cwd: nil, startedAt: Date(timeIntervalSince1970: Double(pid)), memoryBytes: 10)
    }

    private func collect(_ samples: [ProcessSample], excluding: Set<Int32> = []) -> Background {
        AppCollector.collect(processes: samples, excluded: excluding, sessions: [], running: [], shares: [10: 5, 11: 7], own: 99, responsible: { $0 }).background
    }

    private func actions(_ samples: [ProcessSample]) -> BackgroundActions {
        BackgroundActions(shell: Shell(), processes: { samples }, sessions: { _ in [] }, apps: { [] }, own: 99, patience: 2, restartWindow: 0, xcrun: "/nao-existe")
    }

    @Test func groupsRootsAndCountsChildrenOnce() throws {
        let bg = collect([process(10, "/x/a"), process(11, "/x/b", 10), process(12, "/x/a"), process(13, "/y/a")])
        let first = try #require(bg.items.first)
        #expect(first.roots.map(\.pid) == [10, 12] && first.processCount == 3 && first.memoryBytes == 30)
        #expect(first.startedAt == Date(timeIntervalSince1970: 10) && first.cpuPercent == 12)
        #expect(bg.items.count == 2 && bg.memoryBytes == 40 && bg.processCount == 4 && bg.cpuPercent == 12 && bg.items.last?.cpuPercent == nil)
    }

    @Test func systemAndOwnStayAside() {
        let paths = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/", "/Library/Apple/", "/Library/Developer/PrivateFrameworks/"]
        let bg = collect(paths.enumerated().map { process(Int32($0.offset + 10), $0.element + "helper") } + [process(99, "/x/Ronda"), process(100, "/x/child", 99)])
        #expect(bg.items.isEmpty && bg.asideBytes == 90 && bg.memoryBytes == 0 && bg.cpuPercent == nil)
    }

    @Test func nestedShellsStayAside() {
        let bg = collect([process(10, "/usr/bin/login"), process(11, "/bin/zsh", 10), process(12, "/x/node", 11, args: ["/x/bin/is"]), process(13, "/bin/bash")])
        #expect(bg.items.isEmpty && bg.asideBytes == 40)
    }

    @Test func protectsHostsOfAppsSessionsAndRonda() {
        let samples = [process(10, "/x/host"), process(11, "/x/session", 10), process(12, "/x/helper"), process(99, "/x/Ronda", 12),
                       process(13, "/x/launcher"), process(14, "/x/Test.app/Contents/MacOS/Test", 13)]
        let app = RunningApp(pid: 14, name: "Test", path: "/x/Test.app", isRegular: true)
        let bg = AppCollector.collect(processes: samples, excluded: [11], sessions: [], running: [app], own: 99, responsible: { $0 }).background
        #expect(bg.items.isEmpty && bg.asideBytes == 40)
    }

    @Test(arguments: [false, true])
    func protectsTerminalHostAcrossMissingLogin(withSession: Bool) throws {
        let host = process(20, "/x/host"), shown = try #require(collect([host]).items.first)
        let samples = [host, process(30, "/bin/zsh", 25), process(31, "/bin/bash", 25)] + (withSession ? [process(32, "/x/codex", 30)] : [])
        let owned: Set<Int32> = withSession ? [32] : []
        var queries = [Int32]()
        let bg = AppCollector.collect(processes: samples, excluded: owned, sessions: [], running: [], own: 99, responsible: { $0 }, parent: { pid in
            queries.append(pid)
            return pid == 25 ? 20 : nil
        }).background
        #expect(queries == [25] && bg.items.isEmpty && bg.asideBytes == 30)
        var runner = actions(samples)
        runner.parent = { $0 == 25 ? 20 : nil }
        runner.sessions = { _ in owned }
        #expect(throws: ActionError("o programa mudou, confira de novo")) { try runner.check(shown, accepted: shown.endingWarning) }
    }

    @Test func smallAppProtectsItsLauncher() {
        let samples = [process(10, "/x/launcher"), process(12, "/x/Menu.app/Contents/MacOS/Menu", 11)]
        let app = RunningApp(pid: 12, name: "Menu", path: "/x/Menu.app", isRegular: false)
        let bg = AppCollector.collect(processes: samples, excluded: [], sessions: [], running: [app], own: 99, responsible: { $0 }, parent: { $0 == 11 ? 10 : nil }).background
        #expect(bg.items.map(\.name) == ["Menu"] && bg.asideBytes == 10)
    }

    @Test func terminalProtectsDirectParentAndCyclesStop() {
        let samples = [process(10, "/x/host"), process(11, "/bin/zsh", 10), process(12, "/bin/bash", 13)]
        var queries = [Int32]()
        let bg = BackgroundCollector.collect(samples, tree: ProcessTree(samples), own: 99, shares: [:], parent: { queries.append($0); return 13 })
        #expect(queries == [13] && bg.items.isEmpty)
    }

    @Test func scriptsAreIndependent() throws {
        let bot = process(10, "/x/node", args: ["/a/bot.js", "--token", "abc"])
        let shop = process(11, "/x/node", args: ["/b/loja.js"])
        let bg = collect([bot, shop])
        #expect(Set(bg.items.map(\.name)) == ["bot", "loja"] && Set(bg.items.map(\.key)).count == 2)
        let item = try #require(bg.items.first { $0.name == "bot" })
        #expect(!item.key.contains("abc") && item.key == BackgroundCollector.key(process(12, "/x/node", args: ["/a/bot.js"])))
        #expect(try actions([bot, shop]).check(item, accepted: item.endingWarning).roots.map(\.pid) == [10])
        let changed = process(10, "/x/node", args: ["/b/loja.js"])
        #expect(throws: ActionError.self) { try actions([changed]).check(item, accepted: item.endingWarning) }
    }

    /// Caso real de 30/12/2026: três daemons do mesmo programa, um por projeto.
    @Test func sameProgramInAnotherFolderIsAnotherItem() throws {
        var one = process(10, "/x/ponte"), two = process(11, "/x/ponte")
        (one.cwd, two.cwd) = ("/casa/pessoal", "/casa/loja")
        let bg = collect([one, two]), item = try #require(bg.items.first { $0.folder == "/casa/loja" })
        #expect(bg.items.count == 2 && Set(bg.items.map(\.key)).count == 2 && item.endingWarning.hasPrefix("Encerra 1 processo em loja,"))
        #expect(try actions([one, two]).check(item, accepted: item.endingWarning).roots.map(\.pid) == [11])
    }

    @Test func whatIsOpenInATerminalOrByAnAppStaysAside() {
        let samples = [process(20, "/bin/zsh", 19), process(21, "/x/nvim", 20), process(22, "/bin/sh", 20, args: ["-c", "x"]), process(23, "/x/node", 22),
                       process(30, "/x/session"), process(31, "/x/helper", 30), process(32, "/x/neto", 31), process(40, "/bin/sh", args: ["/x/servico.sh"]), process(41, "/x/servico", 40)]
        #expect(collect(samples, excluding: [30]).items.map(\.name) == ["servico"])
    }

    @Test func missingPathsWithSpacesStayAside() {
        let bg = collect([process(10, "/gone/Application Support/a"), process(11, "/gone/Application Support/b")])
        #expect(bg.items.isEmpty && bg.asideBytes == 20)
    }

    @Test func safeNames() {
        let bg = collect([process(10, "helper --token /private/segredo"), process(11, "/x/node", args: ["/x/auxiliar.js", "--token", "segredo"])])
        #expect(Set(bg.items.map(\.name)) == ["auxiliar"] && bg.asideBytes == 10)
        #expect(!bg.items.contains { $0.path.contains("segredo") })
    }

    private var simulator: [ProcessSample] {
        [process(10, "/Library/Developer/PrivateFrameworks/launchd_sim", args: ["/x/CoreSimulator/Devices/\(id)/data"]),
         process(11, "/System/Library/daemon", 10), process(12, "/x/Camera.app/Contents/MacOS/Camera", 11)]
    }

    @Test func simulatorOwnsItsApps() throws {
        let camera = RunningApp(pid: 12, name: "Camera", path: "/x/Camera.app", isRegular: true)
        let result = AppCollector.collect(processes: simulator, excluded: [], sessions: [], running: [camera], responsible: { $0 })
        let item = try #require(result.background.items.first)
        #expect(result.apps.isEmpty && item.kind == .simulator(udid: id) && item.processCount == 3 && item.memoryBytes == 30)
        #expect(item.name == "Simulador" && item.endingWarning == "Fecha os apps e os testes abertos nele. Desligar mesmo assim?")
        let invalid = collect([process(10, "/x/launchd_sim", args: ["CoreSimulator/Devices/bad/"]), process(11, "/x/child", 10)])
        #expect(invalid.items.isEmpty && invalid.asideBytes == 20)
    }

    @Test func rechecksIdentityCountAndSessions() throws {
        let a = process(10, "/x/program"), b = process(11, "/x/program")
        let shown = try #require(collect([a, b]).items.first)
        let warning = "Encerra 2 processos, e o que depende deles para de funcionar. Encerrar mesmo assim?"
        #expect(throws: ActionError(warning, needsConfirmation: true)) { try actions([a, b]).check(shown, accepted: nil) }
        var reused = a
        reused.startedAt = Date()
        #expect(throws: ActionError("já foi encerrado")) { try actions([reused]).check(shown, accepted: warning) }
        let single = "Encerra 1 processo, e o que depende dele para de funcionar. Encerrar mesmo assim?"
        #expect(throws: ActionError(single, needsConfirmation: true)) { try actions([reused, b]).check(shown, accepted: warning) }
        #expect(try actions([reused, b]).check(shown, accepted: single).roots.map(\.pid) == [11])
        var guarded = actions([a, process(20, "/x/codex", 10)])
        guarded.sessions = { _ in [20] }
        #expect(throws: ActionError("há uma sessão aberta nele")) { try guarded.check(shown, accepted: warning) }
    }

    @Test func fakeSimulatorCommands() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake")
        try Data("#!/bin/sh\necho \"$@\" >> \"$0.log\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var runner = actions(simulator)
        runner.xcrun = script.path
        let item = try #require(collect(simulator).items.first)
        try await runner.end(item)
        try await runner.boot(id)
        await #expect(throws: ActionError.self) { try await runner.boot("booted") }
        #expect(try String(contentsOfFile: script.path + ".log", encoding: .utf8) == "simctl shutdown \(id)\nsimctl boot \(id)\n")
    }

    @Test(arguments: [false, true])
    func endsOnlyOwnSleep(restarted: Bool) async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        var p = process(child.processIdentifier, "/bin/sleep")
        p.startedAt = try #require(ProcessCollector.startDate(of: p.pid))
        let item = try #require(collect([p]).items.first)
        var runner = actions([p])
        let checked = try runner.check(item, accepted: item.endingWarning)
        if restarted {
            let original = p, other = process(777, "/bin/sleep")
            runner.processes = { ProcessCollector.startDate(of: original.pid) == original.startedAt ? [original] : [other] }
            await #expect(throws: ActionError("ele fechou, mas o macOS o abriu de novo: é um serviço que ele mantém no ar")) { try await runner.end(checked) }
        } else { try await runner.end(checked) }
        child.waitUntilExit()
        #expect(child.terminationStatus == SIGTERM)
    }

    /// App recebe o pedido de sair do macOS, que o deixa salvar. O sinal fica para o que não é app.
    @Test func appIsAskedToQuitInsteadOfSignaled() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        var p = process(child.processIdentifier, "/bin/sleep")
        p.startedAt = try #require(ProcessCollector.startDate(of: p.pid))
        let item = try #require(collect([p]).items.first), pid = p.pid
        var runner = actions([p])
        runner.patience = 0.3
        runner.apps = { [RunningApp(pid: pid, name: "Barra", path: "/bin/sleep", isRegular: false)] }
        runner.askToQuit = { _ in false }
        await #expect(throws: NothingChanged(message: "ele não aceitou fechar")) { try await runner.end(item) }
        #expect(child.isRunning)
        runner.askToQuit = { kill($0, SIGINT) == 0 }
        try await runner.end(item)
        child.waitUntilExit()
        #expect(child.terminationStatus == SIGINT)
    }

    @Test(arguments: [false, true])
    func refusalAndPartialExit(partial: Bool) async throws {
        let stubborn = Process(), normal = Process(), ready = Pipe()
        stubborn.executableURL = URL(fileURLWithPath: "/bin/sh")
        stubborn.arguments = ["-c", "trap '' TERM; echo ok; exec /bin/sleep 2"]
        stubborn.standardOutput = ready
        try stubborn.run()
        defer { stubborn.waitUntilExit() }
        _ = ready.fileHandleForReading.availableData
        func sample(_ child: Process) throws -> ProcessSample {
            var p = process(child.processIdentifier, "/bin/sleep")
            p.startedAt = try #require(ProcessCollector.startDate(of: p.pid))
            return p
        }
        var samples = [try sample(stubborn)]
        if partial {
            normal.executableURL = URL(fileURLWithPath: "/bin/sleep")
            normal.arguments = ["2"]
            try normal.run()
            samples.append(try sample(normal))
        }
        let item = try #require(collect(samples).items.first)
        var runner = actions(samples)
        runner.patience = 0.4
        if partial {
            await #expect(throws: ActionError("só parte dos processos encerrou")) { try await runner.end(item) }
        } else {
            await #expect(throws: ActionError("ele ainda não fechou, mas recebeu o pedido e pode fechar daqui a pouco")) { try await runner.end(item) }
        }
        #expect(stubborn.isRunning)
    }
}
