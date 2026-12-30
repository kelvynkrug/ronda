import Foundation
import Testing
@testable import RondaEngine

@Suite struct LostWorkTests {
    /// Commits criados com HEAD destacado por comandos que não são `git commit`.
    @Test(arguments: ["merge", "revert", "am"]) func commitCreatedOnDetachedHead(command: String) async throws {
        let box = try await GitSandbox()
        try await box.git("checkout", "-q", "-b", "outra")
        try box.write("outra.txt", "x")
        try await box.commitAll("outra")
        try await box.git("checkout", "-q", "main")
        try await box.git("checkout", "-q", "--detach", in: box.worktree)
        switch command {
        case "merge": try await box.git("merge", "-q", "--no-ff", "-m", "junta", "outra", in: box.worktree)
        case "revert": try await box.git("revert", "--no-edit", "HEAD", in: box.worktree)
        default:
            try await box.git("format-patch", "-q", "-1", "outra", "-o", box.root + "/patches")
            // `--signoff` muda a mensagem: no mesmo segundo, o commit sairia idêntico ao da outra branch.
            try await box.git("am", "-q", "--signoff", box.root + "/patches/0001-outra.patch", in: box.worktree)
        }
        try await box.git("checkout", "-q", box.branch, in: box.worktree)
        #expect(try await box.state() == .unknown)
    }

    @Test func withoutHeadHistoryIsUnknown() async throws {
        let box = try await GitSandbox()
        let gitDir = try await box.git("rev-parse", "--absolute-git-dir", in: box.worktree)
        try FileManager.default.removeItem(atPath: gitDir + "/logs/HEAD")
        #expect(try await box.state() == .unknown)
    }

    @Test func deinitializedSubmoduleIsUnknown() async throws {
        let box = try await GitSandbox()
        let gitDir = try await box.git("rev-parse", "--absolute-git-dir", in: box.worktree)
        try box.write("modules/lib/HEAD", "x", in: gitDir)
        #expect(try await box.state() == .unknown)
    }

    @Test(arguments: ["priv/a/b/c/d/e/f/g/.git/HEAD", ".cache/clone/.git/HEAD", "node_modules/pacote/.git/HEAD"])
    func repositoryAnywhereInside(path: String) async throws {
        let box = try await GitSandbox()
        try box.write(".git/info/exclude", "priv/\n.cache/\n")
        try box.write(path, "x", in: box.worktree)
        #expect(try await box.state() == .unknown)
    }

    @Test func bareRepositoryInside() async throws {
        let box = try await GitSandbox()
        try box.write(".git/info/exclude", "priv/\n")
        try await box.git("init", "-q", "--bare", box.worktree + "/priv/copia.git")
        #expect(try await box.state() == .unknown)
    }

    /// O SwiftPM guarda clones das dependências em `.build`, que se recriam sozinhos.
    @Test func downloadedDependenciesAreNotRepositories() async throws {
        let box = try await GitSandbox()
        try box.write(".git/info/exclude", ".build/\n")
        try box.write(".build/checkouts/lib/.git/HEAD", "x", in: box.worktree)
        try await box.git("init", "-q", "--bare", box.worktree + "/.build/repositories/lib-1")
        try box.write(".build/index-build/checkouts/lib/.git/HEAD", "x", in: box.worktree)
        #expect(try await box.state() == .empty)
    }

    @Test func unreadableFolderIsUnknown() async throws {
        let box = try await GitSandbox()
        try box.write("node_modules/fechada/a", "x", in: box.worktree)
        let closed = box.worktree + "/node_modules/fechada"
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        #expect(try await box.state() == .unknown)
    }

    /// Reescrever commits na própria branch não pode virar alarme.
    @Test func rebasedBranchIsStillDead() async throws {
        let box = try await GitSandbox()
        for name in ["um", "fixup! um"] {
            try box.write(name, name, in: box.worktree)
            try await box.commitAll(name, in: box.worktree)
        }
        try box.write("main.txt", "x")
        try await box.commitAll("main")
        try await box.git("-c", "sequence.editor=true", "rebase", "-q", "-i", "--autosquash", "main", in: box.worktree)
        try await box.squashMerge()
        #expect(try await box.state() == .dead)
    }

