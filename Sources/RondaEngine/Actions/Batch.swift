import Foundation

/// Várias ações da Ronda num pedido só: fechar uma tarefa, encerrar um projeto ou liberar o que está parado.
public struct Batch: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable { case task, project, sweep }
    public enum Phase: Sendable, Equatable {
        /// Oferecido na tela, sem clique ainda.
        case ready
        case confirming, running
        case done(String), failed(String)
    }

    public struct Step: Sendable, Equatable, Identifiable {
        public enum State: Sendable, Equatable { case waiting, running(String), done(String), failed(String), notRun }

        /// A mesma identidade da linha do item no quadro.
        public var id: String
        public var kind: Board.Row.Kind
        public var title: String
        public var verb: String
        public var bytes: UInt64?
        /// O que se perde ou se interrompe. Com algum risco, o lote pergunta antes.
        public var risk: String?
        public var state = State.waiting
        /// Desmarcado pelo usuário na conferência.
        public var isIncluded = true
        /// Passos que precisam entrar junto: a worktree só sai se saírem as sessões e stacks que estão nela.
        var needs: Set<String> = []
        /// Projeto do item, no lote que passa por vários.
        var project: String?
        /// Prazo pelo qual entrou no lote do que está parado. É conferido de novo na hora de sair.
        var idleLimit: TimeInterval?
        var target: ActionTarget
    }

    /// Item que o lote não toca.
    public struct Left: Sendable, Equatable { public var title: String; public var reason: String }

    public var id: String
    public var kind: Kind
    /// Grupo do quadro em que o cartão aparece.
    var group: String
    public var title: String
    public var note: String
    public var steps: [Step]
    public var left: [Left] = []
    public var phase = Phase.ready
    /// Tela que abriu a conferência. As outras continuam vendo o lote só oferecido.
    public internal(set) var owner = Origin.mac
    /// Nasce com a conferência. Sem ele, o clique de uma tela confirmaria o que a outra abriu.
    public internal(set) var number: UUID?

    /// Na tarefa cada passo depende do anterior, então não dá para deixar um de fora.
    public var canChoose: Bool { kind != .task }
    public var included: [Step] { steps.filter(\.isIncluded) }

    /// Marca ou desmarca um passo e o que depende dele.
    mutating func toggle(_ id: String) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].isIncluded.toggle()
        let isIncluded = steps[index].isIncluded, needs = steps[index].needs
        for other in steps.indices where isIncluded ? needs.contains(steps[other].id) : steps[other].needs.contains(id) {
            steps[other].isIncluded = isIncluded
        }
    }

    /// Tira do lote os passos pedidos e os que dependem deles, dizendo por quê.
    mutating func leave(_ ids: Set<String>, _ reason: String) {
        let out = steps.filter { ids.contains($0.id) || !$0.needs.isDisjoint(with: ids) }
        left = out.map { Left(title: $0.title, reason: reason) } + left
        steps.removeAll { step in out.contains { $0.id == step.id } }
    }

    public var hasRisk: Bool { steps.contains { $0.risk != nil } }
    public var isActive: Bool { phase != .ready }

    /// Itens que o cartão já mostra, e que por isso saem das linhas do projeto. O que falhou volta para a lista.
    var covered: [String] { steps.filter { if case .failed = $0.state { false } else { $0.state != .notRun } }.map(\.id) }

    static func taskId(_ worktree: Worktree) -> String { "tarefa|" + worktree.path }
    static func projectId(_ group: String) -> String { "projeto|" + group }
    static let sweepId = "liberar"

    /// O que dá para liberar entre os passos: memória e disco.
    public var freed: (memory: UInt64, disk: UInt64) {
        included.reduce(into: (0, 0)) { if $1.kind == .worktree { $0.1 += $1.bytes ?? 0 } else { $0.0 += $1.bytes ?? 0 } }
    }
}

extension Project {
    private func sessions(in worktree: Worktree) -> [AgentSession] {
        sessions.filter { [$0.cwd, $0.projectDirectory].compactMap(\.self).contains { PathMatch.contains(worktree.path, $0) } }
    }

    private func stacks(in worktree: Worktree) -> [DockerStack] {
        stacks.filter { $0.path.map { PathMatch.contains(worktree.path, PathMatch.canonical($0)) } == true }
    }

    /// Worktree concluída com o que ainda está pendurado nela. `nil` quando sobra só a pasta, que já tem o próprio botão.
    func task(_ worktree: Worktree, now: Date) -> Batch? {
        guard let path, !isSpared, worktree.state == .dead || worktree.state == .doneInUse else { return nil }
        let sessions = sessions(in: worktree), stacks = stacks(in: worktree)
        guard !(sessions.isEmpty && stacks.isEmpty), sessions.allSatisfy({ $0.backgroundSession == nil }) else { return nil }
        let merged = worktree.pullRequest.map { pull in
            "PR #\(pull.number) mergeado" + (pull.mergedAt.map { " há " + Format.elapsed(from: $0, to: now) } ?? "")
        }
        return Batch(
            id: Batch.taskId(worktree), kind: .task, group: path, title: worktree.title,
            note: "Tarefa concluída · " + (merged ?? "já na main"),
            steps: sessions.map(Batch.step) + stacks.map(Batch.step) + [Batch.step(worktree)]
        )
    }

