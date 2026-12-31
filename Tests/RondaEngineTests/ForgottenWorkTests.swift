import Foundation
import Testing
@testable import RondaEngine

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day = 86_400.0

struct ForgottenWorkTests {
    private func worktree(_ branch: String, _ state: WorktreeState, days: Double?, inside: Int = 0) -> Worktree {
        Worktree(path: "/w/" + branch, repository: "/p", branch: branch, state: state, looseFiles: state == .uncommitted ? 2 : 0, ignoredFiles: [], processesInside: inside, lastTouched: days.map { now - $0 * day })
    }

    private func snapshot(_ worktrees: [Worktree]) -> Snapshot {
        Snapshot(
            generatedAt: now, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal),
            projects: [Project(name: "loja", path: "/p", sessions: [], stacks: [], worktrees: worktrees)], repeatedCommands: [], orphans: [], warnings: []
        )
    }

    @Test func oldestComesFirstAndOnlyUnfinishedWorkEnters() throws {
        let data = snapshot([
            worktree("nova", .uncommitted, days: 2), worktree("solta", .uncommitted, days: 5), worktree("commits", .alive, days: 40),
            worktree("concluida", .dead, days: 60), worktree("em-uso", .alive, days: 50, inside: 1), worktree("sem-data", .alive, days: nil),
        ])
        let rows = Board(data).forgotten
        #expect(rows.map(\.title) == ["commits", "solta"])
        #expect(rows.map(\.detail) == ["tem commits fora da main · loja", "2 arquivos sem commit · loja"] && rows.map(\.age) == ["40 d", "5 d"])
        // A mesma linha do projeto, com a mesma ação e a mesma lixeira.
        let row = try #require(rows.first)
        #expect(row.action?.effect == .review && row.removal != nil && row.id == Board.rowId(data.projects[0].worktrees[2]))
        let shown = Board(data).groups[0].rows + Board(data).groups[0].quiet
        #expect(shown.contains { $0.title == "nova" && $0.detail == "2 arquivos sem commit" })
        #expect(shown.first { $0.title == "em-uso" }?.since == nil && shown.contains { $0.title == "em-uso" })
        #expect(shown.contains { $0.title == "solta" && $0.detail == "há 5 d · 2 arquivos sem commit" })
    }

    @Test func sparedProjectStaysOutAndTheResultStaysOnScreen() {
        var data = snapshot([worktree("commits", .alive, days: 40)])
        let board = Board(data), id = board.forgotten[0].id
        #expect(Board(snapshot([]), holding: [id], previous: board).forgotten.map(\.id) == [id])
        #expect(Board(snapshot([]), previous: board).forgotten.isEmpty)
        data.apply(RuleChange.project(id: "/p", name: "loja", isSpared: true).applied(to: data.rules))
        #expect(Board(data).forgotten.isEmpty)
    }

    /// Git de verdade, em repositório temporário: vale o mais novo entre o commit e o arquivo solto.
    @Test func lastTouchIsTheNewestOfCommitAndLooseFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
        let shell = Shell(), commit = now - 30 * day, stamp = "\(Int(commit.timeIntervalSince1970)) +0000"
        func git(_ arguments: [String]) async throws { #expect(try await shell.git(arguments, in: folder.path).ok) }
        try Data("a".utf8).write(to: folder.appendingPathComponent("a"))
        try await git(["init", "-q"])
        try await git(["add", "a"])
        let made = try await shell.run(path: "/usr/bin/env", ["GIT_COMMITTER_DATE=" + stamp, "GIT_AUTHOR_DATE=" + stamp, "git", "-C", folder.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "a"], timeout: 10)
        #expect(made.ok)
        func touched() async -> Date? {
            await WorktreeFactsReader(shell: shell).read(WorktreeEntry(path: folder.path), base: nil, processesInside: 0).lastTouched
        }
        // Recém-criada sobre commit antigo não é trabalho esquecido.
        #expect(try #require(await touched()) > commit + 29 * day)
        try FileManager.default.setAttributes([.creationDate: commit - day], ofItemAtPath: folder.path + "/.git")
        #expect(await touched() == commit)
        let loose = folder.appendingPathComponent("com espaço.txt"), edit = now - 10 * day
        try Data("b".utf8).write(to: loose)
        try FileManager.default.setAttributes([.modificationDate: edit], ofItemAtPath: loose.path)
        #expect(await touched() == edit)
        // Apagar um arquivo também é mexer.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a"))
        #expect(try #require(await touched()) > edit + day)
    }
}
