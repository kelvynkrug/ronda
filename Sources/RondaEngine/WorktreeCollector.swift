import Darwin
import Foundation

struct WorktreeEntry: Equatable, Sendable {
    var path: String
    var head: String?
    var branch: String?
    var detached = false
    var bare = false
    var locked = false
    var prunable = false
}

public struct Repository: Sendable, Equatable {
    public var path: String
    var linked: [WorktreeEntry]
}

public struct WorktreeCollector: Sendable {
    let shell: Shell
    let disk: DiskUsage
    let pullRequests: PullRequests?

    init(shell: Shell, disk: DiskUsage, pullRequests: PullRequests? = nil) {
        self.shell = shell
        self.disk = disk
        self.pullRequests = pullRequests
    }

    /// Repositórios principais até `depth` níveis abaixo das raízes. Pasta com arquivo `.git` é worktree
    /// ligada e chega pelo repositório dela.
    static func discover(roots: [String], depth: Int = 3) -> [String] {
        let manager = FileManager.default
        var found: [String] = []
        func visit(_ path: String, _ level: Int) {
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: path + "/.git", isDirectory: &isDirectory) {
                if isDirectory.boolValue { found.append(path) }
                return
            }
            guard level < depth, let names = try? manager.contentsOfDirectory(atPath: path) else { return }
            for name in names where !name.hasPrefix(".") && name != "node_modules" {
                let child = path + "/" + name
                let type = try? manager.attributesOfItem(atPath: child)[.type] as? FileAttributeType
                if type == .typeDirectory { visit(child, level + 1) }
            }
        }
        roots.forEach { visit($0, 0) }
        return found.sorted()
    }

    static func parseList(_ text: String) -> [WorktreeEntry] {
        text.split(separator: "\0\0", omittingEmptySubsequences: true).compactMap { block in
            var entry: WorktreeEntry?
            for field in block.split(separator: "\0") {
                let parts = field.split(separator: " ", maxSplits: 1).map(String.init)
                let value = parts.count > 1 ? parts[1] : nil
                switch parts.first {
                case "worktree": entry = value.map { WorktreeEntry(path: $0) }
                case "HEAD": entry?.head = value
                case "branch": entry?.branch = value.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 }
                case "detached": entry?.detached = true
                case "bare": entry?.bare = true
                case "locked": entry?.locked = true
                case "prunable": entry?.prunable = true
                default: break
                }
            }
            return entry
        }
    }

    public func repositories(roots: [String]) async -> (repositories: [Repository], failed: [String]) {
        let results = await withTaskGroup(of: (String, [WorktreeEntry]?).self) { group in
            for path in Self.discover(roots: roots).map(PathMatch.canonical) {
                group.addTask {
                    guard FileManager.default.fileExists(atPath: path + "/.git/worktrees") else { return (path, []) }
                    guard let list = try? await shell.git(["worktree", "list", "--porcelain", "-z"], in: path), list.ok else { return (path, nil) }
                    // A primeira entrada é sempre a pasta principal.
                    return (path, Self.parseList(list.text).dropFirst().map { entry in
                        var entry = entry
                        entry.path = PathMatch.canonical(entry.path)
                        return entry
                    })
                }
            }
            return await group.reduce(into: [(String, [WorktreeEntry]?)]()) { $0.append($1) }
        }
        return (
            results.map { Repository(path: $0.0, linked: $0.1 ?? []) }.sorted { $0.path < $1.path },
            results.filter { $0.1 == nil }.map(\.0).sorted()
        )
    }

    /// Classifica as worktrees ligadas. `cwds` são os diretórios dos processos vivos e `terminals`, os dos terminais parados.
    public func collect(_ repositories: [Repository], cwds: [String], terminals: [String] = []) async -> [Worktree] {
        await withTaskGroup(of: [Worktree].self) { group in
            for repository in repositories where !repository.linked.isEmpty {
                group.addTask { await collect(repository, cwds: cwds, terminals: terminals) }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }.sorted { $0.path < $1.path }
    }

    private func collect(_ repository: Repository, cwds: [String], terminals: [String]) async -> [Worktree] {
        let reader = WorktreeFactsReader(shell: shell, pullRequests: pullRequests)
        let base = await reader.baseBranch(of: repository.path)
        let lastFetch = FetchPolicy.lastFetch(of: repository.path)
        return await withTaskGroup(of: Worktree.self) { group in
            for entry in repository.linked {
                group.addTask {
                    let inside = cwds.filter { PathMatch.contains(entry.path, $0) }.count
                    let facts = await reader.read(entry, base: base, processesInside: inside)
                    let verdict = WorktreeClassifier.classify(facts)
                    return Worktree(
                        path: entry.path, repository: repository.path, branch: facts.branch, head: facts.head,
                        state: verdict.state, reason: verdict.reason, looseFiles: facts.looseFiles ?? 0,
                        ignoredFiles: facts.ignoredFiles, processesInside: inside,
                        diskBytes: facts.missing ? nil : await disk.size(of: entry.path), lastFetch: lastFetch,
                        idleTerminals: terminals.filter { PathMatch.contains(entry.path, $0) }.count, pullRequest: facts.mergedPullRequest,
                        createdAt: (try? FileManager.default.attributesOfItem(atPath: entry.path + "/.git"))?[.creationDate] as? Date
                    )
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
    }
}

enum PathMatch {
    /// Caminho como o kernel o conhece, com a caixa gravada no disco, para casar com o diretório dos processos.
    static func canonical(_ path: String) -> String {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return path }
        defer { close(descriptor) }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return path }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func contains(_ parent: String, _ path: String) -> Bool { path == parent || path.hasPrefix(parent + "/") }
}