    /// Conflito resolvido à mão num rebase com HEAD destacado: a resolução só existe no histórico do HEAD.
    @Test func rebaseOnDetachedHeadIsLostWork() async throws {
        let box = try await GitSandbox()
        try await box.git("checkout", "-q", "-b", "outra")
        try box.write("f.txt", "outra\n")
        try await box.commitAll("outra")
        try await box.git("checkout", "-q", "main")
        try box.write("f.txt", "main\n")
        try await box.commitAll("main")
        try await box.git("checkout", "-q", "--detach", "outra", in: box.worktree)
        _ = try? await box.git("rebase", "-q", "main", in: box.worktree)
        try box.write("f.txt", "resolvido\n", in: box.worktree)
        try await box.git("add", "f.txt", in: box.worktree)
        try await box.git("-c", "core.editor=true", "rebase", "--continue", in: box.worktree)
        try await box.git("checkout", "-q", box.branch, in: box.worktree)
        #expect(try await box.state() == .unknown)
        // A resolução ficou para trás: dá para apagar com pergunta, e ela é guardada.
        #expect(try await box.facts().oldCommits.isEmpty == false)
    }

    @Test func mergeOfBranchNamedRebaseIsLostWork() async throws {
        let box = try await GitSandbox()
        try await box.git("checkout", "-q", "-b", "fix/rebase-bug")
        try box.write("outra.txt", "x")
        try await box.commitAll("outra")
        try await box.git("checkout", "-q", "main")
        try await box.git("checkout", "-q", "--detach", in: box.worktree)
        try await box.git("merge", "-q", "--no-ff", "-m", "junta", "fix/rebase-bug", in: box.worktree)
        try await box.git("checkout", "-q", box.branch, in: box.worktree)
        #expect(try await box.state() == .unknown)
    }

    /// `git pull` com rebase registra os passos como `pull (pick)`.
    @Test func pullWithRebaseIsNotLostWork() async throws {
        let box = try await GitSandbox()
        for name in ["um", "dois"] {
            try box.write(name, name, in: box.worktree)
            try await box.commitAll(name, in: box.worktree)
        }
        for name in ["main-1", "main-2"] {
            try box.write(name, name)
            try await box.commitAll(name)
            try await box.push()
            try await box.git("-c", "pull.rebase=true", "pull", "-q", "origin", "main", in: box.worktree)
        }
        try await box.squashMerge()
        #expect(try await box.state() == .dead)
    }

    @Test func fileNamedHeadIsNotARepository() async throws {
        let box = try await GitSandbox()
        try box.write(".git/info/exclude", "priv/\n")
        try box.write("priv/HEAD", "x", in: box.worktree)
        #expect(try await box.state() == .empty)
    }

    /// Troca o git por um que interfere no meio da leitura.
    private func shell(_ box: GitSandbox, onArgument argument: String, _ action: String) throws -> Shell {
        let real = try #require(Tools().path(.git))
        try box.write("bin/git", "#!/bin/sh\nfor a in \"$@\"; do if [ \"$a\" = '\(argument)' ]; then \(action); fi; done\nexec '\(real)' \"$@\"\n", in: box.root)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.root + "/bin/git")
        return Shell(tools: Tools(searchPath: [box.root + "/bin", "/usr/bin", "/bin"]))
    }

    private func state(_ box: GitSandbox, _ shell: Shell) async throws -> (state: WorktreeState, reason: String?) {
        WorktreeClassifier.classify(await WorktreeFactsReader(shell: shell).read(try await box.entry(), base: "origin/main", processesInside: 0))
    }

    @Test func commitDuringReadingIsUnknown() async throws {
        let box = try await GitSandbox()
        let real = try #require(Tools().path(.git))
        let commit = "'\(real)' -C '\(box.worktree)' -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m x"
        let verdict = try await state(box, shell(box, onArgument: "status", commit))
        #expect(verdict.state == .unknown && verdict.reason == "mudou durante a leitura")
    }

    @Test func unreadableHistoryIsUnknown() async throws {
        let box = try await GitSandbox()
        let verdict = try await state(box, shell(box, onArgument: "--branches", "exit 1"))
        #expect(verdict.state == .unknown && verdict.reason == "não foi possível ler o histórico local")
    }

    /// Saída vazia de um `git status` seria lida como worktree limpa.
    @Test func commandOutputIsNeverLostInSilence() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-shell-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = Shell(temporaryDirectory: folder)
        let swept = try await shell.run(path: "/bin/sh", ["-c", "rm -f \"$0\"/*; echo sujo", folder.path])
        #expect(swept.trimmed == "sujo")
        try FileManager.default.removeItem(at: folder)
        await #expect(throws: (any Error).self) { try await shell.run(path: "/bin/sh", ["-c", "echo sujo"]) }
    }
}