    /// Tudo o que dá para encerrar sem perda. O resto fica, com o motivo.
    func closing(at now: Date) -> Batch? {
        guard let path else { return nil }
        let (steps, left) = closable(sessions, stacks, worktrees, at: now)
        // Com um item só, o botão dele já resolve.
        guard steps.count > 1 else { return nil }
        return Batch(id: Batch.projectId(path), kind: .project, group: path, title: "Encerrar \(name)", note: Format.count(steps.count, "item", "itens"), steps: steps, left: left)
    }

    /// Separa o que sai sem perda do que fica, entre os itens pedidos deste projeto.
    fileprivate func closable(_ sessions: [AgentSession], _ stacks: [DockerStack], _ worktrees: [Worktree], at now: Date) -> (steps: [Batch.Step], left: [Batch.Left]) {
        var steps: [Batch.Step] = [], left: [Batch.Left] = []
        func leave(_ step: Batch.Step, _ reason: String) { left.append(.init(title: step.title, reason: reason)) }
        for session in sessions {
            let step = Batch.step(session)
            if session.backgroundSession != nil { leave(step, "mantém outra sessão aberta") }
            else if let risk = step.risk { leave(step, risk.prefix(1).lowercased() + risk.dropFirst()) }
            else { steps.append(step) }
        }
        for stack in stacks {
            let step = Batch.step(stack)
            if step.risk != nil { leave(step, "tem container que some ao parar") } else { steps.append(step) }
        }
        let leaving = Set(steps.map(\.id))
        for worktree in worktrees {
            var step = Batch.step(worktree)
            let held = self.sessions(in: worktree).map(Board.rowId) + self.stacks(in: worktree).map(Board.rowId)
            step.needs = Set(held)
            switch worktree.state {
            case .empty where !worktree.isLeftover(at: now), .dead where !worktree.isLeftover(at: now): leave(step, "criada há pouco")
            case .dead, .empty, .doneInUse:
                if step.risk != nil { leave(step, Format.count(worktree.ignoredFiles.count, "arquivo fora do git", "arquivos fora do git")) }
                else if !leaving.isSuperset(of: held) || (worktree.state == .doneInUse && held.isEmpty) { leave(step, "em uso") }
                else { steps.append(step) }
            case .uncommitted: leave(step, Format.count(worktree.looseFiles, "arquivo solto", "arquivos soltos"))
            case .alive: leave(step, "commits fora da main")
            case .unknown: leave(step, worktree.reason ?? "estado desconhecido")
            }
        }
        return (steps, left)
    }
}

extension Snapshot {
    /// Tudo o que passou do prazo das regras ou já entrou na main, em todos os projetos.
    var sweep: Batch? {
        var steps: [Batch.Step] = [], left: [Batch.Left] = []
        for project in projects where !project.isSpared {
            let found = project.closable(
                project.sessions.filter { project.isStale($0, at: generatedAt) }, project.stacks.filter { project.isStale($0, at: generatedAt) },
                project.worktrees.filter { $0.isLeftover(at: generatedAt) }, at: generatedAt
            )
            steps += found.steps.map { step in
                var step = step
                step.project = project.path ?? project.name
                switch step.target {
                case .session: step.idleLimit = rules.sessionLimit
                case .stack(let stack): step.idleLimit = project.idleLimit(of: stack, at: generatedAt)
                default: break
                }
                return step
            }
            left += found.left
        }
        guard !steps.isEmpty else { return nil }
        func place(_ kind: Board.Row.Kind) -> Int { switch kind { case .session: 0; case .stack: 1; default: 2 } }
        // Sessões e stacks antes das worktrees em que elas estão.
        steps = steps.enumerated().sorted { (place($0.element.kind), $0.offset) < (place($1.element.kind), $1.offset) }.map(\.element)
        let names: [(Board.Row.Kind, String, String)] = [(.session, "sessão", "sessões"), (.stack, "stack", "stacks"), (.worktree, "worktree", "worktrees")]
        let parts = names.compactMap { kind, one, many in
            let count = steps.filter { $0.kind == kind }.count
            return count > 0 ? Format.count(count, one, many) : nil
        }
        return Batch(id: Batch.sweepId, kind: .sweep, group: "", title: "Liberar o que está parado", note: parts.formatted(.list(type: .and).locale(Locale(identifier: "pt_BR"))), steps: steps, left: left)
    }
}

