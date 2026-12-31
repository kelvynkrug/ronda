import Foundation

/// O item como estava na tela quando o usuário clicou.
enum ActionTarget: Sendable, Equatable {
    case stack(DockerStack)
    case session(AgentSession)
    case worktree(Worktree)
    case app(MachineApp)
    case restartDocker(MachineApp)
    case background(BackgroundItem)
    /// Um processo de dentro de uma linha.
    case process(ProcessItem)
    /// Todas as cópias de um MCP, uma por sessão.
    case copies(String, [ProcessItem])
    case container(DockerContainer, DockerStack)
    case tab(BrowserTab, browser: Int32)
    /// Apagar só a pasta de uma worktree cujo trabalho está em commit na própria branch, mesmo fora da main.
    case folder(Worktree)
    case disk(DiskItem)
    /// Descartar os arquivos soltos, como estavam na folha.
    case files(Worktree, LooseWork)
    /// Abrir uma sessão que leva o trabalho para a main.
    case mainline(Worktree, LooseWork, ClaudeAccount, isAccountKnown: Bool)
}

/// Conduz cada ação: confere o estado, grava no histórico com os dados para desfazer, executa e registra o fim.
struct Actions: Sendable {
    let history: History
    var stacks: StackActions
    var sessions: SessionActions
    let worktrees: WorktreeActions
    var apps: AppActions
    var background: BackgroundActions
    var processes = ProcessActions()
    var tabs: BrowserTabs
    var disk: DiskActions
    var origin = Origin.mac

    init(shell: Shell = Shell(), history: History, worktrees: WorktreeActions? = nil, pullRequests: PullRequests? = nil) {
        self.history = history
        stacks = StackActions(shell: shell)
        apps = AppActions(shell: shell)
        background = BackgroundActions(shell: shell)
        tabs = BrowserTabs(shell: shell)
        disk = DiskActions(shell: shell)
        sessions = SessionActions(shell: shell, scripts: history.directory.appendingPathComponent("retomar"))
        self.worktrees = worktrees ?? WorktreeActions(shell: shell, registries: history.directory.appendingPathComponent("worktrees"), pullRequests: pullRequests)
    }

    typealias Progress = @Sendable (String) async -> Void

