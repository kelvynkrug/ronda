import Foundation

public struct SnapshotBuilder: Sendable {
    let folders: ProjectFolders
    let shell: Shell
    let disk: DiskUsage
    private let fetch: FetchPolicy
    let pullRequests: PullRequests
    private let meter = LoadMeter()
    /// Sem `git fetch` nem `gh`.
    private let isOffline: Bool

    init(roots: [String], shell: Shell = Shell(), isOffline: Bool = false) { self.init(folders: ProjectFolders(fixed: roots), shell: shell, isOffline: isOffline) }

    public init(folders: ProjectFolders = ProjectFolders(), shell: Shell = Shell(), isOffline: Bool = false) {
        self.isOffline = isOffline
        self.folders = folders
        self.shell = shell
        disk = DiskUsage(shell: shell)
        fetch = FetchPolicy(shell: shell)
        pullRequests = PullRequests(shell: shell)
    }

    static let dockerMissing = "Docker ausente ou parado"

    public func build(fetchingRemotes: Bool = false) async -> Snapshot {
        async let docker = DockerCollector.collect(shell: shell)
        // Primeira leitura, para a do fim ter com o que comparar.
        _ = await meter.read(ProcessCollector.collect())
        if fetchingRemotes { await fetchRemotes() }
        return await sample(await scan(), stacks: await docker)
    }

    /// Parte lenta: repositórios e estado de cada worktree. O que ela encontra vale para várias amostras.
    /// `spared` são os projetos que o usuário protege. Eles valem mesmo fora das pastas olhadas, senão perderiam a proteção.
    func scan(sparing spared: [String] = []) async -> WorktreeScan {
        let start = Date(), hasGit = shell.tools.path(.git) != nil
        let collector = WorktreeCollector(shell: shell, disk: disk, pullRequests: pullRequests)
        var folders = folders.list()
        let watched = folders.watched, protected = spared.filter { $0.hasPrefix("/") }
        var (repositories, failed) = await collector.repositories(roots: watched + protected)
        let visible = repositories.filter { repository in watched.contains { PathMatch.contains($0, repository.path) } }
        for index in folders.indices where folders[index].state != .removed {
            let path = folders[index].path
            folders[index].state = if ImageDemand.entries(path) != nil { .found(repositories: visible.count { PathMatch.contains(path, $0.path) }) }
                else { FileManager.default.fileExists(atPath: path) ? .locked : .missing }
        }
        repositories += protected.filter { path in !repositories.contains { $0.path == path } }.map { Repository(path: $0, linked: []) }
        let processes = ProcessCollector.collect(), idle = ProcessTree(processes).idleTerminals()
        let worktrees = await collector.collect(
            visible, cwds: Self.settledDirectories(processes.filter { !idle.contains($0.pid) }),
            terminals: ProcessTree(processes).openTerminals(idle).compactMap(\.cwd)
        )
        return WorktreeScan(
            folders: folders, repositories: repositories, worktrees: worktrees,
            warnings: hasGit
                ? failed.map { "não foi possível listar as worktrees de \($0)" } + (await fetch.failures)
                : ["git não encontrado, worktrees não foram lidas"],
            at: start, isComplete: hasGit && failed.isEmpty
        )
    }

    /// Diretórios de quem está de fato aberto. Um `git` ou `find` de passagem, nosso ou do Orca, também entra na
    /// worktree por instantes e faria uma parada parecer em uso.
    static func settledDirectories(_ processes: [ProcessSample], now: Date = Date()) -> [String] {
        processes.filter { now.timeIntervalSince($0.startedAt) >= 10 }.compactMap(\.cwd)
    }

    /// Atualiza o `origin` e os PRs dos repositórios com worktrees. Devolve se algo foi consultado agora, mesmo com falha.
    @discardableResult func fetchRemotes() async -> Bool {
        guard !isOffline else { return false }
        let (repositories, _) = await WorktreeCollector(shell: shell, disk: disk).repositories(roots: folders.paths())
        async let answers = pullRequests.refresh(repositories)
        let fetched = await withTaskGroup(of: Bool.self) { group in
            for repository in repositories where !repository.linked.isEmpty {
                group.addTask { await fetch.fetchIfNeeded(repository.path) != .recent }
            }
            return await group.reduce(false) { $0 || $1 }
        }
        return await answers || fetched
    }

    /// Parte leve: processos, sessões e memória, sobre a última varredura.
    func sample(_ scan: WorktreeScan, stacks: [DockerStack]?) async -> Snapshot {
        let processes = ProcessCollector.collect()
        let (load, shares) = await meter.read(processes)
        let sessions = SessionCollector.collect(processes: processes, files: SessionCollector.readFiles(), shares: shares, own: getpid())
        let grouper = ProjectGrouper(repositories: scan.repositories, roots: scan.folders.watched)
        let orphans = OrphanCollector.collect(
            processes: processes, ownedPids: sessions.ownedPids, isInsideProject: { grouper.project(for: $0) != nil }
        )
        let tree = ProcessTree(processes), alone = orphans.flatMap { tree.subtree(of: $0.pid).map(\.pid) }
        let running = AppCollector.running()
        let apps = AppCollector.collect(
            processes: processes, excluded: sessions.ownedPids.union(alone), sessions: sessions.sessions, running: running, shares: shares
        )
        let inside = Interior(tree, sessions: sessions.sessions, running: running, shares: shares).read(apps, orphans: orphans)
        let ports = PortUse.collect(ListeningPorts.collect(pids: processes.map(\.pid)), tree, sessions: sessions.sessions, stacks: stacks ?? [], apps: apps, inside: inside)
        // Só dá para encerrar o Docker sabendo o que para junto.
        let containers = stacks?.flatMap(\.containers)
        let docker = apps.dockerApp.flatMap { app in containers.flatMap { app.holding($0) } }
        return Snapshot(
            generatedAt: Date(),
            memory: SystemMemoryReader.read(),
            projects: grouper.group(sessions: sessions.sessions, stacks: stacks ?? [], worktrees: scan.worktrees),
            repeatedCommands: sessions.repeated,
            orphans: orphans,
            warnings: scan.warnings + (stacks == nil ? [Self.dockerMissing] : []),
            load: load, apps: apps.apps, docker: apps.docker, dockerApp: docker, background: apps.background, inside: inside, ports: ports
        )
    }
}

struct WorktreeScan: Sendable {
    var folders: [ProjectFolder]
    var repositories: [Repository]
    var worktrees: [Worktree]
    var warnings: [String]
    var at: Date
    /// Todos os repositórios foram lidos. Falha ao consultar o servidor não conta: ela pode durar para sempre.
    var isComplete: Bool
}
