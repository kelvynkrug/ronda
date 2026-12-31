import Darwin
import Foundation

/// Encerra um processo de dentro de uma linha, com os que ele abriu. Nunca à força.
struct ProcessActions: Sendable {
    var processes: @Sendable () -> [ProcessSample] = { ProcessCollector.collect() }
    var sessions: @Sendable ([ProcessSample]) -> SessionCollector.Result = { SessionCollector.collect(processes: $0, files: SessionCollector.readFiles(), own: getpid()) }
    var running: @Sendable () -> [RunningApp] = { AppCollector.running() }
    var own = getpid()
    var patience: Double = 8
    var restartWindow: Double = 2

    /// O mesmo item, lido e julgado de novo: ele pode ter saído, ou ter passado a sustentar uma sessão.
    func check(_ shown: ProcessItem, accepted: String?) throws -> ProcessItem {
        let samples = processes(), tree = ProcessTree(samples)
        guard let p = tree.byPid[shown.pid], p.startedAt == shown.startedAt else { throw ActionError("já foi encerrado") }
        let sessions = sessions(samples), running = running()
        let interior = Interior(tree, sessions: sessions.sessions, running: running, own: own)
        let current: ProcessItem?
        if shown.owner.hasPrefix(Board.orphanPrefix) {
            // Órfão que ganhou dono deixa de ser órfão.
            guard !sessions.ownedPids.contains(shown.root) else { throw ActionError("agora ele pertence a uma sessão") }
            current = interior.items(ofOrphan: shown.root, owner: shown.owner).first { $0.id == shown.id }
        } else {
            let apps = AppCollector.collect(processes: samples, excluded: sessions.ownedPids, sessions: sessions.sessions, running: running, own: own)
            // A tela separa os órfãos antes, e aqui um deles pode ter se juntado a outra cópia do mesmo programa.
            current = interior.read(apps, orphans: [])[shown.owner]?.first { $0.id == shown.id }
                ?? (shown.owner.hasPrefix(Board.backgroundPrefix) ? tree.byPid[shown.root].flatMap { interior.family(of: $0, owner: shown.owner).first { $0.id == shown.id } } : nil)
        }
        guard let current, current.path == shown.path else { throw ActionError("o processo mudou, confira de novo") }
        switch current.fate {
        case .stays(let reason): throw ActionError(reason.prefix(1).lowercased() + reason.dropFirst())
        case .ends(let question):
            guard question == accepted else { throw ActionError(question, needsConfirmation: true) }
            return current
        }
    }

    /// Várias de uma vez, cada uma conferida antes do próprio sinal. Uma que falha não impede as outras.
    func end(_ items: [ProcessItem], progress: (Int) async -> Void) async throws {
        var ended = 0, hasSent = false, failure: String?
        for (index, item) in items.enumerated() {
            await progress(index + 1)
            let current: ProcessItem
            do { current = try check(item, accepted: item.question) } catch let error as ActionError {
                failure = failure ?? (error.needsConfirmation ? "mudou agora há pouco, confira de novo" : error.message)
                continue
            }
            do {
                try await end(current)
                ended += 1
            } catch let error as NothingChanged { failure = failure ?? error.message } catch let error as ActionError {
                hasSent = true
                failure = failure ?? error.message
            }
        }
        guard let failure else { return }
        guard ended > 0 || hasSent else { throw NothingChanged(message: failure) }
        throw ActionError("\(ended) de \(items.count) encerradas: \(failure)")
    }

    func end(_ item: ProcessItem) async throws {
        let before = ProcessTree(processes())
        guard let root = before.byPid[item.pid], root.startedAt == item.startedAt else { throw NothingChanged(message: "já foi encerrado") }
        // Só quem estava na conferência e continua debaixo dele: o pid de um filho que saiu pode já ser de outro programa.
        let targets = before.subtree(of: root.pid).filter { item.pids.contains($0.pid) }
        func alive(_ p: ProcessSample) -> Bool { ProcessCollector.startDate(of: p.pid) == p.startedAt }
        // Primeiro ele, para não reabrir os filhos que saírem.
        for p in targets where p.pid > 1 && p.pid != own && alive(p) { kill(p.pid, SIGTERM) }
        let limit = Date() + patience
        while targets.contains(where: alive) {
            if Date() >= limit {
                throw ActionError(alive(root) ? "ele ainda não saiu, mas recebeu o pedido e pode sair daqui a pouco" : "só parte dos processos saiu")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard root.parent == 1 else { return }
        let until = Date() + restartWindow
        repeat {
            if processes().contains(where: { $0.parent == 1 && $0.path == root.path && $0.arguments == root.arguments && before.byPid[$0.pid]?.startedAt != $0.startedAt }) {
                throw ActionError("ele fechou, mas o macOS o abriu de novo: é um serviço que ele mantém no ar")
            }
            if restartWindow > 0 { try await Task.sleep(for: .milliseconds(250)) }
        } while Date() < until
    }
}
