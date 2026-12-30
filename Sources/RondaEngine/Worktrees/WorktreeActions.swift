import Foundation

/// O necessário para trazer a worktree de volta.
public struct TrashedWorktree: Codable, Sendable, Equatable {
    public var repository: String
    public var path: String
    /// `nil` quando ela estava sem branch.
    public var branch: String?
    public var head: String
    /// Nome da pasta dela em `.git/worktrees`.
    public var registryName: String
    /// Cópia dessa pasta, com o índice e o histórico do HEAD.
    public var registryBackup: String
    /// Onde a pasta ficou na Lixeira. `nil` até ela ser movida.
    public var trashedPath: String?
    /// Número da pasta no disco: outra com o mesmo nome pode ocupar o lugar dela na Lixeira.
    public var fileNumber: UInt64?
    /// Arquivos sem commit que foram junto.
    public var looseFiles: Int?
    /// Ref que segura o que só ela tinha no git, para nada sumir numa limpeza do repositório.
    public var keeper: String?
    /// Commits que nenhuma branch segura depois que ela sai.
    public var oldCommits: [String]?
}

struct WorktreeActions: Sendable {
    let shell: Shell
    /// Onde ficam as cópias dos registros.
    let registries: URL
    /// Onde ficam os arquivos descartados.
    var discards: URL { registries.deletingLastPathComponent().appendingPathComponent("descartes") }
    var pullRequests: PullRequests?
    /// Tempo para um comando de passagem sair da pasta.
    var patience: Double = 3
    var dockerTimeout: Double = 8
    var configDirs: @Sendable () -> [String] = { SessionCollector.defaultConfigDirs() }
    /// Move para a Lixeira e devolve onde ficou.
    var moveToTrash: @Sendable (String) throws -> String = { path in
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        guard let place = result?.path else { throw ActionError("a Lixeira não disse onde guardou a pasta") }
        return place
    }

    // MARK: apagar

    /// Lê a worktree do zero, sem confiar no que está na tela. `closing` são as sessões e stacks que vão sair antes dela.
    @discardableResult func check(_ shown: Worktree, closing: (sessions: [AgentSession], stacks: [DockerStack]) = ([], [])) async throws -> TrashedWorktree {
        guard let entry = await entry(shown) else { throw ActionError("a worktree não está mais no repositório") }
        try await ensureNobodyInside(shown.path, closing: closing)
        let reader = WorktreeFactsReader(shell: shell, pullRequests: pullRequests)
        let facts = await reader.read(entry, base: await reader.baseBranch(of: shown.repository), processesInside: 0)
        let verdict = WorktreeClassifier.classify(facts)
        guard verdict.state.isDisposable else { throw ActionError(Self.reason(verdict, facts)) }
        return try await plan(shown, facts)
    }

    /// O mesmo para a pasta que ainda tem trabalho. Os commits precisam existir fora dela, e os arquivos soltos vão junto para a Lixeira.
    func checkFolder(_ shown: Worktree, accepted: String?) async throws -> TrashedWorktree {
        guard let entry = await entry(shown) else { throw ActionError("a worktree não está mais no repositório") }
        try await ensureNobodyInside(shown.path)
        let reader = WorktreeFactsReader(shell: shell), facts = await reader.read(entry, base: await reader.baseBranch(of: shown.repository), processesInside: 0)
        if let refusal = facts.folderRefusal { throw ActionError(refusal) }
        guard facts.looseFiles == shown.looseFiles else { throw ActionError("agora tem " + Format.count(facts.looseFiles ?? 0, "arquivo solto", "arquivos soltos") + ", confira de novo") }
        // A leitura só procura isto quando a worktree já está na main.
        switch await reader.containsRepository(shown.path) {
        case .none: throw ActionError("não foi possível ler todas as pastas")
        case .some(true): throw ActionError("tem outro repositório ou worktree dentro")
        case .some(false): break
        }
        // A pergunta é refeita com a leitura de agora: o que segurava os commits pode ter mudado desde a tela.
        var current = shown
        current.isInBase = facts.isInBase
        current.oldCommits = facts.oldCommits.count
        guard current.folderQuestion == accepted else { throw ActionError(current.folderQuestion, needsConfirmation: true) }
        return try await plan(shown, facts)
    }

    private func entry(_ shown: Worktree) async -> WorktreeEntry? {
        guard let list = try? await shell.git(["worktree", "list", "--porcelain", "-z"], in: shown.repository), list.ok else { return nil }
        // A primeira é a pasta principal do repositório.
        var entry = WorktreeCollector.parseList(list.text).dropFirst().first { Self.isSame($0.path, shown.path) }
        entry?.path = shown.path
        return entry
    }