    /// `accepted` é a pergunta que o usuário confirmou, ou `nil` se nada foi perguntado.
    /// `idleFor` recusa a sessão ou a stack que voltou a ser usada depois de listada como parada por esse prazo.
    func perform(_ target: ActionTarget, accepted: String?, idleFor limit: TimeInterval? = nil, progress: @escaping Progress) async throws -> HistoryEntry {
        try refuseCuttingAccess(target)
        switch target {
        case .stack(let shown):
            let running = try await stacks.check(shown, accepted: accepted), containers = running.map(\.id)
            if let limit {
                guard Staleness.isStale(running.compactMap(\.startedAt).min(), at: Date(), after: limit) else { throw ActionError("subiu de novo agora há pouco") }
                if limit < Staleness.limit { try await stacks.confirmQuiet(shown) }
            }
            let lasting = running.filter { !$0.isTemporary }.map(\.id)
            let detail = "Stack parada" + (shown.hasUsage ? " · liberou até \(Format.size(shown.memoryBytes))" : "")
            return try await record(HistoryEntry(title: shown.name, detail: detail, undo: lasting.isEmpty ? .none : .startStack(containers: lasting))) { _ in
                try await stacks.stop(containers) { await progress("Parando, \($0) de \(containers.count)") }
            }
        case .session(let shown):
            let current = try sessions.check(shown, accepted: accepted)
            guard limit.map({ current.isStale(at: Date(), after: $0) }) ?? true else { throw ActionError("foi usada agora há pouco") }
            let ticket = current.isResumable ? current.sessionId.flatMap { id in
                current.projectDirectory.flatMap { cwd in current.configDir.map { SessionTicket(sessionId: id, cwd: cwd, configDir: $0) } }
            } : nil
            let detail = (ticket == nil ? "Sessão encerrada" : "Fechada · conversa salva") + " · liberou até \(Format.size(current.memoryBytes))"
            await progress(ticket == nil ? "Encerrando" : "Fechando")
            return try await record(HistoryEntry(title: current.name ?? "Sessão", detail: detail, undo: ticket.map(Undo.resumeSession) ?? .none)) { _ in
                try await sessions.close(current)
            }
        case .worktree(let shown), .folder(let shown):
            await progress("Conferindo de novo")
            let plan: TrashedWorktree
            if case .folder = target { plan = try await worktrees.checkFolder(shown, accepted: accepted) } else { plan = try await worktrees.check(shown) }
            let loose = shown.looseFiles > 0 ? "com " + Format.count(shown.looseFiles, "arquivo sem commit", "arquivos sem commit") : nil
            let detail = ["Na Lixeira", loose, shown.branch.map { _ in "branch mantida" }].compactMap(\.self).joined(separator: " · ")
            return try await record(HistoryEntry(title: shown.title, detail: detail, undo: .restoreWorktree(plan))) { save in
                await progress("Movendo para a Lixeira")
                try await worktrees.trash(plan) { try await save(.restoreWorktree($0)) }
            }
        case .files(let shown, let work):
            await progress("Conferindo de novo")
            let plan = try await worktrees.checkDiscard(shown, work, accepted: accepted)
            let title = shown.title, count = plan.item.count
            let detail = Format.count(count, "arquivo descartado", "arquivos descartados") + " · cópia guardada"
            return try await record(HistoryEntry(title: title, detail: detail, undo: .restoreFiles(plan.item))) { _ in
                await progress("Guardando a cópia e descartando")
                try await worktrees.discard(plan)
            }
        case .mainline(let shown, let work, let account, let isAccountKnown):
            // A folha pode ter ficado aberta, e o pedido se apresenta como o que acabou de ser verificado.
            guard let fresh = await LooseWorkReader(shell: worktrees.shell).read(shown.path, base: work.base, siblings: work.siblings) else { throw ActionError("não foi possível ler todos os arquivos") }
            guard let head = await WorktreeFactsReader(shell: worktrees.shell).currentHead(shown.path) else { throw ActionError("não foi possível ler o git") }
            guard head.commit == shown.head, head.branch == shown.branch else { throw ActionError("a branch mudou, confira de novo") }
            if let question = try Self.startingQuestion(sessions.open(in: shown.path), account, isAccountKnown: isAccountKnown), question != accepted {
                throw ActionError(question, needsConfirmation: true)
            }
            await progress("Abrindo a sessão")
            let detail = try await sessions.start(Mainline.request(shown, fresh), in: shown.path, account: account)
            // Nada foi mudado nem encerrado, então não entra no histórico.
            return HistoryEntry(title: shown.branch ?? "", detail: detail, undo: .none)
        case .app(let shown):
            let current = try await apps.check(shown, accepted: accepted)
            await progress(current.isDocker ? "Parando os containers e o Docker" : "Pedindo para sair")
            return try await record(HistoryEntry(title: shown.name, detail: (shown.isDocker ? "Docker encerrado" : "App fechado") + " · liberou até \(Format.size(shown.memoryBytes))", undo: .openApp(path: shown.path))) { _ in
                try await apps.quit(current)
            }
        case .restartDocker(let shown):
            let current = try await apps.check(shown, accepted: accepted, restarting: true), containers = current.lastingContainers
            // Se parar no meio, o histórico permite subir os containers.
            let entry = HistoryEntry(title: "Docker", detail: "Docker reiniciado", undo: containers.isEmpty ? .none : .startStack(containers: containers))
            return try await record(entry) { save in
                try await apps.restartDocker(containers, progress: progress)
                try await save(.none)
            }
        case .background(let shown):
            let current = try background.check(shown, accepted: accepted)
            var undo = Undo.none
            if case .simulator(let udid) = current.kind { undo = .bootSimulator(udid: udid) }
            await progress(undo == .none ? "Pedindo para sair" : "Desligando")
            return try await record(HistoryEntry(title: current.name, detail: (undo == .none ? "Encerrado" : "Simulador desligado") + " · liberou até \(Format.size(current.memoryBytes))", undo: .none)) { save in
                try await background.end(current)
                // Só depois de desligar: antes disso não há o que ligar de novo.
                if undo != .none { try await save(undo) }
            }
        case .process(let shown):
            let current = try processes.check(shown, accepted: accepted)
            await progress("Pedindo para sair")
            return try await record(HistoryEntry(title: current.name, detail: "Processo encerrado · liberou até \(Format.size(current.memoryBytes))", undo: .none)) { _ in
                try await processes.end(current)
            }
        case .copies(let name, let shown):
            let total = shown.reduce(0) { $0 + $1.memoryBytes }
            let detail = Format.count(shown.count, "cópia encerrada", "cópias encerradas") + " · liberou até \(Format.size(total))"
            return try await record(HistoryEntry(title: name, detail: detail, undo: .none)) { _ in
                try await processes.end(shown) { await progress("Encerrando, \($0) de \(shown.count)") }
            }
        case .container(let shown, let stack):
            let current = try await stacks.check(shown, in: stack, accepted: accepted)
            await progress("Parando")
            let detail = "Container parado" + (shown.memoryBytes.map { " · liberou até \(Format.size($0))" } ?? "")
            return try await record(HistoryEntry(title: current.name, detail: detail, undo: current.isTemporary ? .none : .startStack(containers: [current.id]))) { _ in
                try await stacks.stop([current.id]) { _ in }
            }
        case .disk(let shown):
            try await disk.check(shown, accepted: accepted)
            await progress("Apagando")
            let title = [shown.name, shown.version].compactMap(\.self).joined(separator: " · ")
            return try await record(HistoryEntry(title: title, detail: shown.outcome, undo: .none)) { _ in try await disk.erase(shown) }
        case .tab(let shown, let browser):
            await progress("Fechando")
            // O título fica fora do disco.
            return try await record(HistoryEntry(title: "Aba do navegador", detail: "Aba fechada · ⇧⌘T no navegador abre de novo", undo: .none)) { _ in
                try await tabs.close(shown, in: browser)
            }
        }
    }

