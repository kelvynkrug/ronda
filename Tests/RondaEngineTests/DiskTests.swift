import Foundation
import Testing
@testable import RondaEngine

/// Tudo com ferramentas de mentira em pasta temporária: nada aqui chega ao Docker, ao Xcode ou ao npm de verdade.
struct DiskTests {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ronda-disco-" + UUID().uuidString)
    private let udid = "CB63DC3E-433F-4F45-82E6-2D0815FDDEE7"
    private var log: String { root.path + "/log" }
    private var calls: [String] { ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    private func tool(_ name: String, _ script: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent(name)
        try Data("#!/bin/sh\necho \"\(name) $*\" >> '\(log)'\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    private func devices(state: String = "Shutdown", used: String = "2026-12-01T10:00:00Z") -> String {
        #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4":[{"udid":"\#(udid)","name":"Duo","state":"\#(state)","dataPathSize":2147483648,"lastUsedAt":"\#(used)"},{"udid":"0EA39DC6-3FBF-4BC0-9186-D42DEDB0C0AC","name":"Novo","state":"Shutdown","dataPathSize":1000}]}}"#
    }

    private var shell: Shell { Shell(tools: Tools(searchPath: [root.path])) }
    private var usage: DiskUsage { DiskUsage(shell: shell, cacheURL: root.appendingPathComponent("disk.json")) }
    private var collector: DiskCollector { DiskCollector(shell: shell, usage: usage, xcrun: root.path + "/xcrun", home: root.path) }
    private func actions(_ processes: [ProcessSample] = []) -> DiskActions {
        DiskActions(shell: shell, xcrun: root.path + "/xcrun", home: root.path, processes: { processes })
    }
    private func clean() { try? FileManager.default.removeItem(at: root) }

    @Test func simulatorsComeWithVersionSizeAndLastUse() async throws {
        defer { clean() }
        try tool("xcrun", "echo '\(devices())'")
        let list = try #require(await collector.simulators())
        #expect(list.map(\.name) == ["Duo", "Novo"])
        #expect(list[0].version == "iOS 27.2, CB63" && list[0].bytes == 2_147_483_648)
        #expect(list[0].date == ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z") && list[1].date == nil)
        // Desligado depois de dias ligado: vale a data do registro, que é a mais nova.
        let device = root.appendingPathComponent("aparelho"), off = Date(timeIntervalSince1970: 1_798_000_000)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try Data().write(to: device.appendingPathComponent("device.plist"))
        try FileManager.default.setAttributes([.modificationDate: off], ofItemAtPath: device.path + "/device.plist")
        try tool("xcrun", "echo '\(devices().replacingOccurrences(of: #""name":"Duo""#, with: #""name":"Duo","dataPath":"\#(device.path)/data""#))'")
        #expect(await collector.simulators()?.first { $0.name == "Duo" }?.date == off)
        try tool("xcrun", "exit 72")
        #expect(await collector.simulators() == nil)
    }

    @Test func simulatorOnlyGoesOffUnchangedAndConfirmed() async throws {
        defer { clean() }
        try tool("xcrun", "echo '\(devices())'")
        let shown = try #require(await collector.simulators()?.first), question = try #require(shown.question)
        #expect(question.contains("Não dá para desfazer"))
        await #expect(throws: ActionError(question, needsConfirmation: true)) { try await actions().check(shown, accepted: nil) }
        try await actions().check(shown, accepted: question)
        try tool("xcrun", "echo '\(devices(state: "Booted"))'")
        await #expect(throws: ActionError.self) { try await actions().check(shown, accepted: question) }
        try tool("xcrun", "echo '\(devices(used: "2026-12-30T10:00:00Z"))'")
        await #expect(throws: ActionError.self) { try await actions().check(shown, accepted: question) }
        #expect(!calls.contains { $0.contains("delete") })
        try await actions().erase(shown)
        #expect(calls.last == "xcrun simctl delete \(udid)")
        await #expect(throws: ActionError.self) { try await actions().erase(DiskItem(kind: .simulator(udid: "all"), name: "x")) }
        #expect(calls.last == "xcrun simctl delete \(udid)")
    }

    private func image(_ id: String, _ repository: String, _ tag: String, day: Int, containers: String = "0") -> DiskCollector.ImageLine {
        DiskCollector.ImageLine(id: id, repository: repository, tag: tag, containers: containers, size: "2GB", uniqueSize: "227.7MB", createdAt: String(format: "2026-12-%02d 10:00:00 -0300 -03", day))
    }

    @Test func onlyOldImagesWithoutContainersAreLeftovers() {
        let (items, newest) = DiskCollector.leftovers([
            image("a", "x/postgres", "17.1", day: 1), image("b", "x/postgres", "17.2", day: 9), image("c", "x/postgres", "17.0", day: 1, containers: "1"),
            image("d", "minha", "check", day: 3),
            // A mesma imagem com dois nomes: num deles é a mais nova.
            image("e", "y/redis", "7", day: 2), image("e", "z/redis", "7", day: 2), image("f", "y/redis", "8", day: 5),
            image("g", "<none>", "<none>", day: 1),
            DiskCollector.ImageLine(id: "h", repository: "x/postgres", tag: "nix", containers: "0", size: "1GB", uniqueSize: "1GB", createdAt: "1970-01-01 00:00:01 +0000 UTC"),
        ])
        #expect(Set(items.map(\.id)) == ["disk|image|a", "disk|image|g"] && newest == 5)
        #expect(items.first { $0.name == "postgres" }?.kind == .image(id: "a", references: ["x/postgres:17.1"]))
        #expect(items.first?.bytes == 227_700_000)
        #expect(DiskCollector.bytes("1.15GB") == 1_150_000_000 && DiskCollector.bytes("N/A") == nil)
    }

    @Test func imageIsRemovedByNameAndNeverForced() async throws {
        defer { clean() }
        let item = DiskItem(kind: .image(id: "sha256:a", references: ["x/postgres:17.1", "x/postgres:velho"]), name: "postgres", version: "17.1"), question = item.question
        // A pergunta e o histórico dizem todos os nomes que o comando tira.
        #expect(question?.contains("x/postgres:17.1 e x/postgres:velho") == true && item.outcome.contains("x/postgres:17.1 e x/postgres:velho"))
        try tool("docker", "case \"$1\" in image) echo sha256:a;; ps) ;; esac")
        try await actions().check(item, accepted: question)
        try await actions().erase(item)
        #expect(calls.last == "docker image rm x/postgres:17.1 x/postgres:velho")
        try tool("docker", "case \"$1\" in image) echo sha256:a;; ps) echo banco;; esac")
        await #expect(throws: ActionError("há um container feito a partir dela: banco")) { try await actions().check(item, accepted: question) }
        try tool("docker", "echo sha256:outra")
        await #expect(throws: ActionError.self) { try await actions().check(item, accepted: question) }
        try tool("docker", "exit 1")
        await #expect(throws: ActionError.self) { try await actions().check(item, accepted: question) }
    }

    @Test func npmWaitsForInstallationsAndCleansOnlyTheMeasuredFolder() async throws {
        defer { clean() }
        let item = DiskItem(kind: .npmCache(path: root.path + "/.npm"), name: "Cache do npm")
        func process(_ arguments: [String]) -> ProcessSample { ProcessSample(pid: 10, parent: 1, path: "/node", arguments: arguments, cwd: nil, startedAt: .now, memoryBytes: 1) }
        for busy in [["npm install react"], ["/n/bin/node", "/n/bin/npm", "ci"], ["node", "/x/npm-cli.js", "--silent", "i"]] {
            await #expect(throws: ActionError.self) { try await actions([process(busy)]).check(item, accepted: item.question) }
        }
        try await actions([process(["npm run dev"]), process(["npm exec servidor-mcp"]), process(["node", "app.js", "install"])]).check(item, accepted: item.question)
        try tool("npm", "exit 0")
        try await actions().erase(item)
        #expect(calls.last == "npm cache clean --force --cache \(root.path)/.npm")
        try tool("npm", "exit 1")
        await #expect(throws: ActionError.self) { try await actions().erase(item) }
    }

    @Test func npmIsFoundInsideTheNewestNodeOfNvm() throws {
        defer { clean() }
        for version in ["v9.0.0", "v22.1.0"] {
            let folder = root.appendingPathComponent(".nvm/versions/node/\(version)/bin")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("npm"))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path + "/npm")
        }
        #expect(actions().npmPath() == root.path + "/.nvm/versions/node/v22.1.0/bin/npm")
    }

