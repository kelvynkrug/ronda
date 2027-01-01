import Foundation
import Observation

/// O que ocupa espaço fora das worktrees, lido por partes.
/// `keeping` diz se a linha ainda tem um retorno na tela, que segura o que já saiu.
@MainActor @Observable final class DiskTracker {
    private(set) var inventory = DiskInventory()
    /// Leitura em curso de cada parte. Só a mais nova vale.
    private var reads: [DiskInventory.Source: UUID] = [:]
    /// Já saiu do disco, e a linha só fica para mostrar o retorno.
    private var erased: Set<String> = []
    @ObservationIgnored private let collector: DiskCollector

    init(collector: DiskCollector) { self.collector = collector }

    var isReading: Bool { !reads.isEmpty }

    func items(_ source: DiskInventory.Source, keeping: @MainActor (String) -> Bool) -> [DiskItem] { inventory[source].filter { !erased.contains($0.id) || keeping($0.id) } }

    #if DEBUG
    /// Itens inventados, para as capturas não lerem o disco de ninguém.
    func useSample(_ items: [DiskInventory.Source: [DiskItem]]) { (inventory.items, isSample) = (items, true) }
    @ObservationIgnored private var isSample = false
    #endif

    func markErased(_ id: String) { erased.insert(id) }

    /// Cada parte aparece assim que chega: a Lixeira demora bem mais que o resto.
    /// `fresh` vale mais que a leitura em curso da mesma parte, que pode ter começado antes de algo sair.
    func read(_ sources: [DiskInventory.Source], fresh: Bool, keeping: @MainActor (String) -> Bool) async {
        #if DEBUG
        if isSample { return }
        #endif
        let sources = sources.filter { fresh || reads[$0] == nil }, read = UUID()
        for source in sources { reads[source] = read }
        await withTaskGroup(of: (DiskInventory.Source, [DiskItem]?).self) { [collector] group in
            for source in sources { group.addTask { (source, await collector.read(source, fresh: fresh)) } }
            for await (source, result) in group where reads[source] == read {
                reads[source] = nil
                merge(source, result, keeping: keeping)
            }
        }
    }

    private func merge(_ source: DiskInventory.Source, _ result: [DiskItem]?, keeping: @MainActor (String) -> Bool) {
        guard let result else {
            inventory.items[source] = nil
            inventory.failed.insert(source)
            return
        }
        // O que saiu e ainda tem retorno na tela fica até ele sumir.
        let found = Set(result.map(\.id)), held = inventory[source].filter { !found.contains($0.id) && keeping($0.id) }
        erased = erased.subtracting(found).union(held.map(\.id))
        inventory.items[source] = result + held
        inventory.failed.remove(source)
    }
}