    private func plan(_ shown: Worktree, _ facts: WorktreeFacts) async throws -> TrashedWorktree {
        guard let head = facts.head, facts.branch == shown.branch, head == shown.head else { throw ActionError("a branch mudou, confira de novo") }
        guard Set(facts.ignoredFiles).isSubset(of: shown.ignoredFiles) else { throw ActionError("há arquivos ignorados novos, confira de novo") }
        guard let directory = try? await shell.git(["rev-parse", "--absolute-git-dir"], in: shown.path), directory.ok else { throw ActionError("não foi possível ler o git") }
        // Já na branch padrão, o commit atual não depende dela.
        let lone = facts.branch == nil && facts.headIsAncestorOfBase != true ? [head] : []
        return TrashedWorktree(
            repository: shown.repository, path: shown.path, branch: facts.branch, head: head,
            registryName: (directory.trimmed as NSString).lastPathComponent, registryBackup: registries.appendingPathComponent(UUID().uuidString).path,
            fileNumber: Self.fileNumber(shown.path), looseFiles: facts.looseFiles, oldCommits: lone + facts.oldCommits
        )
    }

    /// Recusa a pasta que uma stack ou um programa está usando.
    func ensureNobodyInside(_ path: String, closing: (sessions: [AgentSession], stacks: [DockerStack]) = ([], [])) async throws {
        // Docker parado não tem container no ar. Docker travado pode ter, e aí não dá para saber.
        if let ps = try? await shell.run(.docker, ["ps", "-q"], timeout: dockerTimeout), ps.timedOut { throw ActionError("o Docker não respondeu, e uma stack pode estar usando a pasta") }
        if let stack = await DockerCollector.inventory(shell: shell)?.stacks(usage: [:]).first(where: { stack in
            !closing.stacks.contains { $0.name == stack.name } && stack.path.map { isInside($0, path) } == true
        }) {
            throw ActionError("a stack \(stack.name) usa esta pasta")
        }
        if let program = await openProgram(path, patience: patience, closing: closing.sessions) { throw ActionError("há processo aberto nela: \(program)") }
    }

