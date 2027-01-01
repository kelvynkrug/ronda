import Foundation
import Testing
@testable import RondaEngine

/// O que muda quando o pedido vem do celular.
@Suite struct OriginTests {
    private func process(_ pid: Int32, _ path: String, _ parent: Int32 = 1) -> ProcessSample {
        ProcessSample(pid: pid, parent: parent, path: path, arguments: [], cwd: nil, startedAt: Date(timeIntervalSince1970: Double(pid)), memoryBytes: 1)
    }

    private func item(_ pid: Int32) -> ProcessItem {
        ProcessItem(pid: pid, startedAt: .distantPast, path: "/x", name: "x", note: "", memoryBytes: 1, pids: [pid], owner: "o", root: pid, fate: .ends("Encerrar?"))
    }

    private func targets(_ pid: Int32) throws -> [ActionTarget] {
        let app = MachineApp(pid: pid, name: "x", path: "/x.app", startedAt: .distantPast, memoryBytes: 1, processCount: 1, canQuit: true)
        let sample = process(pid, "/opt/x")
        let background = try #require(AppCollector.collect(processes: [sample], excluded: [], sessions: [], running: [], own: 1, responsible: { $0 }).background.items.first)
        return [
            .app(app), .restartDocker(app), .background(background), .process(item(pid)), .copies("x", [item(999), item(pid)]),
            .session(AgentSession(pid: pid, agent: .claude, startedAt: .distantPast, memoryBytes: 1, processCount: 1)),
        ]
    }

