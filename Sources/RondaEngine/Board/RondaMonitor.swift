import AppKit
import Observation

/// Mantém o quadro atualizado. Com o popover aberto lê a cada 2 s; fechado, uma vez por minuto e sem git.
@MainActor @Observable
public final class RondaMonitor {
    public private(set) var board: Board?
    public private(set) var isScanning = false
    /// Ações em curso ou recém-terminadas, pela linha em que aparecem.
    public private(set) var activities: [String: Activity] = [:]
    /// Mostra no Finder. `false` quando a pasta não existe.
    @ObservationIgnored var reveal: @MainActor (String) -> Bool = {
        guard FileManager.default.fileExists(atPath: $0) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)])
        return true
    }
    @ObservationIgnored var launch: @MainActor (String) -> Bool = { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }
    /// O que ocupa espaço fora das worktrees. Só é lido com a tela do disco aberta.
    public private(set) var disk = DiskInventory()
    /// Leitura em curso de cada parte. Só a mais nova vale.
    private var diskReads: [DiskInventory.Source: UUID] = [:]
    /// Já saiu do disco, e a linha só fica para mostrar o retorno.
    private var erased: Set<String> = []
    @ObservationIgnored private let diskCollector: DiskCollector
    /// Lê a última conversa de uma worktree.
    @ObservationIgnored var readPast: @Sendable (String) -> PastConversation? = { PastConversation.latest(in: $0) }
    /// Pastas de configuração das contas do Claude.
    @ObservationIgnored var accountFolders: @MainActor () -> [String] = { SessionCollector.defaultConfigDirs() }
    /// Lê do que se tratava uma sessão.
    @ObservationIgnored var readConversation: @Sendable (AgentSession) -> SessionStory? = { SessionStory.read($0) }
    /// Worktree aberta na folha.
    public private(set) var review: Review?
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Registro da última ação concluída em cada linha. Fica depois que o retorno sai da tela.
    private var settled: [String: HistoryEntry.ID] = [:]
    /// Como terminou cada lote, para quem o pediu fora da lista.
    private var ended: [String: Batch.Phase] = [:]
    /// Da mais nova para a mais antiga. `nil` quando o arquivo não pôde ser lido.
    public private(set) var history: [HistoryEntry]? = []

    /// Leituras dos últimos minutos de cada mostrador, para a dica mostrar a tendência.
    public private(set) var trends: [Meter.Kind: [Reading]] = [:]
    /// Agrupamento e ordem da lista. A escolha fica guardada.
    public private(set) var arrangement: Arrangement

    /// Linhas abertas. Vale enquanto o popover está na tela: o id leva o pid, que não serve para guardar.
    private var opened: Set<String> = []
    /// Do que se tratava cada sessão aberta e as abas de cada navegador aberto. Só para a tela.
    public private(set) var stories: [String: Story] = [:]
    public private(set) var tabs: [String: Tabs] = [:]

    public struct Story: Sendable, Equatable {
        /// `nil` quando não há conversa que a Ronda saiba ler.
        public var story: SessionStory?
        public var folder: String?
        public var isReading = true
        fileprivate var lastActivity: Date?
        fileprivate var isBusy = true
    }

    public struct Tabs: Sendable, Equatable {
        public enum State: Sendable, Equatable {
            /// O macOS ainda vai pedir a permissão.
            case locked
            case reading
            case ready(BrowserListing)
            case failed(String)
        }
        public var browser: String
        public var state: State
        fileprivate var pid: Int32
        fileprivate var readAt = Date.distantPast
        fileprivate var isBusy = false
    }

    public struct Reading: Sendable, Equatable { public var at: Date; public var percent: Double }

    public enum Activity: Sendable, Equatable {
        case confirming(String)
        case running(String)
        /// `undo` traz a ação que ainda pode ser desfeita.
        case done(String, undo: HistoryEntry?)
        case failed(String)
        /// Explicação pedida pelo usuário, sem nada feito.
        case note(String)

        public var isBusy: Bool { if case .running = self { true } else { false } }
        public var isQuestion: Bool { if case .confirming = self { true } else { false } }
    }

    @ObservationIgnored private let baseline: Baseline.Recorder
    @ObservationIgnored private var recordsBaseline = false
    @ObservationIgnored private var checkedDocker = false
    @ObservationIgnored private let builder: SnapshotBuilder
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var actions: Actions
    /// O item e a pergunta que estão na tela. A confirmação vale para eles, e não para o que o item virou depois.
    @ObservationIgnored private var questions: [String: (target: ActionTarget, text: String)] = [:]
    /// Linhas mexidas por outra: as cópias de um MCP e quem está numa porta. No meio da ação elas já podem ter saído da lista.
    @ObservationIgnored private var reached: [String: Set<String>] = [:]
    /// Lotes em confirmação, em andamento ou recém-terminados. A tela os recebe pelo quadro.
    @ObservationIgnored private var batches: [String: Batch] = [:]
    @ObservationIgnored private var dismissals: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var scan: WorktreeScan?
    @ObservationIgnored private var inventory: DockerCollector.Inventory?
    @ObservationIgnored private var usage: [String: DockerCollector.Usage] = [:]
    @ObservationIgnored private var idle = IdleTracker()
    @ObservationIgnored private var growth = GrowthTracker()
    @ObservationIgnored private var stacks = StackTracker()
    @ObservationIgnored private var snapshot: Snapshot?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var needsRescan = false

    private static let keptKey = "orfaosMantidos"
    private var kept: Set<String> { Set(defaults.stringArray(forKey: Self.keptKey) ?? []) }

    // MARK: regras de limpeza

    private static let rulesKey = "regras"
    public private(set) var rules: CleaningRules

    public func change(_ change: RuleChange) { use(change.applied(to: rules)) }

    /// Também desfaz uma mudança, devolvendo as regras de antes.
    public func use(_ rules: CleaningRules) {
        let hadShortLimit = self.rules.stackHours < CleaningRules.usual
        self.rules = rules
        if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.rulesKey) }
        snapshot?.apply(rules)
        redraw()
        if !hadShortLimit { Task { await readTraffic() } }
    }

    /// Os projetos de agora e os que já têm regra.
    public var ruleProjects: [(id: String, name: String)] {
        guard board != nil, let snapshot else { return [] }
        let present = snapshot.projects.map { (id: $0.id, name: $0.name) }, ids = Set(present.map(\.id))
        return (present + rules.spared.filter { !ids.contains($0.key) }.map { (id: $0.key, name: $0.value) })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Só um prazo curto depende da rede dos containers.
    private func readTraffic() async {
        guard rules.stackHours < CleaningRules.usual, let list = inventory?.stacks(usage: [:]), !list.isEmpty, let socket = await DockerTraffic.socket(shell: builder.shell) else { return }
        stacks.read(await DockerTraffic.collect(ids: list.flatMap(\.containers).map(\.id), socket: socket), of: list, at: Date())
    }

    private static let sectionsKey = "secoesAbertas"
    /// Escolha do usuário por seção. Sem escolha, abre a que tem algo pendente.
    private var sections: [String: Bool]

    public func isExpanded(_ id: String, default open: Bool) -> Bool { sections[id] ?? open }

    public func setExpanded(_ id: String, _ open: Bool) {
        sections[id] = open
        defaults.set(sections, forKey: Self.sectionsKey)
    }

    private static let groupingKey = "agrupar", orderKey = "ordenar"
    static let trendWindow: TimeInterval = 15 * 60

    public func arrange(by grouping: Arrangement.Grouping? = nil, order: Arrangement.Order? = nil) {
        arrangement = Arrangement(grouping: grouping ?? arrangement.grouping, order: order ?? arrangement.order)
        defaults.set(arrangement.grouping.rawValue, forKey: Self.groupingKey)
        defaults.set(arrangement.order.rawValue, forKey: Self.orderKey)
        redraw(keepingOrder: false)
    }

    public init(builder: SnapshotBuilder = SnapshotBuilder(), defaults: UserDefaults = .standard, history: History = History()) {
        self.builder = builder
        baseline = Baseline.Recorder(directory: history.directory)
        diskCollector = DiskCollector(shell: builder.shell, usage: builder.disk)
        // Fila própria: parar 12 containers não pode segurar as leituras da tela.
        actions = Actions(shell: Shell(tools: builder.shell.tools), history: history, pullRequests: builder.pullRequests)
        self.defaults = defaults
        arrangement = Arrangement(
            grouping: defaults.string(forKey: Self.groupingKey).flatMap(Arrangement.Grouping.init) ?? .project,
            order: defaults.string(forKey: Self.orderKey).flatMap(Arrangement.Order.init) ?? .memory
        )
        rules = CleaningRules.load(defaults, Self.rulesKey)
        sections = defaults.dictionary(forKey: Self.sectionsKey) as? [String: Bool] ?? [:]
    }

    public func recentBaseline() async throws -> Baseline.Summary { try await baseline.recent() }

    /// Primeira volta, para o ícone já nascer com o estado certo.
    public func start() {
        guard loops.isEmpty else { return }
        // A captura abre o popover sem iniciar o monitor da barra.
        recordsBaseline = true
        run(open: false)
        Task {
            actions.sessions.removeOldFiles()
            try? await actions.history.closeInterrupted()
            await readHistory()
        }
    }

    public func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if !open { (opened, stories, tabs) = ([], [:], [:]) }
        if !open { (questions.keys + batches.values.filter { $0.phase == .confirming }.map(\.id)).forEach(dismiss) }
        // Ao abrir, a ordem volta a ser por peso; depois disso as linhas ficam no lugar.
        if open { redraw(keepingOrder: !(activities.isEmpty && batches.isEmpty)) }
        run(open: open)
    }

    public func refresh() {
        Task {
            await scanWorktrees()
            await sample()
            // Pedido do usuário: a lista volta a ficar na ordem do que pesa agora.
            redraw(keepingOrder: !(activities.isEmpty && batches.isEmpty))
        }
    }

    public func setKept(_ row: Board.Row, _ keep: Bool) {
        var keys = kept
        if keep { keys.insert(Board.keepKey(of: row)) } else { keys.remove(Board.keepKey(of: row)) }
        defaults.set(keys.sorted(), forKey: Self.keptKey)
        redraw()
    }

    private func run(open: Bool) {
        loops.forEach { $0.cancel() }
        loops = open
            ? [every(2) { await $0.sample() }, every(10) { await $0.readContainers() }, every(60) { await $0.scanAndFetch() }, every(300) { await $0.readTraffic() }, followDocker()]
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
        // Sem CPU medida a primeira ordem não vale nada, então a lista pode se arrumar uma vez.
        let wasBlind = arrangement.order == .cpu && snapshot?.load.cpuPercent == nil
        var fresh = fresh
        fresh.apply(rules)
        snapshot = fresh
        redraw(keepingOrder: !wasBlind)
        followReview()
        followOpened()
        for gauge in board?.gauges ?? [] {
            guard let percent = gauge.percent else { continue }
            trends[gauge.kind] = (trends[gauge.kind] ?? []).filter { fresh.generatedAt.timeIntervalSince($0.at) < Self.trendWindow } + [Reading(at: fresh.generatedAt, percent: percent)]
        }
    }

    private func sample() async {
        // Fechado, nada mais refaz a varredura, e o registro do dia repetiria a contagem antiga.
        if scan.map({ recordsBaseline && !isOpen && Date().timeIntervalSince($0.at) > Baseline.interval }) ?? true { await scanWorktrees() }
        guard let scan else { return }
        let complete = recordsBaseline && checkedDocker && !isScanning && scan.isComplete
        var fresh = await builder.sample(scan, stacks: inventory?.stacks(usage: usage))
        // Uma amostra pedida antes pode terminar depois, e não pode sobrescrever a mais nova.
        if let snapshot, snapshot.generatedAt > fresh.generatedAt { return }
        idle.update(&fresh)
        growth.update(&fresh)
        stacks.mark(&fresh)
        #if DEBUG
        if showsSampleGrowth, !fresh.apps.isEmpty { fresh.apps[0].growth = Growth(bytes: 1_200 << 20, since: fresh.generatedAt - 2 * 3600) }
        #endif
        present(fresh)
        if complete { await baseline.observe(fresh) }
    }

    private func redraw(keepingOrder: Bool = true) {
        guard let snapshot else { return }
        board = Board(snapshot, arrangement: arrangement, keeping: kept, holding: Set(activities.keys), batches: batches, open: opened, previous: keepingOrder ? board : nil)
    }

    // MARK: ações

    /// Primeiro clique: pergunta quando há risco, senão já executa.
    /// A pergunta e o alvo saem do mesmo retrato, o de agora: a linha clicada pode ser de antes, como numa resposta da IA.
    public func act(on id: String) {
        guard activities[id]?.isBusy != true else { return }
        guard let snapshot, let row = row(id), let action = row.action else { return finish(.failed("o item não existe mais"), on: id) }
        switch action.effect {
        case .explain(let text): return finish(.note(text), on: id, after: 60)
        case .reveal(let path): return reveal(path) ? () : finish(.failed("a pasta não existe mais"), on: id)
        case .launch(let path): return launch(path) ? () : finish(.failed("não foi possível abrir"), on: id)
        case .review: return review(id)
        case .open: return
        case .end: break
        }
        guard let target = disk.item(id).map(ActionTarget.disk) ?? snapshot.target(of: row) else { return finish(.failed("o item não existe mais"), on: id) }
        if let question = action.confirmation { return ask(question, target, on: id) }
        perform(target, accepted: nil, idleFor: snapshot.shortLimit(of: target), on: id)
    }

    /// A lixeira ao lado do botão da worktree. Sempre pergunta, ou diz por que não dá.
    public func trashFolder(on id: String) {
        guard activities[id]?.isBusy != true else { return }
        guard let worktree = worktree(id), let removal = row(id)?.removal else { return finish(.failed("ela mudou, confira de novo"), on: id) }
        if case .explain(let text) = removal.effect { return finish(.note(text), on: id, after: 60) }
        ask(worktree.folderQuestion, .folder(worktree), on: id)
    }

    public func confirm(_ id: String) {
        guard let question = questions.removeValue(forKey: id) else { return dismiss(id) }
        perform(question.target, accepted: question.text, on: id)
    }

    /// O item como está agora, onde quer que ele apareça na lista. `nil` quando já não existe.
    public func row(_ id: String) -> Board.Row? {
        // O quadro muda junto com o retrato, e é ele que avisa a tela.
        guard board != nil, let snapshot else { return nil }
        if let item = disk.item(id) { return diskRow(item) }
        if let row = Board.inner(id, snapshot) { return row }
        if let row = (board.map { $0.repeated + $0.ports } ?? []).first(where: { $0.id == id }) { return row }
        guard var row = Board.catalog(snapshot).first(where: { $0.row.id == id }).map({ Board.opened($0.row, snapshot, opened) }) else { return nil }
        // Os itens de dentro vêm da lista, que os mantém no lugar e segura o que tem retorno na tela.
        if let shown = board?.groups.lazy.flatMap({ $0.rows + $0.quiet }).first(where: { $0.id == id }) { row.parts = shown.parts }
        return row
    }

    // MARK: disco

    public func diskRows(_ source: DiskInventory.Source) -> [Board.Row] { disk[source].filter { !erased.contains($0.id) || activities[$0.id] != nil }.map(diskRow) }

    private func diskRow(_ item: DiskItem) -> Board.Row { Board.row(item, restorable: restorableInTrash, xcode: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")?.path }, Date()) }

    private func restorableInTrash() -> Int {
        (history ?? []).filter {
            guard $0.canUndo, case .restoreWorktree(let trashed) = $0.undo, let path = trashed.trashedPath else { return false }
            return FileManager.default.fileExists(atPath: path)
        }.count
    }

    public var isReadingDisk: Bool { !diskReads.isEmpty }

    /// Cada parte aparece assim que chega: a Lixeira demora bem mais que o resto.
    /// `fresh` vale mais que a leitura em curso da mesma parte, que pode ter começado antes de algo sair.
    public func readDisk(_ sources: [DiskInventory.Source] = DiskInventory.Source.allCases, fresh: Bool = false) async {
        let sources = sources.filter { fresh || diskReads[$0] == nil }, read = UUID()
        for source in sources { diskReads[source] = read }
        await withTaskGroup(of: (DiskInventory.Source, (items: [DiskItem], newest: Int)?).self) { [diskCollector] group in
            for source in sources { group.addTask { (source, await diskCollector.read(source, fresh: fresh)) } }
            for await (source, result) in group where diskReads[source] == read {
                diskReads[source] = nil
                merge(source, result)
            }
        }
    }

    private func merge(_ source: DiskInventory.Source, _ result: (items: [DiskItem], newest: Int)?) {
        guard let result else {
            disk.items[source] = nil
            disk.failed.insert(source)
            return
        }
        // O que saiu e ainda tem retorno na tela fica até ele sumir.
        let found = Set(result.items.map(\.id)), held = disk[source].filter { !found.contains($0.id) && activities[$0.id] != nil }
        erased = erased.subtracting(found).union(held.map(\.id))
        disk.items[source] = result.items + held
        disk.failed.remove(source)
        if source == .images { disk.newestImages = result.newest }
    }

    // MARK: linhas abertas

    /// O Docker e o segundo plano são sempre os mesmos, então a escolha deles fica guardada.
    private static func isLasting(_ row: Board.Row) -> Bool { row.kind == .background }

    public func isOpen(_ row: Board.Row) -> Bool { Self.isLasting(row) ? isExpanded(row.id, default: false) : opened.contains(row.id) }

    /// Clique na linha: abre ou fecha o que há dentro. A worktree abre a folha dela.
    public func toggle(_ row: Board.Row) {
        if row.kind == .worktree { return review(row.id) }
        guard row.opens else { return }
        if Self.isLasting(row) { return setExpanded(row.id, !isOpen(row)) }
        if opened.remove(row.id) != nil { (stories[row.id], tabs[row.id]) = (nil, nil) } else { opened.insert(row.id) }
        redraw()
        followOpened()
    }

    private func followOpened() {
        guard let snapshot, !opened.isEmpty else { return }
        for session in snapshot.projects.flatMap(\.sessions) where opened.contains(Board.rowId(session)) { readStory(session) }
        for app in snapshot.apps where opened.contains(Board.rowId(app)) && app.bundleId.map(BrowserTabs.supported.contains) == true { readTabs(app) }
    }

    /// Só relê quando a conversa andou.
    private func readStory(_ session: AgentSession) {
        let id = Board.rowId(session), known = stories[id]
        guard known == nil || (known?.isBusy == false && known?.lastActivity != session.lastActivity) else { return }
        stories[id] = Story(story: known?.story, folder: session.cwd ?? session.projectDirectory, isReading: known == nil, lastActivity: session.lastActivity)
        let read = readConversation
        Task {
            let story = await Task.detached(priority: .userInitiated) { read(session) }.value
            guard opened.contains(id) else { return }
            stories[id]?.story = story
            stories[id]?.isReading = false
            stories[id]?.isBusy = false
        }
    }

    public func revealFolder(of row: Board.Row) {
        guard let folder = stories[row.id]?.folder else { return }
        if !reveal(folder) { finish(.failed("a pasta não existe mais"), on: row.id) }
    }

    private static let tabsInterval: TimeInterval = 4

    private func readTabs(_ app: MachineApp) {
        let id = Board.rowId(app), known = tabs[id]
        guard known?.isBusy != true, Date().timeIntervalSince(known?.readAt ?? .distantPast) >= Self.tabsInterval else { return }
        // Sem a permissão, quem decide pedir é o usuário, no botão.
        if known?.state == .locked { return }
        tabs[id] = known ?? Tabs(browser: app.name, state: .reading, pid: app.pid)
        let permission = actions.tabs.permission
        loadTabs(id) { await Task.detached { permission(app.pid) }.value }
    }

    /// O macOS mostra o pedido dele, uma vez.
    public func unlockTabs(_ id: String) {
        guard tabs[id]?.isBusy == false else { return }
        tabs[id]?.state = .reading
        loadTabs(id) { .granted }
    }

    private func loadTabs(_ id: String, _ permission: @escaping @Sendable () async -> BrowserTabs.Permission) {
        guard let pid = tabs[id]?.pid else { return }
        tabs[id]?.isBusy = true
        Task {
            let state: Tabs.State
            switch await permission() {
            case .unasked: state = .locked
            case .denied: state = .failed(BrowserTabs.deniedText)
            case .granted: do { state = .ready(try await actions.tabs.list(pid)) } catch { state = .failed((error as? ActionError)?.message ?? error.localizedDescription) }
            }
            guard var current = tabs[id] else { return }
            if case .ready(var fresh) = state, case .ready(let old) = current.state {
                // A aba recém-fechada fica até o retorno sair da tela.
                let present = Set(fresh.tabs.map(\.id))
                for (index, tab) in old.tabs.enumerated() where !present.contains(tab.id) && activities[Self.tabRow(tab, id)] != nil { fresh.tabs.insert(tab, at: min(index, fresh.tabs.count)) }
                current.state = .ready(fresh)
            } else { current.state = state }
            (current.isBusy, current.readAt) = (false, Date())
            tabs[id] = current
        }
    }

    #if DEBUG
    /// Abas de mentira, para as capturas nunca mostrarem as do usuário.
    public func useSampleTabs(_ script: String) { useSampleTabs(script) { _ in .granted } }

    func useSampleTabs(_ script: String, permission: @escaping @Sendable (Int32) -> BrowserTabs.Permission) {
        actions.tabs.osascript = script
        actions.tabs.permission = permission
    }

    /// Crescimento inventado no maior app: o de verdade leva horas para aparecer.
    @ObservationIgnored public var showsSampleGrowth = false

    /// Conversa de mentira, pelo mesmo motivo.
    public func useSampleStory(subject: String, request: String, reply: String, branch: String) {
        readConversation = { _ in SessionStory(subject: subject, request: request, reply: reply, branch: branch) }
    }
    #endif

    public static func tabRow(_ tab: BrowserTab, _ app: String) -> String { "aba|\(app)|\(tab.id)" }

    /// Sem pergunta: o navegador reabre a aba, e a própria página avisa quando há algo por salvar.
    public func close(_ tab: BrowserTab, in id: String) {
        guard let pid = tabs[id]?.pid else { return }
        perform(.tab(tab, browser: pid), accepted: nil, on: Self.tabRow(tab, id))
    }

    public func batch(_ id: String) -> Batch? { board?.batch(id) }

    /// Retrato de agora, para a conversa. Com o popover recém-aberto a varredura das worktrees ainda está no meio,
    /// e a anterior pode ter horas: vale esperar um pouco por ela.
    func latest() async -> Snapshot? {
        for _ in 0..<60 where isScanning && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        await sample()
        return snapshot
    }

    // MARK: folha da worktree

    private func worktree(_ id: String) -> Worktree? { snapshot?.projects.lazy.flatMap(\.worktrees).first { Board.rowId($0) == id } }

    private func review(_ id: String) {
        guard let worktree = worktree(id), FileManager.default.fileExists(atPath: worktree.path) else { return finish(.failed("a pasta não existe mais"), on: id) }
        let accounts = accountFolders().map(ClaudeAccount.init)
        let known = ClaudeAccount.last(in: [worktree.path, worktree.repository], among: accounts)
        let usual = accounts.first { $0.name == "padrão" } ?? ClaudeAccount(configDir: NSHomeDirectory() + "/.claude")
        review = Review(worktree: worktree, accounts: accounts, account: known ?? usual, isAccountKnown: known != nil)
        readReview()
        readPastConversation(worktree.path)
    }

    private func readPastConversation(_ path: String) {
        let read = readPast
        Task {
            let past = await Task.detached(priority: .userInitiated) { read(path) }.value
            guard review?.worktree.path == path else { return }
            review?.past = past
        }
    }

    /// Se a conversa da folha já está aberta em algum terminal.
    public var isPastOpen: Bool {
        guard let past = review?.past, let snapshot else { return false }
        return past.isOpen(in: snapshot.projects.flatMap(\.sessions))
    }

    public func resumePast() {
        guard let review, let past = review.past, activities[review.activity]?.isBusy != true else { return }
        dismiss(review.activity)
        show(.running("Abrindo a conversa"), on: review.activity)
        Task {
            do {
                try await actions.sessions.resume(past.ticket)
                finish(.done("Conversa aberta no terminal", undo: nil), on: review.activity)
            } catch { finish(Self.failure(error), on: review.activity) }
            await sample()
        }
    }

    public func closeReview() {
        if let review { dismiss(review.activity) }
        review = nil
    }

    public func choose(_ account: ClaudeAccount) {
        review?.account = account
        review?.isAccountKnown = true
        // A pergunta aberta falava da conta anterior.
        if let review { dismiss(review.activity) }
    }

    public func discardReviewed() {
        guard let review, let work = review.work else { return }
        guard activities[review.activity]?.isBusy != true else { return }
        ask(work.discardQuestion, .files(review.worktree, work), on: review.activity)
    }

    /// Apaga só a pasta. O trabalho fica na branch.
    public func trashReviewedFolder() {
        guard let review, activities[review.activity]?.isBusy != true else { return }
        ask(review.worktree.folderQuestion, .folder(review.worktree), on: review.activity)
    }

    public func takeReviewedToMain() {
        guard let review, let work = review.work else { return }
        perform(.mainline(review.worktree, work, review.account, isAccountKnown: review.isAccountKnown), accepted: nil, on: review.activity)
    }

    /// Texto do botão que confirma a pergunta aberta na folha.
    public func confirmTitle(_ id: String) -> String? {
        switch questions[id]?.target {
        case .files: "Descartar"
        case .folder: "Apagar"
        case .mainline: "Abrir"
        default: nil
        }
    }

    public func openTerminal() {
        guard let review else { return }
        Task { do { try await actions.sessions.openTerminal(in: review.worktree.path) } catch { warn(Self.failure(error), on: review.activity) } }
    }

    /// Aviso da folha que o causou. Não passa por cima de uma ação em curso, que manteria os botões travados, nem de uma pergunta.
    private func warn(_ activity: Activity, on id: String) {
        guard review?.activity == id, activities[id]?.isBusy != true, questions[id] == nil else { return }
        finish(activity, on: id)
    }

    /// Mostra no Finder a pasta da folha ou um arquivo dela.
    public func revealReviewed(_ file: String? = nil) {
        guard let review else { return }
        if !reveal(review.worktree.path + (file.map { "/" + $0 } ?? "")) { warn(.failed("não está mais lá"), on: review.activity) }
    }

    private func followReview() {
        guard let review else { return }
        let exists = FileManager.default.fileExists(atPath: review.worktree.path)
        self.review?.isGone = !exists
        // Com um retorno na tela, como o de restaurar, a folha espera ele sair.
        if let fresh = worktree(review.row) { self.review?.worktree = fresh } else if !exists, activities[review.activity] == nil { closeReview() }
    }

    private func readReview() {
        guard let review else { return }
        let path = review.worktree.path, repository = review.worktree.repository, shell = builder.shell
        let others = (scan?.worktrees ?? snapshot?.projects.flatMap(\.worktrees) ?? []).filter { $0.repository == repository && $0.path != path }
        let siblings = [LooseWork.Sibling(name: nil, path: repository)] + others.map { .init(name: $0.branch ?? ($0.path as NSString).lastPathComponent, path: $0.path) }
        reading?.cancel()
        reading = Task {
            let base = await WorktreeFactsReader(shell: shell).baseBranch(of: repository)
            let work = await LooseWorkReader(shell: shell).read(path, base: base, siblings: siblings)
            // Outra folha pode ter sido aberta, ou uma leitura mais nova pedida.
            guard !Task.isCancelled, self.review?.worktree.path == path else { return }
            self.review?.reading = work.map(Review.Reading.ready) ?? .failed
        }
    }

    private func ask(_ question: String, _ target: ActionTarget, on id: String) {
        finish(.confirming(question), on: id, after: 60)
        questions[id] = (target, question)
    }

    public func dismiss(_ id: String) {
        guard activities[id]?.isBusy != true, batches[id]?.phase != .running else { return }
        dismissals.removeValue(forKey: id)?.cancel()
        activities[id] = nil
        questions[id] = nil
        batches[id] = nil
        redraw()
    }

    /// Clique no cartão de tarefa ou em "Encerrar projeto". Recebe o lote como estava na tela, e é ele que roda.
    /// Encerrar projeto e liberar sempre perguntam, porque a lista do que entra só aparece depois do clique.
    public func start(_ batch: Batch) {
        guard batches[batch.id] == nil else { return }
        ended[batch.id] = nil
        var batch = batch
        if batch.canChoose || batch.hasRisk {
            batch.phase = .confirming
            show(batch)
            dismissLater(batch.id, after: 180)
        } else {
            run(batch)
        }
    }

    public func confirm(_ batch: Batch) {
        guard var asked = batches[batch.id], asked.phase == .confirming, !asked.included.isEmpty else { return }
        if asked.kind == .sweep {
            // A lista ficou parada na tela. O que voltou a ser usado sai dela, e o usuário confere de novo.
            let current = Set(snapshot?.sweep?.steps.map(\.id) ?? []), back = Set(asked.included.map(\.id)).subtracting(current)
            if !back.isEmpty {
                asked.leave(back, "não está mais parado")
                if asked.steps.isEmpty { asked.phase = .failed("Nada foi feito: o que estava na lista não está mais parado") }
                show(asked)
                return dismissLater(asked.id, after: 180)
            }
        }
        run(asked)
    }

    /// Marca ou desmarca um item na conferência.
    public func toggle(_ step: Batch.Step, in batch: Batch) {
        guard var asked = batches[batch.id], asked.phase == .confirming, asked.canChoose else { return }
        asked.toggle(step.id)
        show(asked)
        dismissLater(asked.id, after: 180)
    }

    private func run(_ batch: Batch) {
        dismissals.removeValue(forKey: batch.id)?.cancel()
        var batch = batch
        batch.steps = batch.included
        let taken = Set(batch.steps.map(\.id).filter(isBusy))
        if !taken.isEmpty {
            // Na tarefa um passo depende do outro, então ela espera inteira.
            batch.leave(batch.canChoose ? taken : Set(batch.steps.map(\.id)), "já está em andamento")
            // A lista mudou, então o usuário confere de novo.
            batch.phase = batch.steps.isEmpty ? .failed("Nada foi feito: já há uma ação em andamento nesses itens") : .confirming
            show(batch)
            return dismissLater(batch.id, after: batch.steps.isEmpty ? 12 : 180)
        }
        // Já marcado aqui, para um segundo clique não começar outro.
        var running = batch
        running.phase = .running
        show(running)
        Task { [batch] in
            let end = await actions.run(batch) { await self.show($0) }
            show(end)
            ended[end.id] = end.phase
            // Com falha o cartão fica até o usuário ler.
            if case .done = end.phase { dismissLater(end.id, after: 12) }
            await readDocker()
            await reload(nil)
        }
    }

    /// O item já está numa ação própria ou num lote em andamento.
    private func isBusy(_ id: String) -> Bool { activities[id]?.isBusy == true || isInRunningBatch(id) || clashesWithDocker(id) || clashesWithOwner(id) }

    /// A linha de fora e os itens de dentro dela não podem ser encerrados ao mesmo tempo.
    private func clashesWithOwner(_ id: String) -> Bool {
        func isMoving(_ other: String) -> Bool { activities[other]?.isBusy == true || isInRunningBatch(other) || reached.contains { $0.key != id && $0.value.contains(other) } }
        if reached.contains(where: { $0.key != id && $0.value.contains(id) }) { return true }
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

    private var isDockerBusy: Bool { [Board.dockerId, Board.dockerMemoryId].contains { activities[$0]?.isBusy == true } }

    /// Reiniciar o Docker sobe o que estava no ar no começo. Uma stack parada no meio disso voltaria, então um espera o outro.
    private func clashesWithDocker(_ id: String) -> Bool {
        let whole = [Board.dockerId, Board.dockerMemoryId]
        func isStack(_ id: String) -> Bool { id.hasPrefix("stack|") || id.hasPrefix("container|") }
        // Sem o Docker respondendo não há como ver se uma stack usa a pasta, e ela voltaria com a pasta na Lixeira.
        if id.hasPrefix("worktree|") || id.hasPrefix("disk|image|") { return isDockerBusy }
        guard whole.contains(id) || isStack(id) else { return false }
        let others = activities.filter { $0.value.isBusy }.map(\.key) + reached.values.flatMap(\.self) + batches.values.filter { $0.phase == .running }.flatMap(\.covered)
        return others.contains { $0 != id && (whole.contains($0) || (whole.contains(id) && isStack($0))) }
    }

    private func isInRunningBatch(_ id: String) -> Bool { batches.values.contains { $0.phase == .running && $0.covered.contains(id) } }

    private func show(_ batch: Batch) {
        batches[batch.id] = batch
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

    /// `idleFor` é o prazo curto pelo qual a stack aparece como parada, conferido de novo antes de parar.
    private func perform(_ target: ActionTarget, accepted: String?, idleFor limit: TimeInterval? = nil, on id: String) {
        guard activities[id]?.isBusy != true else { return }
        guard !isInRunningBatch(id) else { return finish(.failed("já está em andamento"), on: id) }
        var isTrashingFolder: Bool { if case .folder = target { true } else { false } }
        guard !clashesWithDocker(id), !(isTrashingFolder && isDockerBusy) else { return finish(.failed("há outra ação em curso no Docker, espere ela terminar"), on: id) }
        guard !clashesWithOwner(id) else { return finish(.failed("há outra ação em curso nele, espere ela terminar"), on: id) }
        show(.running("Conferindo"), on: id)
        if case .copies(_, let items) = target { reached[id] = Set(items.flatMap { [$0.id, $0.owner] }) }
        if let owner = snapshot?.portOwner(id) { reached[id] = [owner] }
        Task {
            do {
                let entry = try await actions.perform(target, accepted: accepted, idleFor: limit) { await self.show(.running($0), on: id) }
                reached[id] = nil
                settled[id] = entry.id
                finish(.done(entry.detail, undo: entry.undo == .none ? nil : entry), on: id)
                if case .disk(let item) = target { return await reloadDisk(item) }
                // Reiniciar não deixa o que desfazer, mas troca tudo o que se sabia dos containers.
                if case .restartDocker = target { await readDocker() }
                // Sem desfazer, nada mais avisa que o container parou.
                if case .container = target, entry.undo == .none { await readDocker() }
                if case .tab = target { return await readHistory() }
                await reload(entry.undo)
            } catch let error as ActionError where error.needsConfirmation || error.question != nil {
                reached[id] = nil
                ask(error.question ?? error.message, target, on: id)
            } catch {
                reached[id] = nil
                finish(Self.failure(error), on: id)
                if case .disk(let item) = target { return await reloadDisk(item) }
                if case .tab = target { return await readHistory() }
                await reload(nil)
            }
        }
    }

    /// O que a Ronda já fez com o item, como está no histórico. Desfeito, não vale mais.
    public func outcome(of id: String) -> HistoryEntry? { settled[id].flatMap { entry in history?.first { $0.id == entry && $0.state != .undone } } }

    /// Resultado do último lote com este id.
    public func ending(of id: String) -> Batch.Phase? { ended[id] }

    private static func failure(_ error: any Error, hint: String = "") -> Activity { .failed(((error as? ActionError)?.message ?? error.localizedDescription) + hint) }

    private func show(_ activity: Activity, on id: String) {
        dismissals.removeValue(forKey: id)?.cancel()
        activities[id] = activity
    }

    /// O retorno sai sozinho depois de um tempo. O histórico continua permitindo desfazer.
    private func finish(_ activity: Activity, on id: String, after seconds: Double = 12) {
        show(activity, on: id)
        dismissLater(id, after: seconds)
    }

    private func dismissLater(_ id: String, after seconds: Double) {
        dismissals.removeValue(forKey: id)?.cancel()
        dismissals[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.dismiss(id) }
        }
    }

    private func reloadDisk(_ item: DiskItem) async {
        if case .done = activities[item.id] { erased.insert(item.id) }
        let source: DiskInventory.Source = switch item.kind { case .simulator: .simulators; case .image: .images; case .npmCache: .npm; case .runtime: .runtimes; case .trash: .trash }
        async let reading: Void = readDisk([source], fresh: true)
        await readHistory()
        await reading
    }

    private func reload(_ changed: Undo?) async {
        await readHistory()
        switch changed {
        case .startStack: await readDocker()
        case .openApp(let path) where path.hasSuffix("/Docker.app"): await readDocker()
        case .resumeSession, .openApp, .bootSimulator, .some(.none): break
        case .restoreWorktree, .restoreFiles, nil: await scanWorktrees()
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
        // A main ou outra worktree podem ter mudado sem que esta mude.
        readReview()
    }

    /// Mostra logo o que já se sabe e só refaz a varredura se o `origin` foi consultado, com sucesso ou não.
    private func scanAndFetch() async {
        await scanWorktrees()
        if await builder.fetchRemotes() { await scanWorktrees() }
    }

    private func readContainers() async {
        inventory = await DockerCollector.inventory(shell: builder.shell)
        checkedDocker = true
    }

    private func readDocker() async {
        await readContainers()
        guard let inventory else { return }
        // Leitura que falhou vem vazia: a anterior continua valendo.
        let fresh = await DockerCollector.usage(of: inventory, shell: builder.shell)
        if !fresh.isEmpty { usage = fresh }
        await readTraffic()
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
