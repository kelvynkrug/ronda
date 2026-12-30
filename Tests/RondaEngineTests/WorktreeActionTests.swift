import Foundation
import Testing
@testable import RondaEngine

/// Worktree já mergeada por squash, com `.env` ignorado, e uma Lixeira de mentira.
private struct Bench {
    let box: GitSandbox
    var actions: WorktreeActions
    let trash: String

    init(tools: [String] = []) async throws {
        box = try await GitSandbox()
        try box.write("f.txt", "a\nmudou\nc\n", in: box.worktree)
        try await box.commitAll("trabalho", in: box.worktree)
        try await box.squashMerge()
        try box.write(".env", "segredo", in: box.worktree)
        let folder = box.root + "/lixeira"
        trash = folder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        actions = WorktreeActions(shell: Shell(tools: Tools(searchPath: tools + ["/opt/homebrew/bin", "/usr/bin", "/bin"].filter { !FileManager.default.fileExists(atPath: $0 + "/docker") })), registries: URL(fileURLWithPath: box.root + "/registros"))
        actions.configDirs = { [] }
        actions.patience = 5
        actions.moveToTrash = { path in
            let place = folder + "/" + (path as NSString).lastPathComponent
            try FileManager.default.moveItem(atPath: path, toPath: place)
            return place
        }
    }

    func collectGarbage() async throws {
        try await box.git("reflog", "expire", "--expire-unreachable=now", "--all")
        try await box.git("gc", "-q", "--prune=now")
    }

    func shown() async throws -> Worktree {
        let facts = try await box.facts(), verdict = WorktreeClassifier.classify(facts)
        return Worktree(path: box.worktree, repository: box.repo, branch: facts.branch, head: facts.head, state: verdict.state, looseFiles: facts.looseFiles ?? 0, ignoredFiles: facts.ignoredFiles, processesInside: 0, isInBase: facts.isInBase, oldCommits: facts.oldCommits.count, folderRefusal: facts.folderRefusal)
    }

    func trashIt() async throws -> TrashedWorktree {
        var last: TrashedWorktree?
        try await actions.trash(actions.check(shown())) { last = $0 }
        return try #require(last)
    }

    var worktrees: Int { get async throws { try await box.git("worktree", "list").split(separator: "\n").count } }
    func attempt(_ plan: TrashedWorktree) async throws { try await actions.trash(plan, save: { _ in }) }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
}

@Suite struct WorktreeActionTests {
    @Test func trashAndRestoreBringEverythingBack() async throws {
        let bench = try await Bench(), log = try await bench.box.git("log", "-g", "--format=%H %gs", "HEAD", in: bench.box.worktree)
        #expect(try await bench.shown().state == .dead)
        let item = try await bench.trashIt()
        #expect(!bench.exists(bench.box.worktree))
        #expect(bench.exists(bench.trash + "/wt/.env"))
        #expect(try await bench.worktrees == 1)
        #expect(try await bench.box.git("rev-parse", bench.box.branch) == item.head)

        try await bench.actions.restore(item)
        #expect(bench.read(bench.box.worktree + "/.env") == "segredo")
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
        #expect(try await bench.box.git("log", "-g", "--format=%H %gs", "HEAD", in: bench.box.worktree) == log)
        #expect(try await bench.shown().state == .dead)
    }

