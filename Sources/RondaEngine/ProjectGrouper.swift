import Foundation

/// Decide a que projeto cada caminho pertence. Projeto é o repositório principal; worktrees herdam o dele.
public struct ProjectGrouper: Sendable {
    public static let noProject = "Sem projeto"

    private let locations: [(path: String, project: String)]
    private let roots: [String]

    public init(repositories: [Repository], roots: [String]) {
        self.roots = roots.map(PathMatch.canonical)
        locations = repositories
            .flatMap { repo in [(repo.path, repo.path)] + repo.linked.map { ($0.path, repo.path) } }
            .sorted { $0.0.count > $1.0.count }
    }

    /// Caminho do projeto, ou a pasta de primeiro nível da raiz quando o diretório não é de nenhum repositório.
    public func project(for path: String) -> String? {
        if let match = locations.first(where: { PathMatch.contains($0.path, path) }) { return match.project }
        for root in roots where path.hasPrefix(root + "/") {
            return path.dropFirst(root.count + 1).split(separator: "/").first.map { root + "/" + $0 }
        }
        return nil
    }

    func project(for stack: DockerStack) -> String? {
        // Com caminho conhecido o nome não decide: outra stack de mesmo nome cairia no projeto errado.
        if let path = stack.path { return project(for: PathMatch.canonical(path)) }
        let sameName = Set(locations.map(\.project)).filter { ($0 as NSString).lastPathComponent.lowercased() == stack.name.lowercased() }
        return sameName.count == 1 ? sameName.first : nil
    }

    public func group(sessions: [AgentSession], stacks: [DockerStack], worktrees: [Worktree]) -> [Project] {
        var projects: [String?: Project] = [:]
        func add(_ path: String?, _ change: (inout Project) -> Void) {
            var project = projects[path] ?? Project(
                name: path.map { ($0 as NSString).lastPathComponent } ?? Self.noProject, path: path, sessions: [], stacks: [], worktrees: []
            )
            change(&project)
            projects[path] = project
        }
        for session in sessions { add(session.cwd.flatMap(project(for:))) { $0.sessions.append(session) } }
        for stack in stacks { add(project(for: stack)) { $0.stacks.append(stack) } }
        for worktree in worktrees { add(worktree.repository) { $0.worktrees.append(worktree) } }
        return projects.values.sorted { a, b in
            if (a.path == nil) != (b.path == nil) { return b.path == nil }
            return (a.memoryBytes, a.diskBytes, b.name) > (b.memoryBytes, b.diskBytes, a.name)
        }
    }
}
