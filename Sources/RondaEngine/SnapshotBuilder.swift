import Foundation

public struct SnapshotBuilder: Sendable {
    public let roots: [String]
    private let shell: Shell
    private let disk: DiskUsage
    private let fetch: FetchPolicy

    public init(roots: [String] = [NSHomeDirectory() + "/Projetos"], shell: Shell = Shell()) {
        self.roots = roots
        self.shell = shell
        disk = DiskUsage(shell: shell)
        fetch = FetchPolicy(shell: shell)
    }

    public func build(fetchingRemotes: Bool = false) async -> Snapshot {
        var warnings: [String] = []
        if shell.tools.path(.git) == nil { warnings.append("git não encontrado, worktrees não foram lidas") }

        async let docker = DockerCollector.collect(shell: shell)
        let collector = WorktreeCollector(shell: shell, disk: disk)
        let (repositories, failed) = await collector.repositories(roots: roots)
        if shell.tools.path(.git) != nil { warnings += failed.map { "não foi possível listar as worktrees de \($0)" } }

        if fetchingRemotes {
            for repository in repositories where !repository.linked.isEmpty {
                if case .failed(let message) = await fetch.fetchIfNeeded(repository.path) {
                    warnings.append("fetch de \((repository.path as NSString).lastPathComponent) falhou: \(message)")
                }
            }
        }

        let processes = ProcessCollector.collect()
        let sessions = SessionCollector.collect(processes: processes, files: SessionCollector.readFiles())
        let worktrees = await collector.collect(repositories, cwds: processes.compactMap(\.cwd))
        let grouper = ProjectGrouper(repositories: repositories, roots: roots)
        let stacks = await docker
        if stacks == nil { warnings.append("Docker ausente ou parado") }

        return Snapshot(
            generatedAt: Date(),
            memory: SystemMemoryReader.read(),
            projects: grouper.group(sessions: sessions.sessions, stacks: stacks ?? [], worktrees: worktrees),
            repeatedCommands: sessions.repeated,
            orphans: OrphanCollector.collect(
                processes: processes, ownedPids: sessions.ownedPids, isInsideProject: { grouper.project(for: $0) != nil }
            ),
            warnings: warnings
        )
    }
}