    /// `save` grava cada etapa no histórico, para dar para voltar mesmo que o app caia no meio.
    /// Vale também para as worktrees do Orca, que monta a lista dele a partir do git.
    func trash(_ plan: TrashedWorktree, save: (TrashedWorktree) async throws -> Void) async throws {
        let manager = FileManager.default, registry = try await registry(plan)
        var plan = plan
        do {
            // Antes de mover: com a pasta fora do lugar, qualquer `git worktree prune` leva o registro embora.
            try manager.createDirectory(at: registries, withIntermediateDirectories: true)
            try manager.copyItem(atPath: registry, toPath: plan.registryBackup)
        } catch { throw NothingChanged(message: "não foi possível guardar os dados para restaurar") }
        do { plan.keeper = try await keep(plan) } catch {
            try? manager.removeItem(atPath: plan.registryBackup)
            throw NothingChanged(message: (error as? ActionError)?.message ?? "não foi possível guardar os commits")
        }
        let place: String
        do { place = try moveToTrash(plan.path) } catch {
            await release(plan)
            try? manager.removeItem(atPath: plan.registryBackup)
            throw NothingChanged(message: "não foi possível mover para a Lixeira")
        }
        plan.trashedPath = place
        plan.fileNumber = Self.fileNumber(place)
        do {
            try await save(plan)
            // Entre a leitura e a mudança alguém pode ter mexido nela.
            try await verify(plan, at: place)
        } catch {
            let message = (error as? ActionError)?.message ?? "não foi possível gravar o histórico"
            do { try manager.moveItem(atPath: place, toPath: plan.path) } catch { throw ActionError(message + ". A pasta ficou na Lixeira") }
            if !manager.fileExists(atPath: registry) {
                do {
                    // O `prune` leva também a pasta de cima quando esta era a única worktree.
                    try manager.createDirectory(atPath: (registry as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try manager.copyItem(atPath: plan.registryBackup, toPath: registry)
                } catch { throw ActionError(message + ". A pasta voltou, mas sem o registro no git. Use Restaurar no histórico") }
            }
            try? manager.removeItem(atPath: plan.registryBackup)
            await release(plan)
            throw NothingChanged(message: message)
        }
        // Retirado à mão porque o `git worktree remove` apagaria a pasta, com os ignorados, se ela tivesse reaparecido no
        // lugar, e o `prune` tiraria também o registro de outra worktree com a pasta ausente, como em disco desmontado.
        guard isRegistered(registry, plan) else { return }
        do { try manager.removeItem(atPath: registry) } catch { throw ActionError("a pasta está na Lixeira, mas o git ainda lista a worktree") }
    }

    private func verify(_ plan: TrashedWorktree, at path: String) async throws {
        guard let status = await WorktreeFactsReader(shell: shell).readStatus(path) else { throw ActionError("não foi possível ler o git") }
        guard status.loose == plan.looseFiles ?? 0, try await isAt(plan, path) else { throw ActionError("ela mudou agora há pouco, confira de novo") }
        if let program = await openProgram(path, patience: 0) { throw ActionError("um processo acabou de abrir nela: \(program)") }
    }

    /// Mesma branch e mesmo commit de quando a ação foi decidida.
    private func isAt(_ item: TrashedWorktree, _ path: String) async throws -> Bool {
        guard let head = try? await shell.git(["rev-parse", "HEAD", "--symbolic-full-name", "HEAD"], in: path), head.ok else { return false }
        return head.text.split(whereSeparator: \.isNewline).map(String.init) == [item.head, item.branch.map { "refs/heads/" + $0 } ?? "HEAD"]
    }

    /// Quem está com a pasta de trabalho dentro dela, ou `nil`. Um `git` de passagem ganha `patience` segundos para sair.
    /// Terminal parado não conta: a pasta dele muda de lugar junto e volta com ela.
    private func openProgram(_ path: String, patience: Double, closing: [AgentSession] = []) async -> String? {
        let deadline = Date().addingTimeInterval(patience)
        while true {
            // Só recusa com uma leitura iniciada depois do prazo: uma demorada pode trazer quem já saiu.
            let isLast = Date() >= deadline, processes = ProcessCollector.collect()
            // A varredura da própria Ronda roda `git`, `du` e `find` dentro das worktrees.
            let tree = ProcessTree(processes), leaving = closing.filter { tree.byPid[$0.pid]?.startedAt == $0.startedAt }.map(\.pid)
            let excluded = Set((leaving + [getpid()]).flatMap { tree.subtree(of: $0).map(\.pid) }).union(tree.idleTerminals(closing: Set(leaving)))
            let inside = processes.filter { !excluded.contains($0.pid) && $0.cwd.map { isInside($0, path) } == true }
            let sessions = SessionCollector.collect(processes: processes, files: SessionCollector.readFiles(configDirs: configDirs())).sessions
            let session = sessions.first { session in !leaving.contains(session.pid) && session.projectDirectory.map { isInside($0, path) } == true }
            if inside.isEmpty, session == nil { return nil }
            if isLast || !inside.allSatisfy({ Date().timeIntervalSince($0.startedAt) < 10 }) {
                return inside.first.map(SessionCollector.displayName) ?? session?.name ?? "sessão de agente"
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private func isInside(_ path: String, _ folder: String) -> Bool { PathMatch.contains(PathMatch.canonical(folder), PathMatch.canonical(path)) }

    private static func reason(_ verdict: (state: WorktreeState, reason: String?), _ facts: WorktreeFacts) -> String {
        switch verdict.state {
        case .uncommitted: "agora tem " + Format.count(facts.looseFiles ?? 0, "arquivo solto", "arquivos soltos")
        case .alive: "agora tem commits fora da main"
        default: verdict.reason ?? "o estado dela mudou"
        }
    }

    // MARK: restaurar

    func restore(_ item: TrashedWorktree) async throws {
        let manager = FileManager.default, name = (item.path as NSString).lastPathComponent
        guard let number = item.fileNumber else { throw ActionError("a ação foi interrompida, procure \(name) na Lixeira") }
        // O usuário pode ter usado "Colocar de Volta" no Finder: aí só falta o registro.
        let isBack = Self.fileNumber(item.path) == number
        // Sem o lugar, o app caiu entre mover e anotar onde a pasta ficou.
        guard let place = item.trashedPath ?? (isBack ? item.path : nil) else { throw ActionError("a ação foi interrompida, procure \(name) na Lixeira") }
        guard isBack || Self.fileNumber(place) == number else { throw ActionError("a pasta não está mais na Lixeira") }
        guard isBack || !manager.fileExists(atPath: item.path) else { throw ActionError("já existe outra pasta no lugar dela") }
        try await prepareBranch(item, isBack: isBack)

        // Enquanto a worktree estava fora, outra pode ter ficado com o nome dela no repositório.
        let first = try await registry(item), folder = (first as NSString).deletingLastPathComponent
        var id = item.registryName, copied: String?
        if !isRegistered(first, item) {
            var suffix = 1
            while manager.fileExists(atPath: folder + "/" + id) { id = item.registryName + String(suffix); suffix += 1 }
            copied = folder + "/" + id
        }
        do {
            if let copied {
                try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try manager.copyItem(atPath: item.registryBackup, toPath: copied)
            }
            if !isBack {
                try manager.createDirectory(atPath: (item.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try manager.moveItem(atPath: place, toPath: item.path)
            }
        } catch {
            if let copied { try? manager.removeItem(atPath: copied) }
            throw ActionError("não foi possível trazer a pasta de volta")
        }
        try? Data("gitdir: \(folder)/\(id)\n".utf8).write(to: URL(fileURLWithPath: item.path + "/.git"))
        guard try await isAt(item, item.path) else { throw ActionError("a pasta voltou, mas o git não a reconheceu") }
        try? manager.removeItem(atPath: item.registryBackup)
        // O índice de um `git add -N` aponta para o arquivo vazio, que o commit de apoio não segura.
        _ = try? await shell.git(["hash-object", "-w", "--stdin"], in: item.repository, input: Data())
        // Com o registro de volta, o histórico e o índice dela seguram tudo de novo.
        await release(item)
    }

    /// Um commit de apoio com o que só a worktree segurava: os commits que ficaram para trás, o atual quando não há
    /// branch e o que estava preparado para commit. Sem ele, o `git gc` apagaria isso depois que o registro sai.
    private func keep(_ plan: TrashedWorktree) async throws -> String? {
        let hasIndex = (plan.looseFiles ?? 0) > 0, commits = plan.oldCommits ?? []
        let parents = hasIndex && !commits.contains(plan.head) ? [plan.head] + commits : commits
        guard !parents.isEmpty else { return nil }
        func git(_ arguments: [String]) async throws -> String {
            guard let result = try? await shell.git(["-c", "user.name=Ronda", "-c", "user.email=ronda@localhost"] + arguments, in: plan.path), result.ok else {
                throw ActionError("não foi possível guardar os commits e o que está preparado para commit")
            }
            return result.trimmed
        }
        let tree = hasIndex ? try await git(["write-tree"]) : plan.head + "^{tree}"
        let commit = try await git(["commit-tree", tree, "-m", "Ronda: guardado de " + plan.path] + parents.flatMap { ["-p", $0] })
        let ref = "refs/ronda/" + UUID().uuidString.lowercased()
        _ = try await git(["update-ref", ref, commit])
        return ref
    }

    private func release(_ item: TrashedWorktree) async {
        guard let keeper = item.keeper, keeper.hasPrefix("refs/ronda/") else { return }
        _ = try? await shell.git(["update-ref", "-d", keeper], in: item.repository)
    }

    /// A branch precisa estar como ficou. Se foi apagada e o commit ainda existe, ela é recriada.
    private func prepareBranch(_ item: TrashedWorktree, isBack: Bool) async throws {
        guard let list = try? await shell.git(["worktree", "list", "--porcelain", "-z"], in: item.repository), list.ok else { throw ActionError("não foi possível ler o repositório") }
        let entries = WorktreeCollector.parseList(list.text)
        guard !entries.contains(where: { $0.branch != item.branch && Self.isSame($0.path, item.path) }) else { throw ActionError("o git já registra outra worktree no lugar dela") }
        guard let branch = item.branch else {
            guard let commit = try? await shell.git(["cat-file", "-e", item.head + "^{commit}"], in: item.repository), commit.ok else { throw ActionError("o commit em que ela estava não existe mais") }
            return
        }
        guard !entries.contains(where: { $0.branch == branch && !Self.isSame($0.path, item.path) }) else {
            throw ActionError("a branch \(branch) está aberta em outra pasta")
        }
        let tip = try? await shell.git(["rev-parse", "--verify", "--quiet", "refs/heads/" + branch], in: item.repository)
        guard let tip, !tip.timedOut else { throw ActionError("não foi possível ler o repositório") }
        if tip.ok {
            guard tip.trimmed == item.head else { throw ActionError("a branch \(branch) mudou depois" + (isBack ? "" : ". A pasta continua na Lixeira")) }
        } else {
            guard let made = try? await shell.git(["branch", "--no-track", branch, item.head], in: item.repository), made.ok else { throw ActionError("a branch \(branch) não existe mais") }
        }
    }

    // MARK: registro no repositório

    private func registry(_ item: TrashedWorktree) async throws -> String {
        guard let common = try? await shell.git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: item.repository), common.ok else { throw ActionError("não foi possível ler o repositório") }
        return common.trimmed + "/worktrees/" + item.registryName
    }

    /// O registro é mesmo desta worktree: mesmo caminho e mesma branch.
    private func isRegistered(_ registry: String, _ item: TrashedWorktree) -> Bool {
        func line(_ name: String) -> String? { (try? String(contentsOfFile: registry + "/" + name, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let link = line("gitdir"), line("HEAD") == item.branch.map({ "ref: refs/heads/" + $0 }) ?? item.head else { return false }
        return Self.isSame((link as NSString).deletingLastPathComponent, item.path)
    }

    /// Compara pela pasta de cima, porque a própria worktree pode já não existir.
    private static func isSame(_ a: String, _ b: String) -> Bool {
        func resolved(_ path: String) -> String {
            (PathMatch.canonical((path as NSString).deletingLastPathComponent) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        }
        return resolved(a) == resolved(b)
    }

    private static func fileNumber(_ path: String) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}
