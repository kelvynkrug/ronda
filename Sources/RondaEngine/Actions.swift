import Foundation

/// O item como estava na tela quando o usuário clicou.
enum ActionTarget: Sendable {
    case stack(DockerStack)
    case session(AgentSession)
    case worktree(Worktree)
}

/// Conduz cada ação: confere o estado, grava no histórico com os dados para desfazer, executa e registra o fim.
struct Actions: Sendable {
    let history: History
    let stacks: StackActions
    let sessions: SessionActions
    let worktrees: WorktreeActions

    init(shell: Shell = Shell(), history: History, worktrees: WorktreeActions? = nil) {
        self.history = history
        stacks = StackActions(shell: shell)
        sessions = SessionActions(shell: shell, scripts: history.directory.appendingPathComponent("retomar"))
        self.worktrees = worktrees ?? WorktreeActions(shell: shell, registries: history.directory.appendingPathComponent("worktrees"))
    }

    typealias Progress = @Sendable (String) async -> Void

    /// `accepted` é a pergunta que o usuário confirmou, ou `nil` se nada foi perguntado.
    func perform(_ target: ActionTarget, accepted: String?, progress: @escaping Progress) async throws -> HistoryEntry {
        switch target {
        case .stack(let shown):
            let running = try await stacks.check(shown, accepted: accepted), containers = running.map(\.id)
            let lasting = running.filter { !$0.isTemporary }.map(\.id)
            let detail = "Stack parada" + (shown.hasUsage ? " · liberou \(Format.size(shown.memoryBytes))" : "")
            return try await record(HistoryEntry(title: shown.name, detail: detail, undo: lasting.isEmpty ? .none : .startStack(containers: lasting))) { _ in
                try await stacks.stop(containers) { await progress("Parando, \($0) de \(containers.count)") }
            }
        case .session(let shown):
            let current = try sessions.check(shown, accepted: accepted)
            let ticket = current.isResumable ? current.sessionId.flatMap { id in
                current.projectDirectory.flatMap { cwd in current.configDir.map { SessionTicket(sessionId: id, cwd: cwd, configDir: $0, host: current.host) } }
            } : nil
            let detail = (ticket == nil ? "Sessão encerrada" : "Sessão hibernada") + " · liberou \(Format.size(current.memoryBytes))"
            await progress(ticket == nil ? "Encerrando" : "Hibernando")
            return try await record(HistoryEntry(title: current.name ?? "Sessão", detail: detail, undo: ticket.map(Undo.resumeSession) ?? .none)) { _ in
                try await sessions.close(current)
            }
        case .worktree(let shown):
            await progress("Conferindo de novo")
            let plan = try await worktrees.check(shown)
            let title = shown.branch ?? (shown.path as NSString).lastPathComponent
            return try await record(HistoryEntry(title: title, detail: "Na Lixeira · branch mantida", undo: .restoreWorktree(plan))) { save in
                await progress("Movendo para a Lixeira")
                try await worktrees.trash(plan) { try await save(.restoreWorktree($0)) }
            }
        }
    }

    func undo(_ entry: HistoryEntry) async throws -> String {
        // Relida e reservada: a que está na tela pode já ter sido desfeita, ou ainda estar em curso.
        let entry = try await history.beginUndo(entry.id)
        do {
            let message = try await reverse(entry.undo)
            var entry = entry
            entry.state = .undone
            // A volta já aconteceu: não conseguir anotar isso não a transforma em erro.
            try? await history.update(entry)
            await history.endUndo(entry.id)
            return message
        } catch {
            await history.endUndo(entry.id)
            throw error
        }
    }

    private func reverse(_ undo: Undo) async throws -> String {
        switch undo {
        case .startStack(let containers): try await stacks.start(containers); return "Stack no ar de novo"
        case .resumeSession(let ticket): try await sessions.resume(ticket); return "Conversa aberta de novo"
        case .restoreWorktree(let trashed): try await worktrees.restore(trashed); return "Worktree restaurada"
        case .none: throw ActionError("esta ação não tem volta")
        }
    }

    /// Nada é executado antes de o registro estar no disco.
    private func record(_ entry: HistoryEntry, _ work: (_ save: @Sendable (Undo) async throws -> Void) async throws -> Void) async throws -> HistoryEntry {
        let history = history, first = entry
        var entry = entry
        do { try await history.add(entry) } catch { throw ActionError("não foi possível gravar o histórico, nada foi feito") }
        do {
            try await work { undo in
                var updated = first
                updated.undo = undo
                try await history.update(updated)
            }
        } catch let error as NothingChanged {
            try? await history.remove(entry.id)
            throw ActionError(error.message)
        } catch {
            entry = await current(entry)
            entry.state = .failed
            entry.detail = (error as? ActionError)?.message ?? error.localizedDescription
            try? await history.update(entry)
            throw ActionError(entry.detail)
        }
        entry = await current(entry)
        entry.state = .done
        try? await history.update(entry)
        return entry
    }

    private func current(_ entry: HistoryEntry) async -> HistoryEntry {
        (try? await history.entries())?.first { $0.id == entry.id } ?? entry
    }
}

/// A ação parou, mas tudo ficou como estava. Não há o que guardar no histórico.
struct NothingChanged: Error { var message: String }
