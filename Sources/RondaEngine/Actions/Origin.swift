import Foundation

/// De onde veio o pedido.
public enum Origin: Sendable, CaseIterable { case mac, phone }

/// Pelo celular, encerrar o Tailscale ou a própria Ronda cortaria o acesso, sem ninguém no Mac para abri-los de novo.
extension Actions {
    func refuseCuttingAccess(_ target: ActionTarget) throws {
        guard origin == .phone else { return }
        switch target {
        case .worktree(let worktree), .folder(let worktree):
            // Rodando de dentro dela, como em desenvolvimento.
            if [Bundle.main.bundlePath, Bundle.main.executablePath].compactMap(\.self).contains(where: { PathMatch.contains(worktree.path, $0) }) { throw ActionError("a Ronda está rodando de dentro desta pasta. Só dá para apagar no Mac") }
        default: break
        }
        let roots: [Int32] = switch target {
        case .app(let app), .restartDocker(let app): [app.pid]
        case .background(let item): item.roots.map(\.pid)
        case .process(let item): [item.pid]
        case .copies(_, let items): items.map(\.pid)
        case .session(let session): [session.pid]
        case .stack, .worktree, .container, .tab, .folder, .disk, .files, .mainline: []
        }
        guard !roots.isEmpty else { return }
        // Vale a árvore de agora: o mesmo processo aparece como app, segundo plano, cópia, órfão e dono de porta.
        let tree = ProcessTree(processes.processes())
        if let kept = roots.lazy.flatMap({ tree.subtree(of: $0) }).compactMap({ Self.access($0, own: processes.own) }).first {
            throw ActionError("isso encerraria \(kept), e o iPhone perderia o acesso ao Mac. Só dá para fazer no Mac")
        }
    }

    private static func access(_ process: ProcessSample, own: Int32) -> String? {
        let path = process.path
        if isTailscale(path) { return "o Tailscale" }
        if process.pid == own || path.hasSuffix("/Ronda.app/Contents/MacOS/Ronda") { return "a Ronda" }
        return nil
    }

    fileprivate static func isTailscale(_ path: String) -> Bool {
        (path + "/").contains("/Tailscale.app/") || path.contains("/io.tailscale.") || ["tailscaled", "tailscale"].contains((path as NSString).lastPathComponent)
    }
}

extension ActionTarget {
    /// Explica já no primeiro toque, em vez de perguntar para depois recusar.
    var remoteRefusal: String? {
        guard case .app(let app) = self, Actions.isTailscale(app.path) else { return nil }
        return "É por ele que o iPhone chega ao Mac. Só dá para fechar no Mac"
    }

    /// O que quem está longe precisa saber antes de confirmar.
    var remoteWarning: String? {
        guard case .app(let app) = self, app.bundleId == "com.stablyai.orca" else { return nil }
        return "Se você está usando o Mac pelo Orca agora, a conexão cai. "
    }
}