    @Test func trashAndRuntimesAreNeverErased() async {
        defer { clean() }
        for item in [DiskItem(kind: .trash(path: "/x"), name: "Lixeira"), DiskItem(kind: .runtime(id: "x"), name: "iOS")] {
            #expect(item.question == nil)
            await #expect(throws: ActionError.self) { try await actions().check(item, accepted: nil) }
            await #expect(throws: ActionError.self) { try await actions().erase(item) }
            guard case .launch? = Board.row(item, restorable: { 1 }, xcode: { "/Xcode.app" }, .now).action?.effect else { Issue.record("só abre o lugar"); continue }
        }
    }

    /// Uma leitura lenta, começada antes, não pode trazer de volta o que já saiu.
    @Test @MainActor func newerReadingWinsOverASlowOne() async throws {
        defer { clean() }
        func line(_ id: String, _ tag: String, _ day: Int) -> String { #"{"ID":"\#(id)","Repository":"x/pg","Tag":"\#(tag)","Containers":"0","Size":"2GB","UniqueSize":"1GB","CreatedAt":"2026-12-0\#(day) 10:00:00 -0300 -03"}"# }
        try tool("docker", "if [ -f '\(root.path)/ja' ]; then echo '[\(line("b", "2", 9))]'; else : > '\(root.path)/ja'; /bin/sleep 1; echo '[\(line("a", "1", 1)),\(line("b", "2", 9))]'; fi")
        let monitor = RondaMonitor(builder: SnapshotBuilder(shell: shell), defaults: try #require(UserDefaults(suiteName: root.lastPathComponent)), history: History(directory: root.appendingPathComponent("historico")))
        async let slow: Void = monitor.readDisk([.images])
        while !FileManager.default.fileExists(atPath: root.path + "/ja") { try await Task.sleep(for: .milliseconds(10)) }
        await monitor.readDisk([.images], fresh: true)
        #expect(monitor.disk[.images].isEmpty && !monitor.isReadingDisk)
        await slow
        #expect(monitor.disk[.images].isEmpty)
    }

    /// Do clique ao retorno, com um Docker de mentira que perde a imagem ao receber o `rm`.
    @Test @MainActor func clickAsksErasesAndTheRowLeavesWithTheResult() async throws {
        defer { clean() }
        let gone = root.path + "/apagada"
        let old = #"{"ID":"sha256:a","Repository":"x/pg","Tag":"1","Containers":"0","Size":"2GB","UniqueSize":"1GB","CreatedAt":"2026-12-01 10:00:00 -0300 -03"}"#
        let new = #"{"ID":"sha256:b","Repository":"x/pg","Tag":"2","Containers":"0","Size":"2GB","UniqueSize":"1GB","CreatedAt":"2026-12-09 10:00:00 -0300 -03"}"#
        try tool("docker", """
        case "$1 $2" in
        "system df") if [ -f '\(gone)' ]; then echo '[\(new)]'; else echo '[\(old),\(new)]'; fi;;
        "image inspect") echo sha256:a;;
        "image rm") : > '\(gone)';;
        esac
        """)
        let monitor = RondaMonitor(builder: SnapshotBuilder(shell: shell), defaults: try #require(UserDefaults(suiteName: root.lastPathComponent)), history: History(directory: root.appendingPathComponent("historico")))
        monitor.present(Snapshot(generatedAt: .now, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal), projects: [], repeatedCommands: [], orphans: [], warnings: []))
        await monitor.readDisk([.images])
        let id = try #require(monitor.diskRows(.images).first?.id)
        #expect(monitor.diskRows(.images).count == 1 && monitor.disk.newestImages == 1)

        monitor.act(on: id)
        #expect(monitor.activities[id]?.isQuestion == true && !calls.contains { $0.contains("image rm") })
        monitor.dismiss(id)
        #expect(monitor.activities[id] == nil && !calls.contains { $0.contains("image rm") })

        monitor.act(on: id)
        monitor.confirm(id)
        for _ in 0..<100 where monitor.disk.newestImages != 1 || monitor.history?.first?.state != .done { try await Task.sleep(for: .milliseconds(50)) }
        while monitor.isReadingDisk { try await Task.sleep(for: .milliseconds(20)) }
        #expect(calls.filter { $0.contains("image rm") } == ["docker image rm x/pg:1"])
        let entry = try #require(monitor.history?.first)
        #expect(entry.title == "pg · 1" && entry.undo == .none && entry.detail.hasPrefix("Imagem apagada"))
        guard case .done(_, undo: nil)? = monitor.activities[id] else { Issue.record("sem retorno na linha"); return }
        #expect(monitor.diskRows(.images).map(\.id) == [id])
        monitor.dismiss(id)
        #expect(monitor.diskRows(.images).isEmpty)
    }
}