    /// Uma sessão que já está ali pode estar mexendo nos mesmos arquivos.
    private static func startingQuestion(_ open: [AgentSession], _ account: ClaudeAccount, isAccountKnown: Bool) throws -> String? {
        if let busy = open.first(where: \.isRunning) { throw ActionError("\(busy.displayName) está trabalhando nela agora. Peça por lá") }
        var parts: [String] = []
        if !open.isEmpty { parts.append(open.count == 1 ? "\(open[0].displayName) já está aberta nela" : "Já há \(open.count) sessões abertas nela") }
        if !isAccountKnown { parts.append("Não há conversa anterior neste projeto para saber a conta") }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + ". Abrir na conta \(account.name)?"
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
        case .startStack(let containers): try await stacks.start(containers); return "No ar de novo"
        case .resumeSession(let ticket): try await sessions.resume(ticket); return "Conversa aberta de novo"
        case .restoreWorktree(let trashed): try await worktrees.restore(trashed); return "Worktree restaurada"
        case .restoreFiles(let item): try await worktrees.putBack(item); return Format.count(item.count, "arquivo", "arquivos") + " de volta"
        case .openApp(let path): try await apps.open(path); return "App aberto de novo"
        case .bootSimulator(let udid): try await background.boot(udid); return "Simulador ligado de novo"
        case .none: throw ActionError("esta ação não tem volta")
        }
    }

    /// Nada é executado antes de o registro estar no disco.
    private func record(_ entry: HistoryEntry, _ work: (_ save: @Sendable (Undo) async throws -> Void) async throws -> Void) async throws -> HistoryEntry {
        var entry = entry
        if origin == .phone { entry.isRemote = true }
        let history = history, first = entry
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
struct NothingChanged: Error, Equatable { var message: String }

/// Motivo pelo qual uma ação não foi feita, em texto pronto para a linha.
public struct ActionError: Error, Equatable {
    public var message: String
    /// A ação só segue se o usuário confirmar.
    public var needsConfirmation = false
    /// Pergunta para quem clicou só neste item. O lote não pergunta: deixa o item de fora.
    var question: String?

    init(_ message: String, needsConfirmation: Bool = false, question: String? = nil) {
        self.message = message
        self.needsConfirmation = needsConfirmation
        self.question = question
    }
}

extension Snapshot {
    /// O item por trás da linha.
    func target(of row: Board.Row) -> ActionTarget? {
        if row.id == Board.dockerId { return dockerApp.map(ActionTarget.app) }
        if row.id == Board.dockerMemoryId { return dockerApp.map(ActionTarget.restartDocker) }
        if let owner = portOwner(row.id) { return Board.owner(owner, self).flatMap(target) }
        if let app = apps.first(where: { Board.rowId($0) == row.id }) { return .app(app) }
        if let item = background.items.first(where: { Board.rowId($0) == row.id }) { return .background(item) }
        if let item = process(row.id) { return .process(item) }
        if let command = repeatedCommands.first(where: { Board.rowId($0) == row.id }) {
            let items = copies(of: command).map(\.item).filter { $0.question != nil }
            return items.isEmpty ? nil : .copies(command.name, items)
        }
        if let found = container(row.id) { return .container(found.container, found.stack) }
        for project in projects {
            if let stack = project.stacks.first(where: { Board.rowId($0) == row.id }) { return .stack(stack) }
            if let session = project.sessions.first(where: { Board.rowId($0) == row.id }) { return .session(session) }
            if let worktree = project.worktrees.first(where: { Board.rowId($0) == row.id }) { return .worktree(worktree) }
        }
        return nil
    }
}
