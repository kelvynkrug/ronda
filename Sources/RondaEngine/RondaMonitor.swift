import Foundation
import Observation

/// Mantém o quadro atualizado. Com o popover aberto lê a cada 2 s; fechado, uma vez por minuto e sem git.
@MainActor @Observable
public final class RondaMonitor {
    public private(set) var board: Board?
    public private(set) var isScanning = false

    @ObservationIgnored private let builder: SnapshotBuilder
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var scan: WorktreeScan?
    @ObservationIgnored private var inventory: DockerCollector.Inventory?
    @ObservationIgnored private var usage: [String: DockerCollector.Usage] = [:]
    @ObservationIgnored private var idle = IdleTracker()
    @ObservationIgnored private var snapshot: Snapshot?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var needsRescan = false

    private static let keptKey = "orfaosMantidos"
    private var kept: Set<String> { Set(defaults.stringArray(forKey: Self.keptKey) ?? []) }

    public init(builder: SnapshotBuilder = SnapshotBuilder(), defaults: UserDefaults = .standard) {
        self.builder = builder
        self.defaults = defaults
    }

    /// Primeira volta, para o ícone já nascer com o estado certo.
    public func start() {
        guard loops.isEmpty else { return }
        run(open: false)
    }

    public func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        // Ao abrir, a ordem volta a ser por peso; depois disso as linhas ficam no lugar.
        if open, let snapshot { board = Board(snapshot, keeping: kept) }
        run(open: open)
    }

    public func refresh() {
        Task { await scanWorktrees(); await sample() }
    }

    public func setKept(_ row: Board.Row, _ keep: Bool) {
        var keys = kept
        if keep { keys.insert(Board.keepKey(of: row)) } else { keys.remove(Board.keepKey(of: row)) }
        defaults.set(keys.sorted(), forKey: Self.keptKey)
        if let snapshot { board = Board(snapshot, keeping: keys, previous: board) }
    }

    private func run(open: Bool) {
        loops.forEach { $0.cancel() }
        loops = open
            ? [every(2) { await $0.sample() }, every(10) { await $0.readContainers() }, every(60) { await $0.scanAndFetch() }, followDocker()]
            : [every(60) { await $0.sample() }, every(300) { await $0.readDocker() }]
    }

    private func every(_ seconds: Double, _ work: @escaping @MainActor (RondaMonitor) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await work(self)
                try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(seconds / 10))
            }
        }
    }

    private func sample() async {
        if scan == nil { await scanWorktrees() }
        guard let scan else { return }
        var fresh = await builder.sample(scan, stacks: inventory?.stacks(usage: usage))
        // Uma amostra pedida antes pode terminar depois, e não pode sobrescrever a mais nova.
        if let snapshot, snapshot.generatedAt > fresh.generatedAt { return }
        idle.update(&fresh)
        snapshot = fresh
        board = Board(fresh, keeping: kept, previous: board)
    }

    private func scanWorktrees() async {
        guard !isScanning else { return needsRescan = true }
        isScanning = true
        repeat {
            needsRescan = false
            scan = await builder.scan()
        } while needsRescan
        isScanning = false
    }

    /// Mostra logo o que já se sabe e só refaz a varredura se o `origin` foi consultado, com sucesso ou não.
    private func scanAndFetch() async {
        await scanWorktrees()
        if await builder.fetchRemotes() { await scanWorktrees() }
    }

    private func readContainers() async { inventory = await DockerCollector.inventory(shell: builder.shell) }

    private func readDocker() async {
        await readContainers()
        guard let inventory else { return }
        // Leitura que falhou vem vazia: a anterior continua valendo.
        let fresh = await DockerCollector.usage(of: inventory, shell: builder.shell)
        if !fresh.isEmpty { usage = fresh }
    }

    private func followDocker() -> Task<Void, Never> {
        let shell = builder.shell
        return Task { [weak self] in
            // O fluxo acaba se o Docker parar, então tenta de novo para o caso de ele voltar.
            while !Task.isCancelled {
                for await line in DockerCollector.liveUsage(shell: shell) { self?.usage.merge(DockerCollector.parseStats(line)) { $1 } }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}
