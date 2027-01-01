import Foundation

/// O que já está em andamento, para uma ação não atropelar outra.
/// É uma foto: vale só no momento em que foi tirada.
struct ActionLocks {
    let activities: [String: RondaMonitor.Activity]
    let reached: [String: Set<String>]
    let batches: [String: Batch]
    let snapshot: Snapshot?

    /// A folha e a linha da worktree são a mesma pasta, e cada uma pode estar aberta numa tela.
    private func twin(_ id: String) -> String? {
        if id.hasPrefix(Review.prefix) { return "worktree|" + id.dropFirst(Review.prefix.count) }
        return id.hasPrefix("worktree|") ? Review.prefix + id.dropFirst("worktree|".count) : nil
    }

    /// O item já está numa ação própria ou num lote em andamento.
    func isBusy(_ id: String) -> Bool { activities[id]?.isBusy == true || isInRunningBatch(id) || clashesWithDocker(id) || clashesWithOwner(id) }

    /// A linha de fora e os itens de dentro dela não podem ser encerrados ao mesmo tempo.
    func clashesWithOwner(_ id: String) -> Bool {
        func isMoving(_ other: String) -> Bool { activities[other]?.isBusy == true || isInRunningBatch(other) || reached.contains { $0.key != id && $0.value.contains(other) } }
        if reached.contains(where: { $0.key != id && $0.value.contains(id) }) { return true }
        if let twin = twin(id) { return isMoving(twin) }
        if let snapshot, let command = snapshot.repeatedCommands.first(where: { Board.rowId($0) == id }) {
            return snapshot.copies(of: command).contains { isMoving($0.item.id) || isMoving($0.item.owner) }
        }
        if let owner = snapshot?.portOwner(id) { return isMoving(owner) || clashesWithOwner(owner) || clashesWithDocker(owner) }
        if let item = snapshot?.process(id) { return isMoving(item.owner) }
        if let found = snapshot?.container(id) { return isMoving(Board.rowId(found.stack)) }
        if snapshot?.inside[id]?.contains(where: { isMoving($0.id) }) == true { return true }
        guard let stack = snapshot?.projects.lazy.flatMap(\.stacks).first(where: { Board.rowId($0) == id }) else { return false }
        return stack.containers.contains { isMoving(Board.rowId($0)) }
    }

    var isDockerBusy: Bool { [Board.dockerId, Board.dockerMemoryId].contains { activities[$0]?.isBusy == true } }

    /// Reiniciar o Docker sobe o que estava no ar no começo. Uma stack parada no meio disso voltaria, então um espera o outro.
    func clashesWithDocker(_ id: String) -> Bool {
        let whole = [Board.dockerId, Board.dockerMemoryId]
        func isStack(_ id: String) -> Bool { id.hasPrefix("stack|") || id.hasPrefix("container|") }
        // Sem o Docker respondendo não há como ver se uma stack usa a pasta, e ela voltaria com a pasta na Lixeira.
        if id.hasPrefix("worktree|") || id.hasPrefix("disk|image|") { return isDockerBusy }
        guard whole.contains(id) || isStack(id) else { return false }
        let others = activities.filter { $0.value.isBusy }.map(\.key) + reached.values.flatMap(\.self) + batches.values.filter { $0.phase == .running }.flatMap(\.covered)
        return others.contains { $0 != id && (whole.contains($0) || (whole.contains(id) && isStack($0))) }
    }

    func isInRunningBatch(_ id: String) -> Bool { batches.values.contains { $0.phase == .running && $0.covered.contains(id) } }
}
