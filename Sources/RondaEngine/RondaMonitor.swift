import Foundation
import Observation

/// Mantém o quadro atualizado. Com o popover aberto lê a cada 2 s; fechado, uma vez por minuto e sem git.
@MainActor @Observable
public final class RondaMonitor {
    public private(set) var board: Board?
    public private(set) var isScanning = false
    /// Ações em curso ou recém-terminadas, pela linha em que aparecem.
    public private(set) var activities: [String: Activity] = [:]
    /// Da mais nova para a mais antiga. `nil` quando o arquivo não pôde ser lido.
    public private(set) var history: [HistoryEntry]? = []

    public enum Activity: Sendable, Equatable {
        case confirming(String)
        case running(String)
        /// `undo` traz a ação que ainda pode ser desfeita.
        case done(String, undo: HistoryEntry?)
        case failed(String)

        public var isBusy: Bool { if case .running = self { true } else { false } }
    }

    @ObservationIgnored private let builder: SnapshotBuilder
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let actions: Actions
    /// O item e a pergunta que estão na tela. A confirmação vale para eles, e não para o que o item virou depois.
    @ObservationIgnored private var questions: [String: (target: ActionTarget, text: String)] = [:]
    @ObservationIgnored private var dismissals: [String: Task<Void, Never>] = [:]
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

    public init(builder: SnapshotBuilder = SnapshotBuilder(), defaults: UserDefaults = .standard, history: History = History()) {
        self.builder = builder
        // Fila própria: parar 12 containers não pode segurar as leituras da tela.
        actions = Actions(shell: Shell(tools: builder.shell.tools), history: history)
        self.defaults = defaults
    }

    /// Primeira volta, para o ícone já nascer com o estado certo.
    public func start() {
        guard loops.isEmpty else { return }
        run(open: false)
        Task {
            try? await actions.history.closeInterrupted()
            await readHistory()
        }
    }

    public func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if !open { questions.keys.forEach(dismiss) }
        // Ao abrir, a ordem volta a ser por peso; depois disso as linhas ficam no lugar.
        if open, let snapshot { board = Board(snapshot, keeping: kept, holding: Set(activities.keys), previous: activities.isEmpty ? nil : board) }
        run(open: open)
    }

    public func refresh() {
        Task { await scanWorktrees(); await sample() }
    }

    public func setKept(_ row: Board.Row, _ keep: Bool) {
        var keys = kept
        if keep { keys.insert(Board.keepKey(of: row)) } else { keys.remove(Board.keepKey(of: row)) }
        defaults.set(keys.sorted(), forKey: Self.keptKey)
        if let snapshot { board = Board(snapshot, keeping: keys, holding: Set(activities.keys), previous: board) }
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

    /// Troca o retrato atual, também usado pelos testes.
    func present(_ fresh: Snapshot) {
        snapshot = fresh
        redraw()
    }

    private func sample() async {
        if scan == nil { await scanWorktrees() }
        guard let scan else { return }
        var fresh = await builder.sample(scan, stacks: inventory?.stacks(usage: usage))
        // Uma amostra pedida antes pode terminar depois, e não pode sobrescrever a mais nova.
        if let snapshot, snapshot.generatedAt > fresh.generatedAt { return }
        idle.update(&fresh)
        present(fresh)
    }

    private func redraw() {
        guard let snapshot else { return }
        board = Board(snapshot, keeping: kept, holding: Set(activities.keys), previous: board)
    }

    // MARK: ações

    /// Primeiro clique: pergunta quando há risco, senão já executa.
    public func act(on row: Board.Row) {
        guard let action = row.action, activities[row.id]?.isBusy != true else { return }
        guard let target = snapshot?.target(of: row) else { return finish(.failed("o item não existe mais"), on: row.id) }
        if let question = action.confirmation { return ask(question, target, on: row.id) }
        perform(target, accepted: nil, on: row.id)
    }

    public func confirm(_ row: Board.Row) {
        guard let question = questions.removeValue(forKey: row.id) else { return dismiss(row.id) }
        perform(question.target, accepted: question.text, on: row.id)
    }

    private func ask(_ question: String, _ target: ActionTarget, on id: String) {
        finish(.confirming(question), on: id, after: 60)
        questions[id] = (target, question)
    }

    public func dismiss(_ id: String) {
        guard activities[id]?.isBusy != true else { return }
        dismissals.removeValue(forKey: id)?.cancel()
        activities[id] = nil
        questions[id] = nil
        redraw()
    }

    /// Linha da ação na tela de histórico.
    public static func historyRow(_ entry: HistoryEntry) -> String { "historico|\(entry.id)" }

    /// `id` é a linha que mostra o andamento: a do próprio item ou a do histórico.
    public func undo(_ entry: HistoryEntry, on id: String) {
        guard activities[id]?.isBusy != true else { return }
        show(.running(entry.undo.progress), on: id)
        Task {
            do { finish(.done(try await actions.undo(entry), undo: nil), on: id) } catch {
                await readHistory()
                // Na linha do item o botão some com o aviso, então diz onde ele continua.
                let canRetry = id != Self.historyRow(entry) && history?.first { $0.id == entry.id }?.canUndo == true
                finish(Self.failure(error, hint: canRetry ? ". Dá para tentar de novo pelo Histórico" : ""), on: id)
            }
            await reload(entry.undo)
        }
    }

    private func perform(_ target: ActionTarget, accepted: String?, on id: String) {
        guard activities[id]?.isBusy != true else { return }
        show(.running("Conferindo"), on: id)
        Task {
            do {
                let entry = try await actions.perform(target, accepted: accepted) { await self.show(.running($0), on: id) }
                finish(.done(entry.detail, undo: entry.undo == .none ? nil : entry), on: id)
                await reload(entry.undo)
            } catch let error as ActionError where error.needsConfirmation {
                ask(error.message, target, on: id)
            } catch {
                finish(Self.failure(error), on: id)
                await reload(nil)
            }
        }
    }

    private static func failure(_ error: any Error, hint: String = "") -> Activity { .failed(((error as? ActionError)?.message ?? error.localizedDescription) + hint) }

    private func show(_ activity: Activity, on id: String) {
        dismissals.removeValue(forKey: id)?.cancel()
        activities[id] = activity
    }

    /// O retorno sai sozinho depois de um tempo. O histórico continua permitindo desfazer.
    private func finish(_ activity: Activity, on id: String, after seconds: Double = 12) {
        show(activity, on: id)
        dismissals[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.dismiss(id) }
        }
    }

    private func reload(_ changed: Undo?) async {
        await readHistory()
        switch changed {
        case .startStack: await readDocker()
        case .resumeSession, .some(.none): break
        case .restoreWorktree, nil: await scanWorktrees()
        }
        await sample()
    }

    private func readHistory() async { history = try? await actions.history.entries() }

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