    /// O mesmo processo aparece em vários lugares, e nenhum deles pode derrubar o acesso.
    @Test(arguments: [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/Library/SystemExtensions/ABC/io.tailscale.ipn.macsys.network-extension.systemextension/Contents/MacOS/x",
        "/opt/homebrew/bin/tailscaled", "/Applications/Ronda.app/Contents/MacOS/Ronda", "/tmp/esta",
    ]) func phoneCannotCutItsOwnAccess(path: String) async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var actions = Actions(history: History(directory: folder))
        // O protegido é filho do que se pede para encerrar.
        let samples = [process(40, "/opt/launcher"), process(41, path, 40)]
        actions.processes = ProcessActions(processes: { samples }, own: path == "/tmp/esta" ? 41 : 7)
        for target in try targets(40) + targets(41) {
            try actions.refuseCuttingAccess(target)
            var remote = actions
            remote.origin = .phone
            #expect(throws: ActionError.self) { try remote.refuseCuttingAccess(target) }
            await #expect(throws: ActionError.self) { try await remote.perform(target, accepted: nil) { _ in } }
        }
        // Recusado antes de tudo: nem o registro foi aberto.
        #expect(try await actions.history.entries().isEmpty)
        for target in try targets(42) {
            var remote = actions
            remote.origin = .phone
            try remote.refuseCuttingAccess(target)
        }
    }

    @MainActor private func monitor(_ docker: FakeDocker, temporary: Bool = false) async throws -> (RondaMonitor, String) {
        let monitor = RondaMonitor(
            builder: SnapshotBuilder(roots: [docker.folder.path + "/nada"], shell: docker.actions.shell), defaults: try testDefaults(),
            history: History(directory: docker.folder.appendingPathComponent("dados"))
        )
        let stacks = try #require(await DockerCollector.collect(shell: docker.actions.shell)), memory = SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal)
        monitor.present(Snapshot(generatedAt: .distantFuture, memory: memory, projects: [Project(name: "p", path: "/p", sessions: [], stacks: stacks, worktrees: [])], repeatedCommands: [], orphans: [], warnings: []))
        return (monitor, try #require(monitor.phoneBoard()?.items.first).id)
    }

    @MainActor private func settled(_ monitor: RondaMonitor, _ id: String) async throws -> RondaMonitor.Activity? {
        for _ in 0..<100 where monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
        return monitor.activities[id]
    }

    /// Sem risco, um toque basta, desde que o botão ainda seja o que estava na tela do celular.
    @Test @MainActor func fullButtonActsOnlyWhenItIsStillTheOneSeen() async throws {
        let docker = try FakeDocker(["c1"])
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let (monitor, id) = try await monitor(docker)
        #expect(monitor.phoneBoard()?.items.first?.section == .safe)
        for seen in [nil, "Encerrar"] {
            monitor.act(on: id, from: .phone, seen: seen)
            #expect(monitor.activities[id] == .confirming("Parar padaria?") && docker.up == ["c1"])
            monitor.dismiss(id)
        }
        let before = monitor.phoneBoard()
        monitor.act(on: id, from: .phone, seen: "Parar")
        guard case .done(_, let entry?) = try await settled(monitor, id) else { Issue.record("não terminou"); return }
        #expect(docker.up.isEmpty && entry.isRemote == true)
        // Parada, ela fica no lugar com o retorno, sem contar no que ainda dá para soltar.
        let after = try #require(monitor.phoneBoard(after: before))
        #expect(after.items.map(\.isLeaving) == [true] && after.bytes(in: .safe) == 0)
        monitor.undo(entry, on: id)
        #expect(try await settled(monitor, id) == .done("No ar de novo", undo: nil))
        #expect(docker.up == ["c1"])
    }

    @Test @MainActor func onlyTheQuestionOnThePhoneCanBeConfirmed() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let (monitor, id) = try await monitor(docker)
        // A do popover não vale para o celular.
        monitor.act(on: id)
        #expect(monitor.activities[id]?.isQuestion == true && monitor.phoneQuestion(on: id) == nil)
        monitor.act(on: id, from: .phone, seen: "Parar")
        let old = try #require(monitor.phoneQuestion(on: id))
        monitor.act(on: id, from: .phone)
        let current = try #require(monitor.phoneQuestion(on: id))
        #expect(!monitor.confirm(id, number: old) && docker.up == ["c1", "c2"])
        #expect(monitor.confirm(id, number: current) && !monitor.confirm(id, number: current))
        guard case .done(_, let entry?) = try await settled(monitor, id) else { Issue.record("não terminou"); return }
        #expect(docker.up.isEmpty && entry.isRemote == true && entry.undo == .startStack(containers: ["c1"]))
    }

    /// Apagar a pasta de onde a Ronda roda a derrubaria, e pelo celular não há como abri-la de novo.
    @Test func phoneCannotTrashTheFolderRondaRunsFrom() throws {
        var remote = Actions(history: History(directory: try scratch()))
        remote.origin = .phone
        func worktree(_ path: String) -> Worktree { Worktree(path: path, repository: "/p", branch: "b", head: "abc", state: .dead, looseFiles: 0, ignoredFiles: [], processesInside: 0, diskBytes: 1) }
        let own = worktree((Bundle.main.bundlePath as NSString).deletingLastPathComponent), other = worktree("/outra/pasta")
        for target in [ActionTarget.worktree(own), .folder(own)] { #expect(throws: ActionError.self) { try remote.refuseCuttingAccess(target) } }
        for target in [ActionTarget.worktree(other), .folder(other)] { try remote.refuseCuttingAccess(target) }
    }

    /// A pergunta aberta numa tela não congela a ordem da outra.
    @Test @MainActor func questionHoldsOnlyItsOwnList() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let (monitor, id) = try await monitor(docker)
        monitor.act(on: id, from: .phone)
        #expect(monitor.isHolding(on: .phone) && !monitor.isHolding(on: .mac))
        monitor.act(on: id)
        #expect(!monitor.isHolding(on: .phone) && monitor.isHolding(on: .mac))
    }

    /// Fechar o popover, que avisa mais de uma vez, não tira a pergunta do celular. E vice-versa.
    @Test @MainActor func eachScreenTakesOnlyItsOwnQuestions() async throws {
        let docker = try FakeDocker(["c1", "c2"], temporary: "c2")
        defer { try? FileManager.default.removeItem(at: docker.folder) }
        let (monitor, id) = try await monitor(docker)
        monitor.setOpen(true)
        monitor.setOpen(true, on: .phone)
        monitor.act(on: id, from: .phone)
        monitor.setOpen(false)
        monitor.setOpen(false)
        #expect(monitor.phoneQuestion(on: id) != nil)
        monitor.setOpen(false, on: .phone)
        #expect(monitor.activities.isEmpty)
        monitor.setOpen(true)
        monitor.setOpen(true, on: .phone)
        monitor.act(on: id)
        monitor.setOpen(false, on: .phone)
        #expect(monitor.activities[id]?.isQuestion == true)
        monitor.setOpen(false)
        #expect(monitor.activities.isEmpty)
    }

    /// A conferência do celular não muda o quadro do Mac, e mesmo assim o celular precisa saber.
    @Test @MainActor func phoneIsWarnedOfItsOwnBatchAndQuestion() async throws {
        let monitor = RondaMonitor(builder: SnapshotBuilder(roots: ["/nao-existe"], shell: Shell(tools: Tools(searchPath: []))), defaults: try testDefaults())
        monitor.present(SampleMac.snapshot())
        func batch() -> Batch? { monitor.phoneList(Arrangement())?.batch(Batch.sweepId) }
        #expect(await warns({ _ = batch() }) { monitor.start(batch()!, from: .phone) })
        let step = try #require(batch()?.steps.first)
        #expect(await warns({ _ = batch() }) { monitor.toggle(step, in: batch()!) })
        #expect(batch()?.steps.first?.isIncluded == false && monitor.board?.sweep?.phase == .ready)
        let row = "stack|padaria"
        monitor.act(on: row, from: .phone)
        #expect(await warns({ _ = monitor.phoneQuestion(on: row) }) { monitor.act(on: row, from: .phone) })
    }

    @Test @MainActor func appsAskAndTailscaleExplains() throws {
        let monitor = RondaMonitor(builder: SnapshotBuilder(roots: ["/nao-existe"], shell: Shell(tools: Tools(searchPath: []))), defaults: try testDefaults())
        func app(_ pid: Int32, _ name: String, _ bundle: String) -> MachineApp {
            MachineApp(pid: pid, name: name, path: "/Applications/\(name).app", bundleId: bundle, startedAt: .distantPast, memoryBytes: 1, processCount: 1, canQuit: true)
        }
        var snapshot = Snapshot(generatedAt: .distantFuture, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal), projects: [], repeatedCommands: [], orphans: [], warnings: [])
        snapshot.apps = [app(900_001, "Notas", "x.notas"), app(900_002, "Orca", "com.stablyai.orca"), app(900_003, "Tailscale", "io.tailscale.ipn.macsys")]
        monitor.present(snapshot)
        for item in try #require(monitor.phoneBoard()).items { monitor.act(on: item.id, from: .phone, seen: "Sair") }
        let said = Dictionary(uniqueKeysWithValues: try #require(monitor.phoneBoard()).items.map { ($0.row.title, monitor.activities[$0.id]) })
        #expect(said["Notas"] == .confirming("Sair Notas?"))
        #expect(said["Orca"] == .confirming("Se você está usando o Mac pelo Orca agora, a conexão cai. Sair Orca?"))
        #expect(monitor.phoneBoard()?.items.map { monitor.onPhone($0.row).action?.title } == ["Sair", "Sair", "Ver"])
        guard case .note? = said["Tailscale"] else { Issue.record("o Tailscale perguntou"); return }
    }
}
