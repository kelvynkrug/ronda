import Foundation
import Testing
@testable import RondaEngine

@Suite struct WorktreeStateTests {
    @Test func repositoryConfigurationDoesNotRunItsMonitor() async throws {
        let box = try await GitSandbox()
        let mark = box.root + "/rodou"
        try box.write("monitor.sh", "#!/bin/sh\ntouch '\(mark)'\n", in: box.root)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.root + "/monitor.sh")
        try await box.git("config", "core.fsmonitor", box.root + "/monitor.sh")
        #expect(try await box.shell.git(["status", "--porcelain"], in: box.worktree).ok)
        #expect(!FileManager.default.fileExists(atPath: mark))
    }

    @Test func newBranchIsEmpty() async throws {
        let box = try await GitSandbox()
        #expect(try await box.state() == .empty)
        #expect(try await box.state(processesInside: 1) == .alive)
    }

    @Test func unmergedCommitIsAlive() async throws {
        let box = try await GitSandbox()
        try box.write("novo.txt", "x", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        #expect(try await box.state() == .alive)
    }

    @Test func squashMergedIsDead() async throws {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nb\nc\nd\n", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try await box.squashMerge()
        #expect(try await box.state() == .dead)
        #expect(try await box.state(processesInside: 2) == .doneInUse)
    }

    @Test func fastForwardMergedIsDead() async throws {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nb\nc\nd\n", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try await box.git("merge", "-q", "--ff-only", box.branch)
        try await box.push()
        #expect(try await box.state() == .dead)
    }

    @Test func mergedOnlyInLocalMainIsAlive() async throws {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nb\nc\nd\n", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try await box.git("merge", "-q", "--ff-only", box.branch)
        #expect(try await box.state() == .alive)
    }

    @Test func commitAfterMergeIsAlive() async throws {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nb\nc\nd\n", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try await box.squashMerge()
        try box.write("depois.txt", "x", in: box.worktree)
        try await box.commitAll("depois do merge", in: box.worktree)
        #expect(try await box.state() == .alive)
    }

    /// Com a main mexendo no mesmo trecho depois do squash, só o PR consegue dizer que acabou.
    @Test func squashThenMainMovedNeedsPullRequest() async throws {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nb\nc\nd\n", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try await box.squashMerge()
        try box.write("f.txt", "a\nb\nc\nd2\n")
        try await box.commitAll("main no mesmo trecho")
        try await box.push()
        var facts = try await box.facts()
        #expect(facts.contentIsInBase == false)
        #expect(WorktreeClassifier.classify(facts).state == .alive)
        facts.mergedPullRequest = MergedPullRequest(number: 7)
        #expect(WorktreeClassifier.classify(facts).state == .dead)
    }

    @Test(arguments: ["novo.txt", "f.txt"]) func looseFileIsUncommitted(name: String) async throws {
        let box = try await GitSandbox()
        try box.write(name, "mudou", in: box.worktree)
        #expect(try await box.state() == .uncommitted)
    }

    @Test func untrackedFilesCountEvenWhenHiddenByConfig() async throws {
        let box = try await GitSandbox()
        try await box.git("config", "status.showUntrackedFiles", "no")
        try box.write("novo.txt", "x", in: box.worktree)
        #expect(try await box.state() == .uncommitted)
    }

    @Test func lockedAndRebasingAreUnknown() async throws {
        // Sem branch, mas no commit da main: não há nada nela que se perca.
        let detached = try await GitSandbox()
        try await detached.git("checkout", "-q", "--detach", in: detached.worktree)
        #expect(try await detached.state() == .dead)

        let locked = try await GitSandbox()
        try await locked.git("worktree", "lock", locked.worktree)
        #expect(try await locked.state() == .unknown)

        let merging = try await GitSandbox()
        let gitDir = try await merging.git("rev-parse", "--absolute-git-dir", in: merging.worktree)
        try merging.write("MERGE_HEAD", "x", in: gitDir)
        #expect(try await merging.state() == .unknown)
    }

    @Test func withoutOriginOrFolderIsUnknown() async throws {
        let box = try await GitSandbox(origin: false)
        #expect(try await box.state() == .unknown)
        try FileManager.default.removeItem(atPath: box.worktree)
        #expect(try await box.facts().missing)
    }

    @Test func onlyPopulatedSubmoduleIsUnknown() async throws {
        let box = try await GitSandbox()
        let head = try await box.git("rev-parse", "HEAD")
        try await box.git("update-index", "--add", "--cacheinfo", "160000,\(head),sub", in: box.worktree)
        try FileManager.default.createDirectory(atPath: box.worktree + "/sub", withIntermediateDirectories: true)
        #expect(try await box.facts().hasSubmodules == false)
        try box.write("sub/.git", "gitdir: x", in: box.worktree)
        #expect(try await box.facts().hasSubmodules == true)
    }

    @Test func reportsIgnoredFilesWorthKeeping() async throws {
        let box = try await GitSandbox()
        try box.write(".env", "SEGREDO", in: box.worktree)
        try box.write("node_modules/a/index.js", "x", in: box.worktree)
        let facts = try await box.facts()
        #expect(facts.ignoredFiles == [".env"])
        #expect(facts.looseFiles == 0)
    }

    /// Qualquer leitura que falhe tem de cair em `unknown`, nunca em estado descartável.
    @Test func failedReadsAreNeverDisposable() {
        let readable = WorktreeFacts(baseBranch: "origin/main", looseFiles: 0, headIsAncestorOfBase: true)
        #expect(WorktreeClassifier.classify(readable).state == .empty)
        var f = readable; f.looseFiles = nil
        #expect(WorktreeClassifier.classify(f).state == .unknown)
        f = readable; f.hasSubmodules = nil
        #expect(WorktreeClassifier.classify(f).state == .unknown)
        f = readable; f.headIsAncestorOfBase = nil
        #expect(WorktreeClassifier.classify(f).state == .unknown)
        f = readable; f.headIsAncestorOfBase = false
        #expect(WorktreeClassifier.classify(f).state == .unknown)
    }
}

