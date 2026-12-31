import Foundation
import Observation
import Testing
@testable import RondaEngine

/// Repositório descartável com `origin`, pasta principal e uma worktree ligada, tudo em diretório temporário.
final class GitSandbox: Sendable {
    let root: String
    let shell = Shell()
    var repo: String { root + "/repo" }
    var worktree: String { root + "/wt" }
    let branch = "feat/x"

    init(origin: Bool = true) async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        root = base + "/ronda-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/repo", withIntermediateDirectories: true)
        try await git("init", "-q", "-b", "main")
        try write("f.txt", "a\nb\nc\n")
        try write(".gitignore", ".env\nnode_modules/\n")
        try await commitAll("base")
        if origin {
            try await run(["init", "-q", "--bare", "-b", "main", root + "/origin.git"], in: root)
            try await git("remote", "add", "origin", root + "/origin.git")
            try await push()
        }
        try await git("worktree", "add", "-q", worktree, "-b", branch)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    func write(_ name: String, _ text: String, in directory: String? = nil) throws {
        let url = URL(fileURLWithPath: (directory ?? repo) + "/" + name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult func git(_ arguments: String..., in directory: String? = nil) async throws -> String {
        try await run(arguments, in: directory ?? repo)
    }

    func commitAll(_ message: String, in directory: String? = nil) async throws {
        try await run(["add", "-A"], in: directory ?? repo)
        try await run(["commit", "-q", "-m", message], in: directory ?? repo)
    }

    func push() async throws { try await git("push", "-q", "-u", "origin", "main") }

    func squashMerge() async throws {
        try await git("merge", "-q", "--squash", branch)
        try await commitAll("squash")
        try await push()
    }

    @discardableResult private func run(_ arguments: [String], in directory: String) async throws -> String {
        let identity = ["-c", "user.name=Teste", "-c", "user.email=teste@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        let result = try await shell.git(identity + arguments, in: directory)
        guard result.ok else { throw ShellError.launchFailed("git \(arguments.joined(separator: " ")): \(result.errorText)") }
        return result.trimmed
    }

    func entry() async throws -> WorktreeEntry {
        let list = try await shell.git(["worktree", "list", "--porcelain", "-z"], in: repo)
        return WorktreeCollector.parseList(list.text)[1]
    }

    func facts(of stale: WorktreeEntry? = nil, processesInside: Int = 0) async throws -> WorktreeFacts {
        let current = try await entry()
        let reader = WorktreeFactsReader(shell: shell)
        return await reader.read(stale ?? current, base: await reader.baseBranch(of: repo), processesInside: processesInside)
    }

    func state(of stale: WorktreeEntry? = nil, processesInside: Int = 0) async throws -> WorktreeState {
        WorktreeClassifier.classify(try await facts(of: stale, processesInside: processesInside)).state
    }
}

/// Preferências numa pasta temporária: com um nome simples, cada teste deixaria um arquivo em `~/Library/Preferences`.
func testDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: FileManager.default.temporaryDirectory.appendingPathComponent("ronda-teste-" + UUID().uuidString).path))
}

/// Se a tela que leu isto seria avisada da mudança.
@MainActor func warns(_ read: () -> Void, after change: () async throws -> Void) async rethrows -> Bool {
    final class Flag: @unchecked Sendable { var isOn = false }
    let flag = Flag()
    withObservationTracking(read) { flag.isOn = true }
    try await change()
    return flag.isOn
}
