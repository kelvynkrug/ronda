import Foundation

/// O que se sabe dos containers entre uma leitura e outra.
@MainActor final class DockerTracker {
    private let shell: Shell
    private var inventory: DockerCollector.Inventory?
    private var usage: [String: DockerCollector.Usage] = [:]
    private var quiet = StackTracker()
    /// Já houve uma leitura, mesmo que o Docker não tenha respondido.
    private(set) var hasChecked = false

    init(shell: Shell) { self.shell = shell }

    /// `nil` quando o Docker está ausente, parado ou ainda não foi lido.
    var stacks: [DockerStack]? { inventory?.stacks(usage: usage) }

    func mark(_ snapshot: inout Snapshot) { quiet.mark(&snapshot) }

    func readContainers() async {
        inventory = await DockerCollector.inventory(shell: shell)
        hasChecked = true
    }

    func read() async {
        await readContainers()
        guard let inventory else { return }
        // Leitura que falhou vem vazia: a anterior continua valendo.
        let fresh = await DockerCollector.usage(of: inventory, shell: shell)
        if !fresh.isEmpty { usage = fresh }
    }

    func readTraffic() async {
        guard let list = inventory?.stacks(usage: [:]), !list.isEmpty, let socket = await DockerTraffic.socket(shell: shell) else { return }
        quiet.read(await DockerTraffic.collect(ids: list.flatMap(\.containers).map(\.id), socket: socket), of: list, at: Date())
    }

    func follow() -> Task<Void, Never> {
        let shell = shell
        return Task { [weak self] in
            // O fluxo acaba se o Docker parar, então tenta de novo para o caso de ele voltar.
            while !Task.isCancelled {
                for await line in DockerCollector.liveUsage(shell: shell) { self?.usage.merge(DockerCollector.parseStats(line)) { $1 } }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}
