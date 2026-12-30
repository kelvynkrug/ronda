import Foundation

public enum WorktreeState: String, Codable, Sendable, CaseIterable {
    /// Trabalho já está na branch padrão e nada roda nela.
    case dead
    /// Igual a `dead`, mas com processo aberto dentro.
    case doneInUse
    /// Nunca recebeu commit nem tem arquivo solto.
    case empty
    /// Tem arquivos que só existem nela.
    case uncommitted
    case alive
    /// Situação que o app não sabe julgar com segurança. Nunca oferece apagar.
    case unknown

    public var isDisposable: Bool { self == .dead || self == .empty }
}

/// O que foi lido da worktree. `nil` significa que a leitura falhou.
struct WorktreeFacts: Sendable, Equatable {
    var head: String?
    var branch: String?
    var missing = false
    var locked = false
    var detached = false
    var operationInProgress: String?
    var hasSubmodules: Bool? = false
    /// Trabalho que o `git status` não mostra, ou leitura que não é confiável. Impede qualquer estado descartável.
    var doubt: String?
    var baseBranch: String?
    var looseFiles: Int?
    var ignoredFiles: [String] = []
    var headIsAncestorOfBase: Bool?
    var contentIsInBase: Bool?
    var hasOwnCommits = false
    /// Só o PR que contém a ponta local, ou seja, sem commit local depois dele.
    var mergedPullRequest: MergedPullRequest?
    var processesInside = 0

    /// Tudo o que ela tem está em commit na própria branch, que continua no repositório mesmo sem a pasta.
    var isAllInBranch: Bool {
        !missing && !locked && !detached && operationInProgress == nil && hasSubmodules == false && looseFiles == 0 && doubt == nil && branch != nil && head != nil
    }
}

enum WorktreeClassifier {
    static func classify(_ facts: WorktreeFacts) -> (state: WorktreeState, reason: String?) {
        if facts.missing { return (.unknown, "a pasta não existe mais") }
        if facts.locked { return (.unknown, "bloqueada com git worktree lock") }
        if let operation = facts.operationInProgress { return (.unknown, "\(operation) em andamento") }
        if facts.detached { return (.unknown, "sem branch (HEAD destacado)") }
        guard let submodules = facts.hasSubmodules, let loose = facts.looseFiles else { return (.unknown, "não foi possível ler o estado do git") }
        if submodules { return (.unknown, "tem submódulos") }
        if loose > 0 { return (.uncommitted, nil) }
        if let doubt = facts.doubt { return (.unknown, doubt) }
        guard facts.baseBranch != nil else { return (.unknown, "sem origin ou sem branch padrão") }
        guard let ancestor = facts.headIsAncestorOfBase else { return (.unknown, "não foi possível comparar com a branch padrão") }

        let mergedByPR = facts.mergedPullRequest != nil
        let inUse = facts.processesInside > 0
        if ancestor && !facts.hasOwnCommits && !mergedByPR {
            return inUse ? (.alive, "sem commits, com processo aberto") : (.empty, nil)
        }
        if ancestor || facts.contentIsInBase == true || mergedByPR { return (inUse ? .doneInUse : .dead, nil) }
        if facts.contentIsInBase == nil { return (.unknown, "não foi possível comparar com a branch padrão") }
        return (.alive, nil)
    }
}
