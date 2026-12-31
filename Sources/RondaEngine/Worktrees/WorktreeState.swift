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
    /// Arquivo em conflito, como o de um `git stash pop`, que não deixa o git guardar o índice.
    var hasConflict = false
    static let strayRefusal = "tem commit que só existe nela. Crie uma branch para guardar"
    /// Commits que ficaram para trás, por rebase, amend ou troca de branch, e que só o histórico dela segura.
    var oldCommits: [String] = []
    var baseBranch: String?
    var looseFiles: Int?
    var lastTouched: Date?
    var ignoredFiles: [String] = []
    var headIsAncestorOfBase: Bool?
    var contentIsInBase: Bool?
    var hasOwnCommits = false
    /// Só o PR que contém a ponta local, ou seja, sem commit local depois dele.
    var mergedPullRequest: MergedPullRequest?
    var processesInside = 0

    /// O conteúdo já está na branch padrão, então nenhum commit depende da pasta.
    var isInBase: Bool { headIsAncestorOfBase == true || contentIsInBase == true }

    /// Por que a pasta não pode ir para a Lixeira nem com a confirmação do usuário. `nil` quando pode.
    /// Arquivo solto não impede: ele vai junto e volta junto. Commit que só existe nela impede, porque o git o apaga depois.
    var folderRefusal: String? {
        if missing { return "a pasta não existe mais" }
        if locked { return "bloqueada com git worktree lock" }
        if let operationInProgress { return "\(operationInProgress) em andamento" }
        guard let hasSubmodules, looseFiles != nil, head != nil else { return "não foi possível ler o estado do git" }
        return hasSubmodules ? "tem submódulos" : hasConflict ? "tem conflito não resolvido" : doubt
    }
}

enum WorktreeClassifier {
    static func classify(_ facts: WorktreeFacts) -> (state: WorktreeState, reason: String?) {
        if facts.missing { return (.unknown, "a pasta não existe mais") }
        if facts.locked { return (.unknown, "bloqueada com git worktree lock") }
        if let operation = facts.operationInProgress { return (.unknown, "\(operation) em andamento") }
        guard let submodules = facts.hasSubmodules, let loose = facts.looseFiles else { return (.unknown, "não foi possível ler o estado do git") }
        if submodules { return (.unknown, "tem submódulos") }
        if loose > 0 { return (.uncommitted, nil) }
        if let doubt = facts.doubt { return (.unknown, doubt) }
        if !facts.oldCommits.isEmpty { return (.unknown, "restam commits antigos") }
        guard facts.baseBranch != nil else { return (.unknown, "sem origin ou sem branch padrão") }
        guard let ancestor = facts.headIsAncestorOfBase else { return (.unknown, "não foi possível comparar com a branch padrão") }

        let mergedByPR = facts.mergedPullRequest != nil
        let inUse = facts.processesInside > 0
        // Sem branch não há como saber se já teve commits, mas tudo dela está na branch padrão.
        if ancestor && !facts.hasOwnCommits && !mergedByPR && !facts.detached {
            return inUse ? (.alive, "sem commits, com processo aberto") : (.empty, nil)
        }
        if ancestor || facts.contentIsInBase == true || mergedByPR { return (inUse ? .doneInUse : .dead, nil) }
        if facts.contentIsInBase == nil { return (.unknown, "não foi possível comparar com a branch padrão") }
        return (.alive, nil)
    }
}
