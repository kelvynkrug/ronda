import Foundation
import Testing
@testable import RondaEngine

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let running = RondaMonitor.Activity.running("Conferindo")

@Suite struct ActionLocksTests {
    private let stack = Board.rowId(DockerStack(name: "loja", containers: [])), container = "container|loja-db"
    private let session = AgentSession(pid: 5, agent: .claude, cwd: "/p", startedAt: now, memoryBytes: 10, processCount: 2)

    private var project: Project {
        let stacks = ["loja", "blog"].map { DockerStack(name: $0, containers: [DockerContainer(id: $0 + "-db", name: $0 + "-db", startedAt: now, memoryBytes: 10)]) }
        return Project(name: "p", path: "/p", sessions: [session], stacks: stacks, worktrees: [])
    }

    /// Uma sessão com uma cópia de um MCP, e duas stacks de um container, a primeira ocupando uma porta.
    private var snapshot: Snapshot {
        var data = Snapshot(
            generatedAt: now, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal), projects: [project],
            repeatedCommands: [RepeatedCommand(name: "exa", copies: 2, memoryBytes: 10, sessionPids: [5], pids: [7])], orphans: [], warnings: []
        )
        data.inside[Board.rowId(session)] = [copy]
        data.ports = [port]
        return data
    }

    private var copy: ProcessItem {
        ProcessItem(pid: 7, startedAt: now, path: "/bin/ls", name: "exa", note: "", memoryBytes: 10, pids: [7], owner: Board.rowId(session), root: 5, fate: .ends("Encerrar?"))
    }

    private var port: PortUse { PortUse(port: 5432, pid: 9, name: "loja", path: "", isLocalOnly: true, owner: stack, isDocker: true) }

    private func locks(_ busy: String..., reached: [String: Set<String>] = [:], batch: Batch? = nil) -> ActionLocks {
        ActionLocks(
            activities: Dictionary(uniqueKeysWithValues: busy.map { ($0, running) }), reached: reached,
            batches: batch.map { [$0.id: $0] } ?? [:], snapshot: snapshot
        )
    }

    @Test func itemOfARunningBatchIsBusy() throws {
        var batch = try #require(project.closing(at: now))
        batch.phase = .confirming
        #expect(!locks(batch: batch).isBusy(stack))
        batch.phase = .running
        #expect(locks(batch: batch).isInRunningBatch(stack) && locks(batch: batch).isBusy(stack))
        // O que falhou no lote volta a ficar livre.
        for index in batch.steps.indices { batch.steps[index].state = .failed("travado") }
        #expect(!locks(batch: batch).isBusy(stack))
    }

    /// Uma tela com a folha aberta e a outra na lista mexem na mesma pasta.
    @Test func sheetAndRowOfAWorktreeWaitForEachOther() throws {
        let row = "worktree|/w", sheet = Review.prefix + "/w"
        #expect(locks(sheet).isBusy(row) && locks(row).isBusy(sheet))
        #expect(!locks(sheet).isBusy("worktree|/outra") && !locks(row).isBusy(Review.prefix + "/outra"))
        // Descartar e levar para a main não dependem do Docker. Apagar a pasta confere isso à parte.
        #expect(!locks(Board.dockerId).isBusy(sheet) && locks(Board.dockerId).isBusy(row))
        let worktree = Worktree(path: "/w", repository: "/p", branch: "b", head: "abc", state: .dead, looseFiles: 0, ignoredFiles: [], processesInside: 0, diskBytes: 1)
        let parts = ActionLocksTests().project
        var batch = try #require(Project(name: "p", path: "/p", sessions: [], stacks: parts.stacks, worktrees: [worktree]).closing(at: now))
        #expect(batch.covered.contains(row))
        batch.phase = .running
        #expect(locks(batch: batch).isBusy(sheet))
    }

    @Test(arguments: [Board.dockerId, Board.dockerMemoryId]) func stackAndDockerRestartWaitForEachOther(docker: String) throws {
        #expect(locks(docker).clashesWithDocker(stack) && locks(docker).clashesWithDocker(container))
        #expect(locks(stack).clashesWithDocker(docker) && locks(container).clashesWithDocker(docker))
        #expect(!locks(stack).clashesWithDocker("stack|blog") && !locks(docker).clashesWithDocker(docker))
        var batch = try #require(project.closing(at: now))
        batch.phase = .running
        #expect(locks(batch: batch).clashesWithDocker(docker))
    }

    @Test(arguments: [Board.dockerId, Board.dockerMemoryId]) func worktreeAndDiskImageWaitForTheDocker(docker: String) {
        for id in ["worktree|/w/a", "disk|image|sha256:a"] {
            #expect(locks(docker).clashesWithDocker(id) && locks(docker).isBusy(id) && !locks(stack).clashesWithDocker(id))
        }
        #expect(!locks(docker).clashesWithDocker("disk|npm"))
    }

    @Test func containerAndItsStackWaitForEachOther() {
        #expect(locks(stack).clashesWithOwner(container) && locks(container).clashesWithOwner(stack))
        #expect(locks(stack).isBusy(container))
        #expect(!locks("stack|blog").clashesWithOwner(container) && !locks(container).clashesWithOwner("stack|blog"))
    }

    @Test func runningBatchHoldsWhatIsInsideItsItems() throws {
        var batch = try #require(project.closing(at: now))
        batch.phase = .running
        #expect(locks(batch: batch).clashesWithOwner(container))
        batch.phase = .confirming
        #expect(!locks(batch: batch).clashesWithOwner(container))
    }

    @Test func processAndItsOwnerWaitForEachOther() {
        let owner = Board.rowId(session)
        #expect(locks(owner).clashesWithOwner(copy.id) && locks(copy.id).clashesWithOwner(owner))
        #expect(!locks(stack).clashesWithOwner(copy.id) && !locks(stack).clashesWithOwner(owner))
    }

    @Test func portWaitsForWhoHoldsItAndForTheDocker() {
        let id = Board.rowId(port)
        for busy in [stack, container, Board.dockerId] { #expect(locks(busy).clashesWithOwner(id), "\(busy)") }
        #expect(!locks("stack|blog").clashesWithOwner(id))
        // Liberar a porta para a stack, e o Docker não pode reiniciar no meio.
        #expect(locks(reached: [id: [stack]]).clashesWithDocker(Board.dockerId) && locks(reached: [id: [stack]]).clashesWithOwner(stack))
    }

    @Test func whatAnotherRowReachedIsLockedButNotForTheRowItself() {
        let copies = Board.rowId(snapshot.repeatedCommands[0]), owner = Board.rowId(session), reached: [String: Set<String>] = [copies: [copy.id, owner]]
        #expect(locks(reached: reached).clashesWithOwner(copy.id) && locks(reached: reached).clashesWithOwner(owner))
        #expect(!locks(reached: reached).clashesWithOwner(copies))
        #expect(locks(reached: ["outra": [owner]]).clashesWithOwner(copies))
    }
}
