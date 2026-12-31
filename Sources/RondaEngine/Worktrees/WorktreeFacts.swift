import Foundation

struct WorktreeFactsReader: Sendable {
    let shell: Shell
    var pullRequests: PullRequests?

    /// Branch padrão remota (`origin/main`). Sem `origin/HEAD`, só aceita quando existe apenas uma entre main e master.
    func baseBranch(of repository: String) async -> String? {
        if let head = try? await shell.git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: repository), head.ok,
           await exists("refs/remotes/" + head.trimmed, in: repository) {
            return head.trimmed
        }
        var found: [String] = []
        for name in ["origin/main", "origin/master"] where await exists("refs/remotes/" + name, in: repository) { found.append(name) }
        return found.count == 1 ? found[0] : nil
    }

    func read(_ entry: WorktreeEntry, base: String?, processesInside: Int) async -> WorktreeFacts {
        var facts = WorktreeFacts(locked: entry.locked, baseBranch: base, processesInside: processesInside)
        facts.branch = entry.branch
        facts.head = entry.head
        facts.detached = entry.detached
        guard !entry.prunable, FileManager.default.fileExists(atPath: entry.path) else {
            facts.missing = true
            return facts
        }
        // A listagem pode ter ficado velha durante um fetch, então o HEAD é lido de novo aqui e no fim.
        guard let start = await currentHead(entry.path), let gitDirectory = await gitDirectory(of: entry.path) else { return facts }
        facts.head = start.commit
        facts.branch = start.branch
        facts.detached = start.branch == nil

        // `--untracked-files` explícito: a configuração do usuário pode esconder arquivos novos.
        async let status = readStatus(entry.path)
        async let index = readIndex(entry.path)
        async let strayCommits = strayCommits(entry.path, gitDirectory: gitDirectory)

        if let parsed = await status {
            facts.looseFiles = parsed.loose
            facts.lastTouched = await lastTouched(entry.path, parsed.paths)
            facts.hasConflict = parsed.hasConflict
            facts.ignoredFiles = parsed.ignored.filter(Self.isRelevantIgnored)
        }
        let indexFacts = await index
        // Submódulo desativado some do índice, mas os commits dele continuam na pasta git da worktree.
        facts.hasSubmodules = indexFacts.map { $0.submodules || FileManager.default.fileExists(atPath: gitDirectory + "/modules") }
        facts.operationInProgress = Self.operationInProgress(gitDirectory)

        if let base {
            facts.headIsAncestorOfBase = await isAncestor(start.commit, of: base, in: entry.path)
            if facts.headIsAncestorOfBase == false { facts.contentIsInBase = await contentIsInBase(start.commit, base: base, in: entry.path) }
            if let branch = start.branch {
                facts.hasOwnCommits = await hasOwnCommits(branch, in: entry.path)
                facts.mergedPullRequest = await mergedPullRequest(branch, start.commit, base: base, in: entry.path)
            }
        }

        if indexFacts?.hiddenEdits == true { facts.doubt = "tem arquivos marcados para o git ignorar mudanças" }
        switch await strayCommits {
        case .none: facts.doubt = facts.doubt ?? "não foi possível ler o histórico local"
        case .some(let stray):
            facts.oldCommits = stray.old
            if stray.isUnique { facts.doubt = facts.doubt ?? WorktreeFacts.strayRefusal }
        }
        // A busca percorre a pasta inteira, então só roda quando a resposta mudaria o resultado.
        if [.dead, .doneInUse, .empty].contains(WorktreeClassifier.classify(facts).state) {
            switch await containsRepository(entry.path) {
            case .none: facts.doubt = "não foi possível ler todas as pastas"
            case .some(true): facts.doubt = "tem outro repositório ou worktree dentro"
            case .some(false): break
            }
        }
        if let end = await currentHead(entry.path), end == start { return facts }
        facts.doubt = "mudou durante a leitura"
        return facts
    }

    /// Conta arquivo por arquivo. Se uma pasta nova for grande demais para isso, ela conta como um só.
    func readStatus(_ path: String) async -> (loose: Int, paths: [String], ignored: [String], hasConflict: Bool)? {
        for depth in ["all", "normal"] {
            guard let result = try? await shell.git(["status", "--porcelain=v1", "-z", "--untracked-files=" + depth, "--ignored=matching"], in: path, timeout: 30) else { return nil }
            if result.ok { return Self.parseStatus(result.text) }
            guard result.timedOut else { return nil }
        }
        return nil
    }

    static func parseStatus(_ text: String) -> (loose: Int, paths: [String], ignored: [String], hasConflict: Bool) {
        var loose = 0, paths: [String] = [], ignored: [String] = [], hasConflict = false
        var fields = text.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let field = fields.next() {
            let code = field.prefix(2)
            if code == "!!" { ignored.append(String(field.dropFirst(3))); continue }
            loose += 1
            paths.append(String(field.dropFirst(3)))
            if code.contains("U") || code == "AA" || code == "DD" { hasConflict = true }
            // Renomeação e cópia trazem o caminho de origem no campo seguinte.
            if code.contains("R") || code.contains("C") { _ = fields.next() }
        }
        return (loose, paths, ignored, hasConflict)
    }

    /// Última vez que alguém trabalhou nela: a criação, o commit atual ou o arquivo solto mais novo. Abrir a pasta ou atualizar a main não conta.
    private func lastTouched(_ path: String, _ files: [String]) async -> Date? {
        let commit = (try? await shell.git(["log", "-1", "--format=%ct"], in: path)).flatMap { $0.ok ? Double($0.trimmed) : nil }.map(Date.init(timeIntervalSince1970:))
        func date(_ file: String, _ key: FileAttributeKey) -> Date? { (try? FileManager.default.attributesOfItem(atPath: file))?[key] as? Date }
        // Arquivo apagado não tem data: vale a da pasta em que ele estava.
        let edits = files.map { path + "/" + $0 }.map { date($0, .modificationDate) ?? date(($0 as NSString).deletingLastPathComponent, .modificationDate) }
        return (edits + [commit, date(path + "/.git", .creationDate)]).compactMap(\.self).max()
    }

    /// Descarta só o que se recria sozinho e tem nome inconfundível. Nomes ambíguos (`out`, `dist`, `build`)
    /// ficam na lista, porque às vezes guardam trabalho.
    static func isRelevantIgnored(_ path: String) -> Bool {
        let disposable: Set = [
            "node_modules", ".next", ".nuxt", ".turbo", ".vercel", ".expo", ".gradle", ".build",
            "venv", ".venv", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".cache", "Pods", "DerivedData",
            ".DS_Store", "next-env.d.ts", ".eslintcache",
        ]
        return !path.split(separator: "/").contains { disposable.contains(String($0)) } && !path.hasSuffix(".tsbuildinfo")
    }

    /// Procura outro repositório em qualquer pasta, comum ou bare, que o `git status` pode não mostrar.
    /// Cópias que o SwiftPM e o Xcode baixam sozinhos não contam. `nil` quando alguma pasta não pôde ser lida.
    func containsRepository(_ root: String) async -> Bool? {
        let downloaded = ["*/.build/checkouts", "*/.build/repositories", "*/.build/index-build/checkouts", "*/.build/index-build/repositories", "*/SourcePackages/checkouts", "*/SourcePackages/repositories"]
        let skip = downloaded.flatMap { ["-path", $0, "-o"] }.dropLast()
        let arguments = [root, "-mindepth", "2", "("] + skip + [")", "-prune", "-o", "(", "-name", ".git", "-o", "-type", "d", "-name", "objects", ")", "-print0"]
        guard let found = try? await shell.run(path: "/usr/bin/find", arguments, timeout: 30), found.ok else { return nil }
        return found.text.split(separator: "\0").contains { path in
            path.hasSuffix("/.git") || FileManager.default.fileExists(atPath: path.dropLast("objects".count) + "HEAD")
        }
    }

    /// O PR que levou exatamente este trabalho: a ponta local é o último commit dele ou um anterior.
    private func mergedPullRequest(_ branch: String, _ commit: String, base: String, in path: String) async -> MergedPullRequest? {
        guard let pullRequests, let common = try? await shell.git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: path), common.ok else { return nil }
        let repository = PathMatch.canonical((common.trimmed as NSString).deletingLastPathComponent)
        for entry in await pullRequests.merged(branch, into: base, in: repository) ?? [] {
            // Commit do PR que não está aqui dá erro, e não "contém".
            var contains = entry.headRefOid == commit
            if !contains { contains = await isAncestor(commit, of: entry.headRefOid, in: path) == true }
            if contains { return MergedPullRequest(number: entry.number, mergedAt: entry.mergedAt) }
        }
        return nil
    }

    struct Head: Equatable { var commit: String; var branch: String? }

    func currentHead(_ path: String) async -> Head? {
        guard let result = try? await shell.git(["rev-parse", "HEAD", "--symbolic-full-name", "HEAD"], in: path), result.ok else { return nil }
        let lines = result.text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count == 2 else { return nil }
        return Head(commit: lines[0], branch: lines[1].hasPrefix("refs/heads/") ? String(lines[1].dropFirst(11)) : nil)
    }

    /// Commits que só esta worktree segura: passaram pelo HEAD dela, e nenhuma ref nem histórico de branch os alcança.
    /// `isUnique`: o commit atual ou uma ref própria está entre eles. `old` são os que ficaram para trás no histórico. `nil` quando a leitura falha.
    private func strayCommits(_ path: String, gitDirectory: String) async -> (isUnique: Bool, old: [String])? {
        // Sem o arquivo o git devolve um histórico vazio, que pareceria uma worktree sem commits soltos.
        guard FileManager.default.fileExists(atPath: gitDirectory + "/logs/HEAD"),
              let log = try? await shell.git(["log", "-g", "--format=%H %gs", "HEAD", "--"], in: path), log.ok,
              let branches = try? await shell.git(["log", "-g", "--branches", "--format=%H", "--"], in: path), branches.ok else { return nil }
        let kept = Set(branches.text.split(whereSeparator: \.isNewline).map(String.init))
        // Estas refs são só desta worktree e somem com ela: contam como trabalho a conferir, e não como lugar seguro.
        let own = ["refs/worktree", "refs/bisect", "refs/rewritten"]
        guard let refs = try? await shell.git(["for-each-ref", "--format=%(objecttype) %(objectname)"] + own, in: path), refs.ok else { return nil }
        let ownRefs = refs.text.split(whereSeparator: \.isNewline).map { $0.split(separator: " ").map(String.init) }
        // O que não é commit nem tag o git não sabe procurar nas branches.
        guard ownRefs.allSatisfy({ $0.count == 2 && ["commit", "tag"].contains($0[0]) }) else { return nil }
        guard let head = await currentHead(path) else { return nil }
        // O histórico de uma branch expira, então o commit atual precisa de uma ref que o segure.
        let candidates = Set(Self.commitsToCheck(log.text)).subtracting(kept).union([head.commit] + ownRefs.map { $0[1] })
        guard candidates.count < 5000,
              // Só o que o usuário não apaga sem querer. `--all` contaria o HEAD dela, e o stash some num `git stash drop`.
              let stray = try? await shell.git(["rev-list", "--ignore-missing", "-n", "200"] + candidates.sorted() + ["--not", "--branches", "--tags", "--remotes"], in: path), stray.ok else { return nil }
        let commits = stray.text.split(whereSeparator: \.isNewline).map(String.init), current = Set([head.commit] + ownRefs.map { $0[1] })
        guard commits.count < 200, current.isDisjoint(with: commits) else { return (true, []) }
        return (false, commits)
    }

    /// Um rebase que volta para a branch deixa nela o resultado, então os passos intermediários não contam.
    /// Com HEAD destacado o resultado só existe aqui, e todos os passos contam. As entradas vêm da mais nova para a mais antiga.
    static func commitsToCheck(_ log: String) -> [String] {
        var insideRebase = false
        return log.split(whereSeparator: \.isNewline).compactMap { line in
            let message = line.dropFirst(41), action = message.prefix { $0 != ":" }
            if action.hasSuffix(" (finish)") || action.hasSuffix(" (abort)") {
                insideRebase = message.contains(": returning to refs/heads/")
            }
            defer { if action.hasSuffix(" (start)") { insideRebase = false } }
            let isStep = insideRebase && action.hasSuffix(")") && !action.hasPrefix("commit")
            return isStep ? nil : String(line.prefix(40))
        }
    }

    private func exists(_ ref: String, in directory: String) async -> Bool {
        (try? await shell.git(["rev-parse", "--verify", "--quiet", ref + "^{commit}"], in: directory))?.ok == true
    }

    private func isAncestor(_ commit: String, of base: String, in directory: String) async -> Bool? {
        guard let result = try? await shell.git(["merge-base", "--is-ancestor", commit, base], in: directory), !result.timedOut else { return nil }
        return switch result.exitCode { case 0: true; case 1: false; default: nil }
    }

    /// Simula o merge: se a árvore resultante é a da própria base, a branch não acrescenta nada.
    /// O código de saída conta, porque com conflito o comando também imprime uma árvore.
    /// Os objetos do merge vão para uma pasta temporária, para não escrever no repositório.
    private func contentIsInBase(_ commit: String, base: String, in directory: String) async -> Bool? {
        guard let common = try? await shell.git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: directory), common.ok else { return nil }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-objects-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let merge = try? await shell.git(["merge-tree", "--write-tree", base, commit], in: directory, environment: [
            "GIT_OBJECT_DIRECTORY": scratch.path,
            "GIT_ALTERNATE_OBJECT_DIRECTORIES": common.trimmed + "/objects",
        ], timeout: 30), !merge.timedOut,
              let tree = try? await shell.git(["rev-parse", base + "^{tree}"], in: directory), tree.ok else { return nil }
        return switch merge.exitCode { case 0: merge.trimmed == tree.trimmed; case 1: false; default: nil }
    }

    /// Pelo histórico local da branch. Se ele já expirou, uma branch concluída aparece como vazia, que também é descartável.
    private func hasOwnCommits(_ branch: String, in directory: String) async -> Bool {
        guard let log = try? await shell.git(["log", "-g", "--format=%gs", "refs/heads/" + branch, "--"], in: directory), log.ok else { return false }
        return log.text.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("commit") || $0.hasPrefix("cherry-pick") }
    }

    private func readIndex(_ path: String) async -> (submodules: Bool, hiddenEdits: Bool)? {
        guard let files = try? await shell.git(["ls-files", "-v", "--stage", "-z"], in: path), files.ok else { return nil }
        var submodules = false, hidden = false
        for line in files.text.split(separator: "\0") {
            guard let tag = line.first, let name = line.split(separator: "\t", maxSplits: 1).last else { continue }
            // Só conta submódulo baixado: o que está vazio não tem trabalho a perder.
            if line.dropFirst(2).hasPrefix("160000 "), FileManager.default.fileExists(atPath: "\(path)/\(name)/.git") { submodules = true }
            // `S` é skip-worktree e minúscula é assume-unchanged. No sparse checkout o arquivo nem está no disco.
            if tag == "S" || tag.isLowercase, FileManager.default.fileExists(atPath: "\(path)/\(name)") { hidden = true }
        }
        return (submodules, hidden)
    }

    func gitDirectory(of path: String) async -> String? {
        guard let result = try? await shell.git(["rev-parse", "--absolute-git-dir"], in: path), result.ok else { return nil }
        return result.trimmed
    }

    static func operationInProgress(_ gitDirectory: String) -> String? {
        let markers = [
            ("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"),
            ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect"),
        ]
        return markers.first { FileManager.default.fileExists(atPath: gitDirectory + "/" + $0.0) }?.1
    }
}
