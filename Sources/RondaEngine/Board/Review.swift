import Foundation

/// Folha de uma worktree: o que está solto nela e o que dá para fazer.
public struct Review: Sendable, Equatable {
    public enum Reading: Sendable, Equatable { case loading, failed, ready(LooseWork) }

    public var worktree: Worktree
    public var reading = Reading.loading
    public var accounts: [ClaudeAccount]
    /// Conta em que a sessão vai abrir.
    public var account: ClaudeAccount
    /// Há conversa desta conta na pasta ou no projeto, ou o usuário a escolheu.
    public var isAccountKnown: Bool
    /// Última conversa que aconteceu nela. Fica só na tela.
    public var past: PastConversation?
    /// A pasta saiu do lugar, e a folha só mostra o retorno.
    public var isGone = false

    /// Linha dela na lista.
    public var row: String { Board.rowId(worktree) }
    /// Onde aparece o andamento das ações da folha.
    public var activity: String { Self.prefix + worktree.path }
    static let prefix = "folha|"
    public var title: String { worktree.title }
    public var project: String { (worktree.repository as NSString).lastPathComponent }
    public var work: LooseWork? { if case .ready(let work) = reading { work } else { nil } }
}
