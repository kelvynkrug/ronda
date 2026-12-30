import AppKit
import Darwin
import Foundation

extension BackgroundItem {
    /// A raiz do disco, a pasta do usuário e a área interna de um app não dizem nada sobre o programa.
    var folderName: String? {
        guard let folder, folder != "/", folder != NSHomeDirectory(), !folder.contains("/Library/") else { return nil }
        return (folder as NSString).lastPathComponent
    }

    var endingWarning: String {
        switch kind {
        case .program: "Encerra " + Format.count(processCount, "processo", "processos") + (folderName.map { " em \($0)" } ?? "") + ", e o que depende " + (processCount == 1 ? "dele" : "deles") + " para de funcionar. Encerrar mesmo assim?"
        case .simulator: "Fecha os apps e os testes abertos nele. Desligar mesmo assim?"
        }
    }
}

struct BackgroundActions: Sendable {
    let shell: Shell
    var processes: @Sendable () -> [ProcessSample] = { ProcessCollector.collect() }
    var sessions: @Sendable ([ProcessSample]) -> Set<Int32> = {
        SessionCollector.collect(processes: $0, files: SessionCollector.readFiles()).ownedPids
    }
    var apps: @Sendable () -> [RunningApp] = { AppCollector.running() }
    var askToQuit: @Sendable (Int32) -> Bool = { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false }
    var parent: @Sendable (Int32) -> Int32? = ProcessCollector.parent
    var own = getpid()
    var patience: Double = 10
    var restartWindow: Double = 2
    var xcrun = "/usr/bin/xcrun"

    private func refresh(_ shown: BackgroundItem, _ samples: [ProcessSample]) throws -> (BackgroundItem, [ProcessSample]) {
        let tree = ProcessTree(samples)
        let roots = shown.roots.compactMap { member -> ProcessSample? in
            guard let p = tree.byPid[member.pid], p.startedAt == member.startedAt, p.pid > 1, BackgroundCollector.path(p) == shown.path else { return nil }
            return p
        }
        guard !roots.isEmpty else { throw ActionError("já foi encerrado") }
        let owned = sessions(samples)
        let descendants = roots.flatMap { tree.subtree(of: $0.pid) }
        guard !descendants.contains(where: { owned.contains($0.pid) }) else { throw ActionError("há uma sessão aberta nele") }
        let current = AppCollector.collect(processes: samples, excluded: owned, sessions: [], running: apps(), own: own, parent: parent).background
        guard var item = current.items.first(where: { $0.kind == shown.kind && $0.key == shown.key }),
              roots.allSatisfy({ p in item.roots.contains { $0.pid == p.pid } }) else {
            throw ActionError("o programa mudou, confira de novo")
        }
        // Não incluir outra raiz do mesmo programa que apareceu depois da pergunta.
        let excluded = Set(descendants.filter { !BackgroundCollector.isProgram($0) }.map(\.pid))
        let targets = item.kind == .program ? roots.flatMap { tree.subtree(of: $0.pid, excluding: excluded) } : descendants
        if item.roots.count != roots.count {
            item.roots = roots.map { .init(pid: $0.pid, startedAt: $0.startedAt) }
            item.processCount = targets.count
            item.memoryBytes = targets.reduce(0) { $0 + $1.memoryBytes }
            item.startedAt = targets.map(\.startedAt).min() ?? item.startedAt
        }
        guard targets.count == item.processCount else { throw ActionError("o programa mudou, confira de novo") }
        return (item, targets)
    }

    func check(_ shown: BackgroundItem, accepted: String?) throws -> BackgroundItem {
        let (item, _) = try refresh(shown, processes())
        guard item.endingWarning == accepted else { throw ActionError(item.endingWarning, needsConfirmation: true) }
        return item
    }

    func end(_ item: BackgroundItem) async throws {
        let before = processes()
        let (current, targets) = try refresh(item, before)
        guard current.endingWarning == item.endingWarning else { throw NothingChanged(message: "os processos mudaram, confira de novo") }
        if case .simulator(let id) = current.kind { return try await simctl("shutdown", id) }
        func alive(_ p: ProcessSample) -> Bool { ProcessCollector.startDate(of: p.pid) == p.startedAt }
        // App pequeno de barra de menu também cai aqui. O sinal o fecharia sem deixá-lo salvar, então ele recebe o mesmo pedido do ⌘Q.
        let tree = ProcessTree(before), running = Set(apps().map(\.pid)), polite = targets.filter { running.contains($0.pid) }
        let theirs = Set(polite.flatMap { tree.subtree(of: $0.pid).map(\.pid) })
        for p in polite where alive(p) { _ = askToQuit(p.pid) }
        for p in targets.reversed() where !theirs.contains(p.pid) && p.pid > 1 && alive(p) { kill(p.pid, SIGTERM) }
        let limit = Date() + patience
        while targets.contains(where: alive) {
            if Date() >= limit {
                if targets.allSatisfy(alive) {
                    if targets.allSatisfy({ theirs.contains($0.pid) }) { throw NothingChanged(message: "ele não aceitou fechar") }
                    throw ActionError("ele ainda não fechou, mas recebeu o pedido e pode fechar daqui a pouco")
                }
                throw ActionError("só parte dos processos encerrou")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let previous = ProcessTree(before), until = Date() + restartWindow
        repeat {
            if restartWindow > 0 { try await Task.sleep(for: .milliseconds(250)) }
            if processes().contains(where: { $0.parent == 1 && BackgroundCollector.path($0) == item.path && BackgroundCollector.title($0) == item.name && previous.byPid[$0.pid]?.startedAt != $0.startedAt }) {
                throw ActionError("ele fechou, mas o macOS o abriu de novo: é um serviço que ele mantém no ar")
            }
        } while Date() < until
    }

    func boot(_ udid: String) async throws { try await simctl("boot", udid) }

    private func simctl(_ command: String, _ id: String) async throws {
        guard UUID(uuidString: id) != nil else { throw ActionError("o identificador do simulador não é válido") }
        guard let result = try? await shell.run(path: xcrun, ["simctl", command, id], timeout: 60), result.ok else {
            throw ActionError(command == "boot" ? "não foi possível ligar o simulador" : "não foi possível desligar o simulador")
        }
    }
}