extension Batch {
    static func step(_ session: AgentSession) -> Step {
        Step(id: Board.rowId(session), kind: .session, title: session.displayName, verb: session.isResumable ? "fechar" : "encerrar",
             bytes: session.memoryBytes, risk: session.closingRisk, target: .session(session))
    }

    static func step(_ stack: DockerStack) -> Step {
        Step(id: Board.rowId(stack), kind: .stack, title: stack.name, verb: "parar", bytes: stack.hasUsage ? stack.memoryBytes : nil,
             risk: stack.stoppingRisk, target: .stack(stack))
    }

    static func step(_ worktree: Worktree) -> Step {
        Step(id: Board.rowId(worktree), kind: .worktree, title: worktree.title, verb: "apagar",
             bytes: worktree.diskBytes, risk: worktree.ignoredSummary.map { "Vão junto arquivos fora do git: " + $0 }, target: .worktree(worktree))
    }
}

extension Actions {
    /// Executa o lote em ordem. A tarefa para no primeiro erro, porque cada passo depende do anterior; o projeto segue com o resto.
    func run(_ batch: Batch, update: @escaping @Sendable (Batch) async -> Void) async -> Batch {
        var batch = batch
        batch.steps = batch.included
        batch.phase = .running
        await update(batch)
        if batch.kind == .task, let refusal = await refusal(of: batch) {
            batch.phase = .failed("Nada foi feito: " + refusal)
            return batch
        }
        var hasFailed = false, inUse = Set<String>()
        for index in batch.steps.indices {
            if hasFailed && batch.kind == .task { batch.steps[index].state = .notRun; continue }
            if batch.steps[index].kind == .stack, let project = batch.steps[index].project, inUse.contains(project) {
                batch.steps[index].state = .failed("uma sessão do projeto continua aberta")
                continue
            }
            batch.steps[index].state = .running("Conferindo")
            await update(batch)
            let current = batch
            do {
                let entry = try await perform(batch.steps[index].target, accepted: batch.steps[index].target.warning, idleFor: batch.steps[index].idleLimit) { text in
                    var shown = current
                    shown.steps[index].state = .running(text)
                    await update(shown)
                }
                batch.steps[index].state = .done(entry.detail)
            } catch {
                hasFailed = true
                if batch.steps[index].kind == .session, let project = batch.steps[index].project { inUse.insert(project) }
                let error = error as? ActionError
                batch.steps[index].state = .failed(error?.needsConfirmation == true ? "mudou agora há pouco, confira de novo" : error?.message ?? "não deu certo")
            }
            await update(batch)
        }
        batch.phase = batch.outcome
        return batch
    }

    /// Confere a worktree antes de encerrar qualquer coisa: fechar a sessão para depois não poder apagar seria à toa.
    private func refusal(of batch: Batch) async -> String? {
        let targets = batch.steps.map(\.target)
        guard case .worktree(let worktree)? = targets.last else { return nil }
        let sessions = targets.compactMap { if case .session(let session) = $0 { session } else { nil } }
        let stacks = targets.compactMap { if case .stack(let stack) = $0 { stack } else { nil } }
        do { try await worktrees.check(worktree, closing: (sessions, stacks)); return nil } catch {
            return (error as? ActionError)?.message ?? "não foi possível conferir a worktree"
        }
    }
}

extension Batch {
    fileprivate var outcome: Phase {
        let done = steps.filter { if case .done = $0.state { true } else { false } }
        func total(_ isDisk: Bool) -> UInt64 { done.filter { ($0.kind == .worktree) == isDisk }.reduce(0) { $0 + ($1.bytes ?? 0) } }
        let freed = [
            total(false) > 0 ? "liberou até \(Format.size(total(false)))" : nil, total(true) > 0 ? "\(Format.size(total(true))) na Lixeira" : nil,
        ].compactMap(\.self)
        let undo = done.isEmpty ? "" : ". Dá para desfazer no Histórico"
        guard done.count == steps.count else {
            return .failed(done.isEmpty ? "Nada foi feito" : "\(done.count) de \(steps.count) feitos" + undo)
        }
        let title = switch kind { case .task: "Tarefa fechada"; case .project: "Projeto encerrado"; case .sweep: "Pronto" }
        return .done(([title] + freed).joined(separator: " · ") + undo)
    }
}

extension ActionTarget {
    /// A pergunta que a ação faria sozinha. No lote ela já foi mostrada no cartão.
    fileprivate var warning: String? {
        switch self {
        case .stack(let stack): stack.stoppingWarning
        case .session(let session): session.closingWarning
        case .app(let app): app.quittingWarning
        case .worktree, .files, .mainline, .restartDocker, .background, .folder, .process, .copies, .container, .tab, .disk: nil
        }
    }
}
