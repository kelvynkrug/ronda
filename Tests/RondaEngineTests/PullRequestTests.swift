import Foundation
import Testing
@testable import RondaEngine

/// `gh` de mentira: responde o JSON gravado em `resposta` e anota cada pedido.
private struct FakeGh {
    let folder: String
    let shell: Shell

    init(_ box: GitSandbox) throws {
        folder = box.root + "/ferramentas"
        try box.write("gh", "#!/bin/sh\necho \"$PWD $*\" >> \(folder)/log\n[ -e \(folder)/resposta ] || exit 1\ncat \(folder)/resposta\n", in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder + "/gh")
        shell = Shell(tools: Tools(searchPath: [folder, "/opt/homebrew/bin", "/usr/bin", "/bin"]))
    }

    func answer(_ head: String, base: String = "main", fork: Bool = false) throws {
        try Data(#"[{"number":12,"headRefOid":"\#(head)","baseRefName":"\#(base)","mergedAt":"2026-12-30T10:00:00Z","isCrossRepository":\#(fork)}]"#.utf8)
            .write(to: URL(fileURLWithPath: folder + "/resposta"))
    }

    var calls: Int { (try? String(contentsOfFile: folder + "/log", encoding: .utf8))?.split(separator: "\n").count ?? 0 }
}

@Suite struct PullRequestTests {
    /// Trabalho mergeado por squash e, depois, a main mexeu no mesmo trecho: só o PR prova que já entrou.
    private func conflicting() async throws -> GitSandbox {
        let box = try await GitSandbox()
        try box.write("f.txt", "a\nmudou\nc\n", in: box.worktree)
        try await box.commitAll("trabalho", in: box.worktree)
        try await box.git("push", "-q", "-u", "origin", box.branch, in: box.worktree)
        try await box.squashMerge()
        try box.write("f.txt", "a\nde novo\nc\n")
        try await box.commitAll("main no mesmo trecho")
        try await box.push()
        return box
    }

    private func state(_ box: GitSandbox, _ pulls: PullRequests) async throws -> (state: WorktreeState, pull: MergedPullRequest?) {
        let facts = await WorktreeFactsReader(shell: box.shell, pullRequests: pulls).read(try await box.entry(), base: "origin/main", processesInside: 0)
        return (WorktreeClassifier.classify(facts).state, facts.mergedPullRequest)
    }

    private func repositories(_ box: GitSandbox) async throws -> [Repository] {
        [Repository(path: PathMatch.canonical(box.repo), linked: [try await box.entry()])]
    }

    @Test func mergedPullRequestProvesWhatTheMergeSimulationCannot() async throws {
        let box = try await conflicting(), gh = try FakeGh(box), pulls = PullRequests(shell: gh.shell)
        #expect(try await state(box, pulls).state == .alive)
        try await gh.answer(box.git("rev-parse", box.branch))
        #expect(await pulls.refresh(try repositories(box)))
        let found = try await state(box, pulls)
        #expect(found.state == .dead && found.pull?.number == 12 && found.pull?.mergedAt != nil)

        // Commit local depois do merge: o PR não levou este trabalho.
        try box.write("f.txt", "mais\n", in: box.worktree)
        try await box.commitAll("depois do merge", in: box.worktree)
        #expect(try await state(box, pulls).state == .alive)
    }

    @Test func ignoresPullRequestsThatAreNotThisBranchIntoTheDefaultOne() async throws {
        let box = try await conflicting(), gh = try FakeGh(box), head = try await box.git("rev-parse", box.branch)
        let cases: [(String, String, Bool)] = [
            (String(repeating: "a", count: 40), "main", false), // homônima antiga, com commit que não existe aqui
            (try await box.git("rev-parse", "main~2"), "main", false), // homônima antiga, com commit conhecido
            (head, "develop", false), (head, "main", true),
        ]
        for (oid, base, fork) in cases {
            try gh.answer(oid, base: base, fork: fork)
            let pulls = PullRequests(shell: gh.shell)
            _ = await pulls.refresh(try await repositories(box))
            #expect(try await state(box, pulls).state == .alive, "\(oid) \(base) \(fork)")
        }
    }

    @Test func asksOncePerWindowAndKeepsWhatItKnowsWhenGhFails() async throws {
        let box = try await conflicting(), gh = try FakeGh(box), pulls = PullRequests(shell: gh.shell), repositories = try await repositories(box)
        try await gh.answer(box.git("rev-parse", box.branch))
        #expect(await pulls.refresh(repositories))
        #expect(await !pulls.refresh(repositories))
        #expect(gh.calls == 1)
        try FileManager.default.removeItem(atPath: gh.folder + "/resposta")
        #expect(await !pulls.refresh(repositories, now: Date() + 600))
        #expect(gh.calls == 2)
        #expect(try await state(box, pulls).state == .dead)
    }

    /// O nome de uma branch só local não sai da máquina.
    @Test func neverAsksAboutABranchThatWasNotPushed() async throws {
        let box = try await GitSandbox(), gh = try FakeGh(box)
        try gh.answer("x")
        _ = await PullRequests(shell: gh.shell).refresh(try await repositories(box))
        // Criada a partir da main remota, a branch pode ter a própria main como destino.
        try await box.git("config", "branch.\(box.branch).remote", "origin")
        try await box.git("config", "branch.\(box.branch).merge", "refs/heads/main")
        _ = await PullRequests(shell: gh.shell).refresh(try await repositories(box))
        #expect(gh.calls == 0)
        try await box.git("config", "branch.\(box.branch).merge", "refs/heads/" + box.branch)
        _ = await PullRequests(shell: gh.shell).refresh(try await repositories(box))
        #expect(gh.calls == 1)
    }

    /// A conferência antes de apagar também precisa enxergar o PR, senão a tela oferece e a ação recusa.
    @Test func theActionAgreesWithTheScreen() async throws {
        let box = try await conflicting(), gh = try FakeGh(box), pulls = PullRequests(shell: gh.shell)
        try await gh.answer(box.git("rev-parse", box.branch))
        _ = await pulls.refresh(try await repositories(box))
        var actions = WorktreeActions(shell: Shell(tools: Tools(searchPath: ["/usr/bin", "/bin"])), registries: URL(fileURLWithPath: box.root + "/registros"), pullRequests: pulls)
        actions.configDirs = { [] }
        let head = try await box.git("rev-parse", box.branch)
        let shown = Worktree(path: box.worktree, repository: box.repo, branch: box.branch, head: head, state: .dead, looseFiles: 0, ignoredFiles: [], processesInside: 0)
        #expect(try await actions.check(shown).head == head)
    }
}