    /// Trabalho fora da main, mas todo em commit: a pasta sai, a branch guarda os commits, e dá para voltar.
    @Test func folderLeavesAndTheBranchKeepsTheWork() async throws {
        let bench = try await Bench()
        try bench.box.write("f.txt", "outra coisa\n", in: bench.box.worktree)
        try await bench.box.commitAll("ainda fora da main", in: bench.box.worktree)
        let shown = try await bench.shown(), head = try await bench.box.git("rev-parse", "HEAD", in: bench.box.worktree)
        #expect(shown.state == .alive && shown.folderRefusal == nil)
        await #expect(throws: ActionError("agora tem commits fora da main")) { try await bench.actions.check(shown) }
        await #expect(throws: ActionError(shown.folderQuestion, needsConfirmation: true)) { try await bench.actions.checkFolder(shown, accepted: nil) }
        #expect(shown.folderQuestion.contains("Vão junto arquivos fora do git: .env."))
        var item: TrashedWorktree?
        try await bench.actions.trash(bench.actions.checkFolder(shown, accepted: shown.folderQuestion)) { item = $0 }
        #expect(!bench.exists(bench.box.worktree))
        #expect(try await bench.box.git("rev-parse", bench.box.branch) == head)
        try await bench.actions.restore(#require(item))
        #expect(try await bench.box.git("rev-parse", "HEAD", in: bench.box.worktree) == head)
        #expect(bench.read(bench.box.worktree + "/.env") == "segredo")
    }

    @Test func folderStaysWhenSomethingIsNotInTheBranch() async throws {
        let bench = try await Bench()
        try bench.box.write("f.txt", "outra coisa\n", in: bench.box.worktree)
        try await bench.box.commitAll("ainda fora da main", in: bench.box.worktree)
        let shown = try await bench.shown()
        try bench.box.write("novo.txt", "x", in: bench.box.worktree)
        await #expect(throws: ActionError("agora tem 1 arquivo solto, confira de novo")) { try await bench.actions.checkFolder(shown, accepted: shown.folderQuestion) }
        try FileManager.default.removeItem(atPath: bench.box.worktree + "/novo.txt")
        // Commit guardado só numa ref da própria worktree some junto com ela.
        let head = try await bench.box.git("rev-parse", "HEAD", in: bench.box.worktree)
        try await bench.box.git("checkout", "-q", "--detach", in: bench.box.worktree)
        try bench.box.write("f.txt", "só aqui\n", in: bench.box.worktree)
        try await bench.box.commitAll("solto", in: bench.box.worktree)
        try await bench.box.git("update-ref", "refs/worktree/guardado", "HEAD", in: bench.box.worktree)
        try await bench.box.git("checkout", "-q", bench.box.branch, in: bench.box.worktree)
        #expect(try await bench.box.git("rev-parse", "HEAD", in: bench.box.worktree) == head)
        await #expect(throws: ActionError(WorktreeFacts.strayRefusal)) { try await bench.actions.checkFolder(shown, accepted: shown.folderQuestion) }
        try await bench.box.git("branch", "salva", "refs/worktree/guardado", in: bench.box.worktree)
        // Um arquivo guardado direto numa ref também só existe ali.
        let blob = try await bench.box.git("rev-parse", "HEAD:f.txt", in: bench.box.worktree)
        try await bench.box.git("update-ref", "refs/worktree/arquivo", blob, in: bench.box.worktree)
        await #expect(throws: ActionError.self) { try await bench.actions.checkFolder(shown, accepted: shown.folderQuestion) }
        try await bench.box.git("update-ref", "-d", "refs/worktree/arquivo", in: bench.box.worktree)
        // Um repositório escondido numa pasta ignorada não aparece no `git status`.
        try await bench.box.git("init", "-q", bench.box.worktree + "/node_modules/outro")
        try bench.box.write("node_modules/.gitignore", "*\n", in: bench.box.worktree)
        await #expect(throws: ActionError("tem outro repositório ou worktree dentro")) { try await bench.actions.checkFolder(shown, accepted: shown.folderQuestion) }
        #expect(bench.exists(bench.box.worktree))
    }

    /// Caso real de 30/12/2026: worktree solta num commit que já está na main.
    @Test func detachedWorktreeAlreadyInMainLeavesAndComesBack() async throws {
        let bench = try await Bench()
        try await bench.box.git("checkout", "-q", "--detach", "origin/main", in: bench.box.worktree)
        let shown = try await bench.shown(), item = try await bench.trashIt()
        #expect(shown.state == .dead && shown.branch == nil && item.branch == nil && !bench.exists(bench.box.worktree))
        #expect(try await bench.worktrees == 1)
        #expect(item.keeper == nil)
        try await bench.actions.restore(item)
        #expect(try await bench.box.git("rev-parse", "HEAD", in: bench.box.worktree) == item.head)
        #expect(try await bench.box.state() == .dead && bench.read(bench.box.worktree + "/.env") == "segredo")
    }

    /// O commit que só o HEAD solto segura some com a pasta, então nem com confirmação ela sai.
    @Test func detachedCommitThatExistsOnlyThereStays() async throws {
        let bench = try await Bench()
        try await bench.box.git("checkout", "-q", "--detach", in: bench.box.worktree)
        try bench.box.write("f.txt", "só aqui\n", in: bench.box.worktree)
        try await bench.box.commitAll("solto", in: bench.box.worktree)
        let shown = try await bench.shown()
        #expect(shown.state == .unknown && shown.folderRefusal == WorktreeFacts.strayRefusal)
        await #expect(throws: ActionError(WorktreeFacts.strayRefusal)) { try await bench.actions.checkFolder(shown, accepted: shown.folderQuestion) }
        // O histórico de uma branch não basta, porque ele expira.
        try await bench.box.git("branch", "guardada", "HEAD", in: bench.box.worktree)
        try await bench.box.git("branch", "-f", "guardada", "main")
        #expect(try await bench.shown().folderRefusal == WorktreeFacts.strayRefusal)
        try await bench.box.git("branch", "-f", "guardada", "HEAD", in: bench.box.worktree)
        let safe = try await bench.shown()
        #expect(safe.folderRefusal == nil && safe.folderQuestion.contains("Os commits continuam no repositório."))
        _ = try await bench.actions.checkFolder(safe, accepted: safe.folderQuestion)
    }

    /// Item gravado por uma versão anterior, sem os campos novos.
    @Test func oldHistoryEntryStillRestores() throws {
        let item = try JSONDecoder().decode(TrashedWorktree.self, from: Data(#"{"repository":"/r","path":"/w","branch":"feat/x","head":"abc","registryName":"w","registryBackup":"/b","trashedPath":"/t"}"#.utf8))
        #expect(item.branch == "feat/x" && item.looseFiles == nil && item.trashedPath == "/t")
    }

    /// Caso real de 30/12/2026: a branch foi refeita, entrou na main e saiu do repositório. No histórico da worktree
    /// ficou a versão de antes, com conteúdo que não está em lugar nenhum. Ela sobrevive a uma limpeza do git.
    @Test func oldCommitsAreKeptThroughGarbageCollection() async throws {
        let bench = try await Bench()
        try bench.box.write("extra.txt", "só na primeira\n", in: bench.box.worktree)
        try await bench.box.commitAll("trabalho", in: bench.box.worktree)
        let old = try await bench.box.git("rev-parse", "HEAD", in: bench.box.worktree)
        try await bench.box.git("rm", "-q", "extra.txt", in: bench.box.worktree)
        try bench.box.write("f.txt", "segunda\n", in: bench.box.worktree)
        try await bench.box.git("commit", "-q", "-a", "--amend", "--no-edit", in: bench.box.worktree)
        try await bench.box.git("checkout", "-q", "--detach", "origin/main", in: bench.box.worktree)
        try await bench.box.git("branch", "-D", bench.box.branch)
        let shown = try await bench.shown()
        #expect(shown.state == .unknown && shown.folderRefusal == nil)
        #expect(shown.oldCommits == 3 && shown.folderQuestion.contains("3 commits antigos, fora de qualquer branch, ficam guardados"))
        await #expect(throws: ActionError.self) { try await bench.actions.check(shown) }
        // A pergunta de uma leitura velha, que não falava dos commits, não vale.
        var stale = shown
        stale.oldCommits = 0
        await #expect(throws: ActionError(shown.folderQuestion, needsConfirmation: true)) { try await bench.actions.checkFolder(stale, accepted: stale.folderQuestion) }

        var item: TrashedWorktree?
        try await bench.actions.trash(bench.actions.checkFolder(shown, accepted: shown.folderQuestion)) { item = $0 }
        try await bench.collectGarbage()
        #expect(try await bench.box.git("show", old + ":extra.txt") == "só na primeira")
        try await bench.actions.restore(#require(item))
        #expect(try await bench.shown().oldCommits == 3)
        #expect(try await bench.box.git("for-each-ref", "refs/ronda").isEmpty)
    }

    /// O que foi preparado para commit e depois mudou no disco só existe no índice.
    @Test(arguments: [false, true]) func stagedContentIsKeptThroughGarbageCollection(deleted: Bool) async throws {
        let bench = try await Bench()
        try bench.box.write("novo.txt", "preparado\n", in: bench.box.worktree)
        try await bench.box.git("add", "novo.txt", in: bench.box.worktree)
        if deleted { try FileManager.default.removeItem(atPath: bench.box.worktree + "/novo.txt") } else { try bench.box.write("novo.txt", "outro\n", in: bench.box.worktree) }
        let shown = try await bench.shown()
        var item: TrashedWorktree?
        try await bench.actions.trash(bench.actions.checkFolder(shown, accepted: shown.folderQuestion)) { item = $0 }
        try await bench.collectGarbage()
        try await bench.actions.restore(#require(item))
        #expect(try await bench.box.git("show", ":novo.txt", in: bench.box.worktree) == "preparado")
    }

    @Test func intentToAddComesBackWithAHealthyRepository() async throws {
        let bench = try await Bench()
        try bench.box.write("novo.txt", "conteúdo\n", in: bench.box.worktree)
        try await bench.box.git("add", "-N", "novo.txt", in: bench.box.worktree)
        let shown = try await bench.shown()
        var item: TrashedWorktree?
        try await bench.actions.trash(bench.actions.checkFolder(shown, accepted: shown.folderQuestion)) { item = $0 }
        try await bench.collectGarbage()
        try await bench.actions.restore(#require(item))
        try await bench.collectGarbage()
        #expect(bench.read(bench.box.worktree + "/novo.txt") == "conteúdo\n")
    }

    @Test func conflictLeftByAStashIsRefusedUpFront() async throws {
        let bench = try await Bench()
        try bench.box.write("f.txt", "um\n", in: bench.box.worktree)
        try await bench.box.git("stash", "-q", in: bench.box.worktree)
        try bench.box.write("f.txt", "dois\n", in: bench.box.worktree)
        try await bench.box.commitAll("dois", in: bench.box.worktree)
        _ = try? await bench.box.git("stash", "pop", "-q", in: bench.box.worktree)
        #expect(try await bench.shown().folderRefusal == "tem conflito não resolvido")
    }

    /// Com HEAD solto, a branch que segurava o commit pode sumir enquanto a pasta está na Lixeira.
    @Test func detachedCommitSurvivesWithoutItsBranch() async throws {
        let bench = try await Bench()
        try bench.box.write("f.txt", "outra coisa\n", in: bench.box.worktree)
        try await bench.box.commitAll("ainda fora da main", in: bench.box.worktree)
        try await bench.box.git("checkout", "-q", "--detach", in: bench.box.worktree)
        let shown = try await bench.shown()
        var item: TrashedWorktree?
        try await bench.actions.trash(bench.actions.checkFolder(shown, accepted: shown.folderQuestion)) { item = $0 }
        try await bench.box.git("branch", "-D", bench.box.branch)
        try await bench.collectGarbage()
        try await bench.actions.restore(#require(item))
        #expect(bench.read(bench.box.worktree + "/f.txt") == "outra coisa\n")
    }

    /// Stash some num `git stash drop`, então não guarda commit de ninguém.
    @Test func stashIsNotASafePlace() async throws {
        let bench = try await Bench()
        try await bench.box.git("checkout", "-q", "--detach", in: bench.box.worktree)
        try bench.box.write("f.txt", "só aqui\n", in: bench.box.worktree)
        try await bench.box.commitAll("solto", in: bench.box.worktree)
        try bench.box.write("f.txt", "sujo\n", in: bench.box.worktree)
        try await bench.box.git("stash", "-q", in: bench.box.worktree)
        #expect(try await bench.shown().folderRefusal == WorktreeFacts.strayRefusal)
    }

    /// Com arquivos soltos a pasta inteira vai para a Lixeira, depois da pergunta, e volta igual.
    @Test func looseFilesGoAlongAndComeBack() async throws {
        let bench = try await Bench()
        try bench.box.write("f.txt", "mexido\n", in: bench.box.worktree)
        try bench.box.write("novo/a.txt", "novo", in: bench.box.worktree)
        let shown = try await bench.shown(), before = try await bench.box.git("status", "--porcelain", in: bench.box.worktree)
        #expect(shown.state == .uncommitted && shown.folderQuestion.contains("2 arquivos sem commit vão junto"))
        await #expect(throws: ActionError.self) { try await bench.actions.check(shown) }
        await #expect(throws: ActionError(shown.folderQuestion, needsConfirmation: true)) { try await bench.actions.checkFolder(shown, accepted: nil) }
        let plan = try await bench.actions.checkFolder(shown, accepted: shown.folderQuestion)
        // Um arquivo criado entre a conferência e a mudança desfaz tudo.
        try bench.box.write("tarde.txt", "x", in: bench.box.worktree)
        await #expect(throws: NothingChanged.self) { try await bench.attempt(plan) }
        try FileManager.default.removeItem(atPath: bench.box.worktree + "/tarde.txt")
        var item: TrashedWorktree?
        try await bench.actions.trash(bench.actions.checkFolder(shown, accepted: shown.folderQuestion)) { item = $0 }
        #expect(!bench.exists(bench.box.worktree) && bench.read(bench.trash + "/wt/novo/a.txt") == "novo")
        try await bench.actions.restore(#require(item))
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == before)
    }

    @Test func anotherWorktreeWithMissingFolderKeepsItsRegistry() async throws {
        let bench = try await Bench(), other = bench.box.root + "/zexterna"
        try await bench.box.git("worktree", "add", "-q", other, "-b", "externa")
        try FileManager.default.moveItem(atPath: other, toPath: other + "-desmontada")
        _ = try await bench.trashIt()
        #expect(try await bench.box.git("worktree", "list").contains("externa"))
    }

    @Test func refusesWhatChangedSinceTheScreen() async throws {
        let bench = try await Bench(), shown = try await bench.shown()
        try bench.box.write("novo.txt", "x", in: bench.box.worktree)
        await #expect(throws: ActionError("agora tem 1 arquivo solto")) { try await bench.actions.check(shown) }
        try await bench.box.commitAll("mais", in: bench.box.worktree)
        await #expect(throws: ActionError("agora tem commits fora da main")) { try await bench.actions.check(shown) }
        try await bench.box.squashMerge()
        await #expect(throws: ActionError("a branch mudou, confira de novo")) { try await bench.actions.check(shown) }
    }

    @Test func refusesIgnoredFilesTheUserDidNotSee() async throws {
        let bench = try await Bench()
        var shown = try await bench.shown()
        shown.ignoredFiles = []
        await #expect(throws: ActionError("há arquivos ignorados novos, confira de novo")) { try await bench.actions.check(shown) }
    }

    @Test func refusesWithAProcessInsideAndWaitsForOnePassingBy() async throws {
        let bench = try await Bench(), shown = try await bench.shown()
        // Fora da árvore dos testes, como estaria um processo de outro programa.
        func detached(_ seconds: Int) async throws {
            _ = try await bench.box.shell.run(path: "/bin/sh", ["-c", "(exec /bin/sleep \(seconds)) >/dev/null 2>&1 &"], cwd: bench.box.worktree)
        }
        try await detached(1)
        _ = try await bench.actions.check(shown)
        try await detached(20)
        await #expect(throws: ActionError("há processo aberto nela: sleep")) { try await bench.actions.check(shown) }
    }

    @Test func putsTheFolderBackWhenSomethingEntersDuringTheMove() async throws {
        var bench = try await Bench()
        let plan = try await bench.actions.check(bench.shown()), move = bench.actions.moveToTrash
        bench.actions.moveToTrash = { path in
            try Data("na última hora".utf8).write(to: URL(fileURLWithPath: path + "/novo.txt"))
            return try move(path)
        }
        let fixedBench = bench
        await #expect(throws: NothingChanged.self) { try await fixedBench.attempt(plan) }
        #expect(bench.exists(bench.box.worktree + "/novo.txt"))
        #expect(try await bench.worktrees == 2)
        #expect(!bench.exists(plan.registryBackup))
    }

    @Test func restoreNeverTouchesTheRegistryOfANewerWorktree() async throws {
        let bench = try await Bench(), item = try await bench.trashIt(), newer = bench.box.root + "/outra/wt"
        try await bench.box.git("worktree", "add", "-q", newer, "-b", "nova")
        try bench.box.write("solto.txt", "x", in: newer)
        #expect(bench.exists(bench.box.repo + "/.git/worktrees/" + item.registryName))
        try await bench.actions.restore(item)
        #expect(try await bench.box.git("symbolic-ref", "--short", "HEAD", in: newer) == "nova")
        #expect(try await bench.box.git("symbolic-ref", "--short", "HEAD", in: bench.box.worktree) == bench.box.branch)
        #expect(try await bench.box.git("status", "--porcelain", in: newer) == "?? solto.txt")
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
        #expect(try await bench.worktrees == 3)
    }

    @Test func restoreRefusesAnotherFolderInTheSamePlaceOfTheTrash() async throws {
        let bench = try await Bench(), item = try await bench.trashIt(), place = try #require(item.trashedPath)
        try FileManager.default.moveItem(atPath: place, toPath: place + "-antiga")
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        await #expect(throws: ActionError("a pasta não está mais na Lixeira")) { try await bench.actions.restore(item) }
        #expect(!bench.exists(bench.box.worktree))
    }

    @Test func restoreRespectsWhatHappenedToTheBranch() async throws {
        let bench = try await Bench(), item = try await bench.trashIt()
        try await bench.box.git("worktree", "add", "-q", bench.box.root + "/x", bench.box.branch)
        await #expect(throws: ActionError("a branch feat/x está aberta em outra pasta")) { try await bench.actions.restore(item) }
        try await bench.box.git("worktree", "remove", bench.box.root + "/x")
        try await bench.box.git("branch", "-f", bench.box.branch, "main")
        await #expect(throws: ActionError("a branch feat/x mudou depois. A pasta continua na Lixeira")) { try await bench.actions.restore(item) }
        try await bench.box.git("branch", "-D", bench.box.branch)
        try await bench.actions.restore(item)
        #expect(try await bench.box.git("rev-parse", bench.box.branch) == item.head)
    }

    /// Se o app cair logo depois de mover, o registro ainda está no repositório e não existe cópia.
    @Test func restoreWorksWhenTheActionStoppedHalfway() async throws {
        let bench = try await Bench()
        var item = try await bench.actions.check(bench.shown())
        let fixedItem = item
        // Caiu antes de mover: está tudo no lugar, e restaurar não mexe em nada.
        try await bench.actions.restore(fixedItem)
        #expect(bench.read(bench.box.worktree + "/.env") == "segredo")
        #expect(try await bench.worktrees == 2)
        #expect(HistoryEntry(title: "", detail: "", undo: .restoreWorktree(item)).project == (bench.box.repo as NSString).lastPathComponent)
        item.trashedPath = try bench.actions.moveToTrash(item.path)
        let place = try #require(item.trashedPath)
        item.fileNumber = (try FileManager.default.attributesOfItem(atPath: place)[.systemFileNumber] as? NSNumber)?.uint64Value
        try await bench.actions.restore(item)
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
    }

    // MARK: achados das revisões de 30/12/2026

    /// `git worktree remove` apagaria a pasta, porque para ele arquivo ignorado não conta.
    @Test func folderThatComesBackDuringTheActionIsNeverDeleted() async throws {
        let bench = try await Bench(), plan = try await bench.actions.check(bench.shown())
        try await bench.actions.trash(plan) { item in
            try FileManager.default.copyItem(atPath: try #require(item.trashedPath), toPath: item.path)
        }
        #expect(bench.read(bench.box.worktree + "/.env") == "segredo")
        #expect(bench.read(bench.trash + "/wt/.env") == "segredo")
    }

    @Test func pruneFromAnotherProcessDoesNotBreakTheRollback() async throws {
        var bench = try await Bench()
        let plan = try await bench.actions.check(bench.shown()), move = bench.actions.moveToTrash, registries = bench.box.repo + "/.git/worktrees"
        bench.actions.moveToTrash = { path in
            try Data("na última hora".utf8).write(to: URL(fileURLWithPath: path + "/novo.txt"))
            let place = try move(path)
            // Era a única worktree: o `git worktree prune` leva a pasta de registros inteira.
            try FileManager.default.removeItem(atPath: registries)
            return place
        }
        let fixedBench = bench
        await #expect(throws: NothingChanged.self) { try await fixedBench.attempt(plan) }
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "?? novo.txt")
    }

    @Test func restoreWorksAfterACrashFollowedByPrune() async throws {
        let bench = try await Bench(), plan = try await bench.actions.check(bench.shown())
        // Mesmo estado em disco de uma queda logo depois de mover: cópia do registro feita, pasta na Lixeira.
        var item = plan
        try await bench.actions.trash(plan) { item = $0 }
        #expect(try await bench.worktrees == 1)
        try await bench.actions.restore(item)
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
    }

    /// Queda entre mover e anotar o lugar, `prune` depois, e a pasta trazida de volta pelo Finder.
    @Test func restoreFixesTheRegistryWithoutKnowingWhereTheFolderWas() async throws {
        let bench = try await Bench(), plan = try await bench.actions.check(bench.shown())
        var place = ""
        try await bench.actions.trash(plan) { place = $0.trashedPath ?? "" }
        #expect(plan.trashedPath == nil)
        await #expect(throws: ActionError("a ação foi interrompida, procure wt na Lixeira")) { try await bench.actions.restore(plan) }
        try FileManager.default.moveItem(atPath: place, toPath: plan.path)
        try await bench.actions.restore(plan)
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
    }

    @Test func restoreRefusesWhenGitHasAnotherWorktreeInThatPlace() async throws {
        let bench = try await Bench(), item = try await bench.trashIt()
        try await bench.box.git("worktree", "add", "-q", bench.box.worktree, "-b", "nova", item.head)
        try FileManager.default.removeItem(atPath: bench.box.worktree)
        await #expect(throws: ActionError("o git já registra outra worktree no lugar dela")) { try await bench.actions.restore(item) }
        #expect(bench.exists(bench.trash + "/wt/.env"))
    }

    @Test func putBackInFinderOnlyNeedsTheRegistry() async throws {
        let bench = try await Bench(), item = try await bench.trashIt(), place = try #require(item.trashedPath)
        try FileManager.default.moveItem(atPath: place, toPath: item.path)
        try await bench.box.git("branch", "-f", bench.box.branch, "main")
        await #expect(throws: ActionError("a branch feat/x mudou depois")) { try await bench.actions.restore(item) }
        try await bench.box.git("branch", "-f", bench.box.branch, item.head)
        try await bench.actions.restore(item)
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
        #expect(try await bench.worktrees == 2)
    }

    @Test func waitsForAnswerWhenDockerHangs() async throws {
        let tools = FileManager.default.temporaryDirectory.path + "/ronda-docker-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tools) }
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: URL(fileURLWithPath: tools + "/docker"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tools + "/docker")
        var hung = try await Bench(tools: [tools])
        hung.actions.dockerTimeout = 1
        let bench = hung, shown = try await bench.shown()
        #expect(bench.actions.shell.tools.path(.docker) != nil)
        await #expect(throws: ActionError("o Docker não respondeu, e uma stack pode estar usando a pasta")) { try await bench.actions.check(shown) }
    }
}

@Suite struct ActionFlowTests {
    @Test func historyFollowsTheActionAndItsUndo() async throws {
        let bench = try await Bench(), history = History(directory: URL(fileURLWithPath: bench.box.root + "/dados"))
        let actions = Actions(history: history, worktrees: bench.actions)
        let entry = try await actions.perform(.worktree(bench.shown()), accepted: nil) { _ in }
        #expect(entry.state == .done && entry.title == "feat/x")
        guard case .restoreWorktree(let saved) = try await history.entries().first?.undo else { Issue.record("sem dados para restaurar"); return }
        #expect(saved.trashedPath == bench.trash + "/wt")
        _ = try await actions.undo(entry)
        #expect(try await history.entries().map(\.state) == [.undone])
        #expect(bench.exists(bench.box.worktree))
    }

    @Test func nothingRunsWhenTheHistoryCannotBeWritten() async throws {
        let bench = try await Bench(), folder = bench.box.root + "/dados"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: URL(fileURLWithPath: folder + "/historico.json"))
        let actions = Actions(history: History(directory: URL(fileURLWithPath: folder)), worktrees: bench.actions)
        await #expect(throws: ActionError("não foi possível gravar o histórico, nada foi feito")) { try await actions.perform(.worktree(bench.shown()), accepted: nil, progress: { _ in }) }
        #expect(bench.exists(bench.box.worktree))
    }

    @Test func undoWaitsForTheActionAndRunsOnlyOnce() async throws {
        let bench = try await Bench(), actions = Actions(history: History(directory: URL(fileURLWithPath: bench.box.root + "/dados")), worktrees: bench.actions)
        var running = HistoryEntry(title: "x", detail: "", undo: .restoreWorktree(try await bench.trashIt()))
        try await actions.history.add(running)
        let first = running
        await #expect(throws: ActionError("a ação ainda está em curso")) { try await actions.undo(first) }
        #expect(!running.canUndo)
        running.state = .done
        try await actions.history.update(running)
        // A linha do item e o histórico oferecem o mesmo desfazer.
        async let one = try? actions.undo(first)
        async let two = try? actions.undo(first)
        #expect(await [one, two].compactMap(\.self).count == 1)
        await #expect(throws: ActionError("isto já foi desfeito")) { try await actions.undo(first) }
        #expect(try await bench.box.git("status", "--porcelain", in: bench.box.worktree) == "")
    }
}
