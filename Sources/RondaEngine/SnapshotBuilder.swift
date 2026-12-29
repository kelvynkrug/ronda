import Foundation

public struct SnapshotBuilder: Sendable {
    public let roots: [String]
    let shell: Shell
    private let disk: DiskUsage
    private let fetch: FetchPolicy

    public init(roots: [String] = [NSHomeDirectory() + "/Projetos"], shell: Shell = Shell()) {
        self.roots = roots
        self.shell = shell
        disk = DiskUsage(shell: shell)
        fetch = FetchPolicy(shell: shell)
    }

    public func build(fetchingRemotes: Bool = false) async -> Snapshot {
        async let docker = DockerCollector.collect(shell: shell)
        if fetchingRemotes { await fetchRemotes() }
        return await sample(await scan(), stacks: await docker)
    }

    /// Parte lenta: repositórios e estado de cada worktree. O que ela encontra vale para várias amostras.
    func scan() async -> WorktreeScan {
        let collector = WorktreeCollector(shell: shell, disk: disk)
        let (repositories, failed) = await collector.repositories(roots: roots)
        let worktrees = await collector.collect(repositories, cwds: Self.settledDirectories(ProcessCollector.collect()))
        return WorktreeScan(
            repositories: repositories, worktrees: worktrees,
            warnings: shell.tools.path(.git) == nil
                ? ["git não encontrado, worktrees não foram lidas"]
                : failed.map { "não foi possível listar as worktrees de \($0)" } + (await fetch.failures)
        )
    }

    /// Diretórios de quem está de fato aberto. Um `git` ou `find` de passagem, nosso ou do Orca, também entra na
    /// worktree por instantes e faria uma parada parecer em uso.
    static func settledDirectories(_ processes: [ProcessSample], now: Date = Date()) -> [String] {
        processes.filter { now.timeIntervalSince($0.startedAt) >= 10 }.compactMap(\.cwd)
    }

    /// Atualiza o `origin` dos repositórios com worktrees. Devolve se algum foi consultado agora, mesmo com falha.
    @discardableResult func fetchRemotes() async -> Bool {
        let (repositories, _) = await WorktreeCollector(shell: shell, disk: disk).repositories(roots: roots)
        return await withTaskGroup(of: Bool.self) { group in
            for repository in repositories where !repository.linked.isEmpty {
                group.addTask { await fetch.fetchIfNeeded(repository.path) != .recent }
            }
            return await group.reduce(false) { $0 || $1 }
        }
    }

    /// Parte leve: processos, sessões e memória, sobre a última varredura.
    func sample(_ scan: WorktreeScan, stacks: [DockerStack]?) async -> Snapshot {
        let processes = ProcessCollector.collect()
        let sessions = SessionCollector.collect(processes: processes, files: SessionCollector.readFiles())
        let grouper = ProjectGrouper(repositories: scan.repositories, roots: roots)
        return Snapshot(
            generatedAt: Date(),
            memory: SystemMemoryReader.read(),
            projects: grouper.group(sessions: sessions.sessions, stacks: stacks ?? [], worktrees: scan.worktrees),
            repeatedCommands: sessions.repeated,
            orphans: OrphanCollector.collect(
                processes: processes, ownedPids: sessions.ownedPids, isInsideProject: { grouper.project(for: $0) != nil }
            ),
            warnings: scan.warnings + (stacks == nil ? ["Docker ausente ou parado"] : [])
        )
    }
}

struct WorktreeScan: Sendable {
    var repositories: [Repository]
    var worktrees: [Worktree]
    var warnings: [String]
}
