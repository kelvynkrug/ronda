import Foundation

/// PR mergeado que levou o trabalho de uma worktree para a branch padrão.
public struct MergedPullRequest: Codable, Sendable, Equatable {
    public var number: Int
    public var mergedAt: Date?
}

/// PRs mergeados das branches com worktree, lidos pelo `gh`. Sem `gh`, sem login ou sem acesso, fica sem resposta.
actor PullRequests {
    struct Entry: Decodable, Equatable {
        var number: Int
        /// Último commit que o PR levou. O nome da branch não basta, porque nomes são reutilizados.
        var headRefOid: String
        var baseRefName: String
        var mergedAt: Date?
        var isCrossRepository: Bool
    }

    private struct Key: Hashable { var repository: String; var branch: String }

    private let shell: Shell
    private let window: TimeInterval
    private var attempts: [Key: Date] = [:]
    private var found: [Key: [Entry]] = [:]

    init(shell: Shell, window: TimeInterval = 300) {
        self.shell = shell
        self.window = window
    }

    /// Candidatos já lidos. `nil` quando ainda não se sabe.
    func merged(_ branch: String, into base: String, in repository: String) -> [Entry]? {
        found[Key(repository: repository, branch: branch)]?.filter { !$0.isCrossRepository && "origin/" + $0.baseRefName == base }
    }

    /// Consulta as branches enviadas, no máximo uma vez por janela. Devolve se alguma resposta mudou.
    func refresh(_ repositories: [Repository], now: Date = Date()) async -> Bool {
        guard shell.tools.path(.gh) != nil else { return false }
        let due = repositories.flatMap { repository in
            repository.linked.compactMap(\.branch).map { Key(repository: repository.path, branch: $0) }
        }.filter { key in attempts[key].map { now.timeIntervalSince($0) >= window } ?? true }
        for key in due { attempts[key] = now }
        let shell = shell
        let answers = await withTaskGroup(of: (Key, [Entry]?).self) { group in
            for key in due { group.addTask { (key, await Self.ask(key, shell)) } }
            return await group.reduce(into: [(Key, [Entry]?)]()) { $0.append($1) }
        }
        var changed = false
        // Falha não apaga o que já se sabia: PR mergeado não volta atrás.
        for case (let key, let entries?) in answers where found[key] != entries {
            changed = changed || !(entries.isEmpty && found[key] == nil)
            found[key] = entries
        }
        return changed
    }

    private static func ask(_ key: Key, _ shell: Shell) async -> [Entry]? {
        // Branch que nunca foi enviada não tem PR, e o nome dela não precisa sair da máquina.
        let upstream = try? await shell.git(["config", "--get", "branch.\(key.branch).merge"], in: key.repository)
        // Branch criada a partir de `origin/main` pode ter a main como destino, e isso não quer dizer que foi enviada.
        if upstream?.ok != true || upstream?.text.trimmingCharacters(in: .whitespacesAndNewlines) != "refs/heads/" + key.branch {
            guard let ref = try? await shell.git(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/" + key.branch], in: key.repository), ref.ok else { return [] }
        }
        let fields = "number,headRefOid,baseRefName,mergedAt,isCrossRepository"
        guard let reply = try? await shell.run(
            .gh, ["pr", "list", "--head", key.branch, "--state", "merged", "--limit", "10", "--json", fields], cwd: key.repository,
            environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"], timeout: 15
        ), reply.ok else { return nil }
        return parse(reply.stdout)
    }

    static func parse(_ data: Data) -> [Entry]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([Entry].self, from: data)
    }
}