@Suite struct WorktreeParsingTests {
    @Test func porcelainList() {
        let text = "worktree /r\0HEAD a1\0branch refs/heads/main\0\0"
            + "worktree /tmp/com espaço\0HEAD b2\0detached\0locked motivo\0\0"
            + "worktree /sumiu\0HEAD c3\0branch refs/heads/feat/x\0prunable gitdir\0\0"
        let list = WorktreeCollector.parseList(text)
        #expect(list.map(\.path) == ["/r", "/tmp/com espaço", "/sumiu"])
        #expect(list[1].detached && list[1].locked && list[1].branch == nil)
        #expect(list[2].branch == "feat/x" && list[2].prunable)
    }

    @Test func statusCountsRenameOnce() {
        let parsed = WorktreeFactsReader.parseStatus("R  novo\0velho\0 M b\0?? c\0!! .env\0")
        #expect(parsed.loose == 3)
        #expect(parsed.ignored == [".env"])
    }

    @Test func discoverySkipsLinkedWorktreesAndStopsAtDepth() async throws {
        let box = try await GitSandbox()
        #expect(WorktreeCollector.discover(roots: [box.root]) == [box.repo])
        #expect(WorktreeCollector.discover(roots: [box.root], depth: 0).isEmpty)
    }

    @Test func failedFetchIsExplainedInPlainWords() {
        #expect(FetchPolicy.reason("remote: Repository not found.\nfatal: repository 'https://x/' not found") == "o repositório não existe mais no endereço configurado, ou sua conta não tem acesso a ele")
        #expect(FetchPolicy.reason("ssh: Could not resolve hostname github.com") == "sem conexão com o servidor do git")
        #expect(FetchPolicy.reason("algo novo\nlinha 2") == "não foi possível atualizar (algo novo linha 2)")
    }

    @Test func fetchRunsOncePerWindow() async throws {
        let box = try await GitSandbox()
        let policy = FetchPolicy(shell: box.shell)
        #expect(await policy.fetchIfNeeded(box.repo) == .fetched)
        #expect(await policy.fetchIfNeeded(box.repo) == .recent)
        #expect(FetchPolicy.lastFetch(of: box.repo) != nil)
        #expect(await policy.fetchIfNeeded(box.repo, now: Date().addingTimeInterval(601)) == .fetched)
    }
}
