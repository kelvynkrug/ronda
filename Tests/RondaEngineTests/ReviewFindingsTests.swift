import Foundation
import Testing
@testable import RondaEngine

/// Casos em que apagar a worktree perderia trabalho que o `git status` não mostra.
@Suite struct HiddenWorkTests {
    @Test(arguments: ["--skip-worktree", "--assume-unchanged"]) func editHiddenFromStatus(flag: String) async throws {
        let box = try await GitSandbox()
        try await box.git("update-index", flag, "f.txt", in: box.worktree)
        try box.write("f.txt", "editado", in: box.worktree)
        #expect(try await box.state() == .unknown)
    }

    @Test func sparseCheckoutIsNotHiddenWork() async throws {
        let box = try await GitSandbox()
        try await box.git("update-index", "--skip-worktree", "f.txt", in: box.worktree)
        try FileManager.default.removeItem(atPath: box.worktree + "/f.txt")
        #expect(try await box.state() == .empty)
    }

    @Test func nestedWorktreeInIgnoredFolder() async throws {
        let box = try await GitSandbox()
        try box.write(".git/info/exclude", ".claude/\n")
        try await box.git("worktree", "add", "-q", box.worktree + "/.claude/worktrees/n", "-b", "feat/n")
        #expect(try await box.state() == .unknown)
    }

    @Test func nestedCloneInIgnoredFolder() async throws {
        let box = try await GitSandbox()
        try box.write(".git/info/exclude", "vendor/\n")
        try box.write("vendor/lib/.git/HEAD", "x", in: box.worktree)
        #expect(try await box.state() == .unknown)
    }

    @Test func commitLeftOnDetachedHead() async throws {
        let box = try await GitSandbox()
        try await box.git("checkout", "-q", "--detach", in: box.worktree)
        try box.write("solto.txt", "x", in: box.worktree)
        try await box.commitAll("destacado", in: box.worktree)
        try await box.git("checkout", "-q", box.branch, in: box.worktree)
        #expect(try await box.state() == .unknown)
    }

    /// Emendar um commit deixa o antigo no reflog da branch, que sobrevive à pasta.
    @Test func amendedCommitIsNotLostWork() async throws {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nb\nc\nd\n", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try await box.git("commit", "-q", "--amend", "-m", "feat emendado", in: box.worktree)
        try await box.squashMerge()
        #expect(try await box.state() == .dead)
    }

    @Test func commitMadeAfterListing() async throws {
        let box = try await GitSandbox()
        let stale = try await box.entry()
        try box.write("novo.txt", "x", in: box.worktree)
        try await box.commitAll("depois da listagem", in: box.worktree)
        #expect(try await box.state(of: stale) == .alive)
    }

    @Test func classificationDoesNotWriteToRepository() async throws {
        let box = try await GitSandbox()
        try box.write("novo.txt", "x", in: box.worktree)
        try await box.commitAll("feat", in: box.worktree)
        try box.write("main.txt", "x")
        try await box.commitAll("main")
        try await box.push()
        let before = try await box.git("count-objects")
        #expect(try await box.state() == .alive)
        #expect(try await box.git("count-objects") == before)
    }

    @Test func ambiguousBuildFoldersAreReported() {
        for path in ["out/", "dist/", "build/relatorio.md", "coverage/", "notas.log"] { #expect(WorktreeFactsReader.isRelevantIgnored(path)) }
        for path in ["node_modules/", ".next/", "a/__pycache__/"] { #expect(!WorktreeFactsReader.isRelevantIgnored(path)) }
    }

    @Test func processMatchesWorktreeWithDifferentCase() async throws {
        let box = try await GitSandbox()
        try FileManager.default.createDirectory(atPath: box.root + "/Pasta", withIntermediateDirectories: true)
        try await box.git("worktree", "add", "-q", box.root + "/pasta/w", "-b", "feat/w")
        let collector = WorktreeCollector(shell: box.shell, disk: DiskUsage(shell: box.shell, cacheURL: URL(fileURLWithPath: box.root + "/cache.json")))
        let (repositories, _) = await collector.repositories(roots: [box.root])
        let worktrees = await collector.collect(repositories, cwds: [PathMatch.canonical(box.root) + "/Pasta/w"])
        #expect(worktrees.first { $0.branch == "feat/w" }?.processesInside == 1)
    }
}

@Suite struct LeakAndMatchTests {
    private func name(_ arguments: String...) -> String {
        SessionCollector.displayName(of: ProcessSample(pid: 1, parent: 1, path: arguments[0], arguments: arguments, cwd: nil, startedAt: Date(), memoryBytes: 0))
    }

    @Test func displayNameNeverCarriesInlineCodeOrCredentials() {
        #expect(name("python3", "-c", "key='sk-123'") == "python3")
        #expect(name("node", "--eval", "fetch('x?k=sk-123')") == "node")
        #expect(name("uvx", "--from", "git+https://user:ghp_x@github.com/a/b", "tool") == "uvx")
        #expect(name("node", "--api-key", "sk-123") == "node")
        #expect(name("node", "servidor.js", "-p", "3000") == "servidor")
    }

    @Test func stackWithForeignPathIsNotMatchedByName() {
        let grouper = ProjectGrouper(repositories: [Repository(path: "/p/a/api", linked: [])], roots: ["/p"])
        #expect(grouper.project(for: DockerStack(name: "api", path: "/outro/api", containers: [])) == nil)
    }

    @Test(arguments: [["codex", "app-server"], ["codex", "-c", "x=1", "mcp-server"], ["claude", "mcp", "serve"], ["claude", "daemon", "run"]])
    func serversAreNotSessions(arguments: [String]) {
        let process = ProcessSample(pid: 1, parent: 1, path: arguments[0], arguments: arguments, cwd: nil, startedAt: Date(), memoryBytes: 0)
        #expect(SessionCollector.agent(of: process) == nil)
    }
}
