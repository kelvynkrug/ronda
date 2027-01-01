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
    public var disk: DiskInventory { diskTracker.inventory }
    @ObservationIgnored private let diskTracker: DiskTracker
    /// Lê a última conversa de uma worktree.
    @ObservationIgnored var readPast: @Sendable (String) -> PastConversation? = { PastConversation.latest(in: $0) }
    /// Pastas de configuração das contas do Claude.
    @ObservationIgnored var accountFolders: @MainActor () -> [String] = { SessionCollector.defaultConfigDirs() }
    /// Worktree aberta na folha de cada tela.
    private var reviews: [Origin: Review] = [:]
    public var review: Review? { review(on: .mac) }
    public func review(on viewer: Origin) -> Review? { reviews[viewer] }
    @ObservationIgnored private var reading: [Origin: Task<Void, Never>] = [:]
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

    @ObservationIgnored private let openRows = OpenRows()
    @ObservationIgnored private let phoneRows = OpenRows()
    private func rows(on viewer: Origin) -> OpenRows { viewer == .mac ? openRows : phoneRows }
    var readConversation: @Sendable (AgentSession) -> SessionStory? {
        get { openRows.readConversation }
        set { (openRows.readConversation, phoneRows.readConversation) = (newValue, newValue) }
    }
    public var stories: [String: Story] { stories(on: .mac) }
    public var tabs: [String: Tabs] { tabs(on: .mac) }
    public func stories(on viewer: Origin) -> [String: Story] { rows(on: viewer).stories }
    public func tabs(on viewer: Origin) -> [String: Tabs] { rows(on: viewer).tabs }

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
    @ObservationIgnored private let builder: SnapshotBuilder
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var actions: Actions
    /// O item e a pergunta que estão na tela. A confirmação vale para eles, e não para o que o item virou depois.
    private var questions: [String: Question] = [:]

    private struct Question {
        var target: ActionTarget
        /// Texto que a ação confere de novo. `nil` quando ela não perguntaria nada no Mac.
        var accepted: String?
        var idleFor: TimeInterval?
        var origin: Origin
        let number = UUID()
    }
    /// Linhas mexidas por outra: as cópias de um MCP e quem está numa porta. No meio da ação elas já podem ter saído da lista.
    @ObservationIgnored private var reached: [String: Set<String>] = [:]
    /// Lotes em confirmação, em andamento ou recém-terminados. A tela os recebe pelo quadro.
    private var batches: [String: Batch] = [:]
    @ObservationIgnored private var dismissals: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var scan: WorktreeScan?
    @ObservationIgnored private let docker: DockerTracker
    @ObservationIgnored private var idle = IdleTracker()
    @ObservationIgnored private var growth = GrowthTracker()
    @ObservationIgnored private var snapshot: Snapshot?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    /// Telas abertas agora. O popover pode avisar mais de uma vez que fechou.
    @ObservationIgnored private var viewers: Set<Origin> = []
    var isOpen: Bool { !viewers.isEmpty }
    @ObservationIgnored private var needsRescan = false

    private static let keptKey = "orfaosMantidos"
    private var kept: Set<String> { Set(defaults.stringArray(forKey: Self.keptKey) ?? []) }

    // MARK: pastas de projetos

    public private(set) var folders: [ProjectFolder] = []

    public func checkFolder(_ path: String) throws { _ = try builder.folders.check(path) }

    public func addFolder(_ path: String) throws {
        let path = try builder.folders.add(path)
        show(ProjectFolder(path: path, state: .searching, isAutomatic: folders.first { $0.path == path }?.isAutomatic ?? false))
    }

    /// A Ronda só para de olhar: nada sai do disco. A que ela acha sozinha continua na lista, para poder voltar.
    public func removeFolder(_ folder: ProjectFolder) {
        builder.folders.remove(folder.path)
        show(ProjectFolder(path: folder.path, state: .removed, isAutomatic: folder.isAutomatic))
    }

    private func show(_ folder: ProjectFolder) {
        builder.folders.save(defaults)
        folders = (folders.filter { $0.path != folder.path } + (folder.state != .removed || folder.isAutomatic ? [folder] : [])).sorted { $0.path < $1.path }
        refresh()
    }

    // MARK: regras de limpeza

    private static let rulesKey = "regras"
    public private(set) var rules: CleaningRules

    public func change(_ change: RuleChange) {
        let rules = change.applied(to: rules)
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
        guard rules.stackHours < CleaningRules.usual else { return }
        await docker.readTraffic()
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
        docker = DockerTracker(shell: builder.shell)
        diskTracker = DiskTracker(collector: DiskCollector(shell: builder.shell, usage: builder.disk, folders: builder.folders))
        // Fila própria: parar 12 containers não pode segurar as leituras da tela.
        actions = Actions(shell: Shell(tools: builder.shell.tools), history: history, pullRequests: builder.pullRequests)
        actions.disk.folders = builder.folders
        builder.folders.load(defaults)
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

    public func setOpen(_ open: Bool, on viewer: Origin = .mac) {
        guard open != viewers.contains(viewer) else { return }
        let wasOpen = isOpen
        if open { viewers.insert(viewer) } else { viewers.remove(viewer) }
        // Cada tela leva o que é dela ao sair. A folha do Mac continua lá para quando ele voltar.
        if !open {
            rows(on: viewer).closeAll()
            if viewer == .phone { closeReview(on: .phone) }
            (questions.filter { $0.value.origin == viewer }.map(\.key) + batches.values.filter { $0.phase == .confirming && $0.owner == viewer }.map(\.id)).forEach(dismiss)
        }
        // Ao abrir, a ordem volta a ser por peso; depois disso as linhas ficam no lugar.
        if open, viewer == .mac || !wasOpen { redraw(keepingOrder: !isHolding(on: .mac)) }
        if isOpen != wasOpen { run(open: isOpen) }
    }

    @discardableResult public func refresh(from origin: Origin = .mac) -> Task<Void, Never> {
        Task {
            await scanWorktrees()
            await sample()
            // Pedido do usuário: a lista volta a ficar na ordem do que pesa agora, só na tela em que ele pediu.
            if origin == .mac { redraw(keepingOrder: !isHolding(on: .mac)) }
        }
    }

    /// Há pergunta, andamento ou retorno em alguma linha desta tela, e mudar a ordem a tiraria de debaixo do dedo.
    public func isHolding(on viewer: Origin) -> Bool { !(activities(on: viewer).isEmpty && batches(on: viewer).isEmpty) }

    public func setKept(_ row: Board.Row, _ keep: Bool) {
        var keys = kept
        if keep { keys.insert(Board.keepKey(of: row)) } else { keys.remove(Board.keepKey(of: row)) }
        defaults.set(keys.sorted(), forKey: Self.keptKey)
        redraw()
    }

    private func run(open: Bool) {
        loops.forEach { $0.cancel() }
        loops = open
            ? [every(2) { await $0.sample() }, every(10) { await $0.docker.readContainers() }, every(60) { await $0.scanAndFetch() }, every(300) { await $0.readTraffic() }, docker.follow()]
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
        let complete = recordsBaseline && docker.hasChecked && !isScanning && scan.isComplete
        var fresh = await builder.sample(scan, stacks: docker.stacks)
        // Uma amostra pedida antes pode terminar depois, e não pode sobrescrever a mais nova.
        if let snapshot, snapshot.generatedAt > fresh.generatedAt { return }
        idle.update(&fresh)
        growth.update(&fresh)
        docker.mark(&fresh)
        #if DEBUG
        if showsSampleGrowth, !fresh.apps.isEmpty { fresh.apps[0].growth = Growth(bytes: 1_200 << 20, since: fresh.generatedAt - 2 * 3600) }
        #endif
        present(fresh)
        if complete { await baseline.observe(fresh) }
    }

    private func redraw(keepingOrder: Bool = true) {
        guard let snapshot else { return }
        board = Board(snapshot, arrangement: arrangement, keeping: kept, holding: Set(activities(on: .mac).keys), batches: batches(on: .mac), open: openRows.ids, previous: keepingOrder ? board : nil)
    }

    /// A conferência aberta em outra tela aparece nesta como lote ainda oferecido.
    private func batches(on viewer: Origin) -> [String: Batch] { batches.filter { $0.value.phase != .confirming || $0.value.owner == viewer } }

    /// O que a linha mostra nesta tela. A pergunta é só de quem a abriu, e a outra continua vendo o botão.
    public func activity(_ id: String, on viewer: Origin = .mac) -> Activity? {
        guard let activity = activities[id] else { return nil }
        return activity.isQuestion && questions[id]?.origin != viewer ? nil : activity
    }
    private func activities(on viewer: Origin) -> [String: Activity] { activities.filter { activity($0.key, on: viewer) != nil } }

    // MARK: ações

    /// Primeiro clique: pergunta quando há risco, senão já executa.
    /// A pergunta e o alvo saem do mesmo retrato, o de agora: a linha clicada pode ser de antes, como numa resposta da IA.
    /// Pelo celular só o botão cheio age num toque, e só se ele ainda for o que estava lá (`seen`): a tela pode estar atrasada.
    public func act(on id: String, from origin: Origin = .mac, seen: String? = nil) {
        guard activities[id]?.isBusy != true else { return }
        guard let snapshot, let row = row(id), let action = row.action else { return finish(.failed("o item não existe mais"), on: id) }
        switch action.effect {
        case .explain(let text): return finish(.note(text), on: id, after: 60)
        case .reveal(let path): return reveal(path) ? () : finish(.failed("a pasta não existe mais"), on: id)
        case .launch(let path): return launch(path) ? () : finish(.failed("não foi possível abrir"), on: id)
        case .review: return review(id, on: origin)
        case .open: return
        case .end: break
        }
        guard let target = disk.item(id).map(ActionTarget.disk) ?? snapshot.target(of: row) else { return finish(.failed("o item não existe mais"), on: id) }
        if origin == .phone, let refusal = target.remoteRefusal { return finish(.note(refusal), on: id, after: 60) }
        if let question = action.confirmation { return ask(question, target, from: origin, on: id) }
        let limit = snapshot.shortLimit(of: target)
        if origin == .phone, !(action.isRecommended && seen == action.title) { return show(Question(target: target, idleFor: limit, origin: origin), "\(action.title) \(row.title)?", on: id) }
        perform(target, accepted: nil, idleFor: limit, from: origin, on: id)
    }

    /// A lixeira ao lado do botão da worktree. Sempre pergunta, ou diz por que não dá.
    public func trashFolder(on id: String, from origin: Origin = .mac) {
        guard activities[id]?.isBusy != true else { return }
        guard let worktree = worktree(id), let removal = row(id)?.removal else { return finish(.failed("ela mudou, confira de novo"), on: id) }
        if case .explain(let text) = removal.effect { return finish(.note(text), on: id, after: 60) }
        ask(worktree.folderQuestion, .folder(worktree), from: origin, on: id)
    }

    public func confirm(_ id: String) {
        guard let question = questions[id] else { return dismiss(id) }
        // O clique já vinha a caminho quando o celular perguntou outra coisa aqui.
        guard question.origin == .mac else { return }
        perform(question.target, accepted: question.accepted, idleFor: question.idleFor, from: .mac, on: id)
    }

    /// Do celular só vale a pergunta que ele abriu e ainda mostra. `false` quando ela já é outra, ou nenhuma.
    public func confirm(_ id: String, number: UUID) -> Bool {
        guard let question = questions[id], question.origin == .phone, question.number == number else { return false }
        perform(question.target, accepted: question.accepted, idleFor: question.idleFor, from: .phone, on: id)
        return true
    }

    /// Identifica a pergunta que o celular abriu na linha. A do popover fica só nele.
    public func phoneQuestion(on id: String) -> UUID? { questions[id].flatMap { $0.origin == .phone ? $0.number : nil } }

    /// O que o celular mostra. Com `previous`, quem já estava na tela fica no lugar.
    public func phoneBoard(after previous: PhoneBoard? = nil) -> PhoneBoard? {
        // O quadro muda junto com o retrato, e é ele que avisa a tela.
        guard board != nil, let snapshot else { return nil }
        return PhoneBoard(snapshot, activities: activities(on: .phone), previous: previous)
    }

    /// A lista inteira, arrumada do jeito do celular e com as linhas que ele abriu.
    public func phoneList(_ arrangement: Arrangement, after previous: Board? = nil) -> Board? {
        guard board != nil, let snapshot else { return nil }
        return Board(snapshot, arrangement: arrangement, keeping: kept, holding: Set(activities(on: .phone).keys), batches: batches(on: .phone), open: phoneRows.ids, previous: previous)
    }

    /// O que o celular tem aberto, de fora para dentro. Repetir o mesmo pedido não refaz nada.
    public func openOnPhone(_ ids: [String]) {
        phoneRows.open(Set(ids))
        followOpened()
        guard let id = ids.last(where: { worktree($0) != nil || $0 == reviews[.phone]?.row }) else { return closeReview(on: .phone) }
        guard reviews[.phone]?.row != id else { return }
        closeReview(on: .phone)
        review(id, on: .phone)
    }

    /// Fechar o Tailscale pelo celular cortaria o acesso, então lá o botão explica.
    public func onPhone(_ row: Board.Row) -> Board.Row {
        guard let refusal = snapshot?.target(of: row)?.remoteRefusal else { return row }
        var row = row
        row.action = Board.Action(title: "Ver", effect: .explain(refusal), help: "")
        return row
    }

    /// O item como está agora, onde quer que ele apareça na lista. `nil` quando já não existe.
    public func row(_ id: String, on viewer: Origin = .mac) -> Board.Row? {
        // O quadro muda junto com o retrato, e é ele que avisa a tela.
        guard board != nil, let snapshot else { return nil }
        if let item = disk.item(id) { return diskRow(item) }
        if let row = Board.inner(id, snapshot) { return row }
        if let row = (board.map { $0.repeated + $0.ports } ?? []).first(where: { $0.id == id }) { return row }
        guard var row = Board.catalog(snapshot).first(where: { $0.row.id == id }).map({ Board.opened($0.row, snapshot, rows(on: viewer).ids) }) else { return nil }
        // Os itens de dentro vêm da lista, que os mantém no lugar e segura o que tem retorno na tela.
        if viewer == .mac, let shown = board?.groups.lazy.flatMap({ $0.rows + $0.quiet }).first(where: { $0.id == id }) { row.parts = shown.parts }
        return row
    }

    // MARK: disco

    public func diskRows(_ source: DiskInventory.Source) -> [Board.Row] { diskTracker.items(source, keeping: { self.activities[$0] != nil }).map(diskRow) }

    private func diskRow(_ item: DiskItem) -> Board.Row { Board.row(item, restorable: restorableInTrash, xcode: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")?.path }, Date()) }

    private func restorableInTrash() -> Int {
        (history ?? []).filter {
            guard $0.canUndo, case .restoreWorktree(let trashed) = $0.undo, let path = trashed.trashedPath else { return false }
            return FileManager.default.fileExists(atPath: path)
        }.count
    }

    public var isReadingDisk: Bool { diskTracker.isReading }

    public func readDisk(_ sources: [DiskInventory.Source] = DiskInventory.Source.allCases, fresh: Bool = false) async {
        await diskTracker.read(sources, fresh: fresh) { self.activities[$0] != nil }
    }

    // MARK: linhas abertas

    /// O Docker e o segundo plano são sempre os mesmos, então a escolha deles fica guardada.
    private static func isLasting(_ row: Board.Row) -> Bool { row.kind == .background }

    public func isOpen(_ row: Board.Row) -> Bool { Self.isLasting(row) ? isExpanded(row.id, default: false) : openRows.ids.contains(row.id) }

    /// Clique na linha: abre ou fecha o que há dentro. A worktree abre a folha dela.
    public func toggle(_ row: Board.Row) {
        if row.kind == .worktree { return review(row.id, on: .mac) }
        guard row.opens else { return }
        if Self.isLasting(row) { return setExpanded(row.id, !isOpen(row)) }
        openRows.toggle(row.id)
        redraw()
        followOpened()
    }

    private func followOpened() {
        guard let snapshot else { return }
        for viewer in Origin.allCases { rows(on: viewer).follow(snapshot, actions.tabs) { self.activities[$0] != nil } }
    }

    public func revealFolder(of id: String, from origin: Origin = .mac) {
        guard let folder = stories(on: origin)[id]?.folder else { return }
        if !reveal(folder) { finish(.failed("a pasta não existe mais"), on: id) }
    }

    public func unlockTabs(_ id: String) {
        openRows.unlock(id, actions.tabs) { self.activities[$0] != nil }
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

    /// Troca o que está na tela por um Mac inventado, para as capturas do README.
    public func useSampleMac() { present(SampleMac.snapshot(hasWorktrees: true)) }

    func useSampleDisk() { diskTracker.useSample(SampleMac.disk) }

    /// Conversa de mentira, pelo mesmo motivo.
    public func useSampleStory(subject: String, request: String, reply: String, branch: String) {
        readConversation = { _ in SessionStory(subject: subject, request: request, reply: reply, branch: branch) }
    }
    #endif

    public static func tabRow(_ tab: BrowserTab, _ app: String) -> String { "aba|\(app)|\(tab.id)" }

    /// No Mac, sem pergunta: o navegador reabre a aba, e a própria página avisa quando há algo por salvar.
    /// Pelo celular não há quem veja esse aviso nem quem a reabra, então pergunta.
    public func close(_ tab: BrowserTab, in id: String, from origin: Origin = .mac) {
        guard let pid = tabs(on: origin)[id]?.pid, activities[Self.tabRow(tab, id)]?.isBusy != true else { return }
        let target = ActionTarget.tab(tab, browser: pid)
        if origin == .phone { return ask("Fechar esta aba no Mac?", target, from: origin, on: Self.tabRow(tab, id)) }
        perform(target, accepted: nil, from: origin, on: Self.tabRow(tab, id))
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

    private func review(_ id: String, on viewer: Origin) {
        guard let worktree = worktree(id), FileManager.default.fileExists(atPath: worktree.path) else { return finish(.failed("a pasta não existe mais"), on: id) }
        let accounts = accountFolders().map(ClaudeAccount.init)
        let known = ClaudeAccount.last(in: [worktree.path, worktree.repository], among: accounts)
        let usual = accounts.first { $0.name == "padrão" } ?? ClaudeAccount(configDir: NSHomeDirectory() + "/.claude")
        reviews[viewer] = Review(worktree: worktree, accounts: accounts, account: known ?? usual, isAccountKnown: known != nil)
        readReview(on: viewer)
        readPastConversation(worktree.path, on: viewer)
    }

    private func readPastConversation(_ path: String, on viewer: Origin) {
        let read = readPast
        Task {
            let past = await Task.detached(priority: .userInitiated) { read(path) }.value
            guard reviews[viewer]?.worktree.path == path else { return }
            reviews[viewer]?.past = past
        }
    }

    /// Se a conversa da folha já está aberta em algum terminal.
    public func isPastOpen(on viewer: Origin = .mac) -> Bool {
        guard let past = reviews[viewer]?.past, let snapshot else { return false }
        return past.isOpen(in: snapshot.projects.flatMap(\.sessions))
    }

    public func resumePast(from origin: Origin = .mac) {
        guard let review = reviews[origin], let past = review.past, activities[review.activity]?.isBusy != true else { return }
        dismiss(review.activity)
        show(.running("Abrindo a conversa"), on: review.activity)
        Task {
            do {
                try await actions.sessions.resume(past.ticket)
                finish(.done("Conversa aberta no terminal" + (origin == .phone ? " do Mac" : ""), undo: nil), on: review.activity)
            } catch { finish(Self.failure(error), on: review.activity) }
            await sample()
        }
    }

    public func closeReview(on viewer: Origin = .mac) {
        guard let review = reviews.removeValue(forKey: viewer) else { return }
        // A outra tela pode estar na mesma folha: a pergunta é de quem a abriu, e o retorno fica enquanto alguém o vê.
        let isShared = reviews.values.contains { $0.activity == review.activity }
        if questions[review.activity].map({ $0.origin == viewer }) ?? !isShared { dismiss(review.activity) }
    }

    public func choose(_ account: ClaudeAccount, on viewer: Origin = .mac) {
        reviews[viewer]?.account = account
        reviews[viewer]?.isAccountKnown = true
        // A pergunta aberta falava da conta anterior.
        if let review = reviews[viewer], questions[review.activity]?.origin == viewer { dismiss(review.activity) }
    }

    public func discardReviewed(from origin: Origin = .mac) {
        guard let review = reviews[origin], let work = review.work else { return }
        guard activities[review.activity]?.isBusy != true else { return }
        ask(work.discardQuestion, .files(review.worktree, work), from: origin, on: review.activity)
    }

    /// Apaga só a pasta. O trabalho fica na branch.
    public func trashReviewedFolder(from origin: Origin = .mac) {
        guard let review = reviews[origin], activities[review.activity]?.isBusy != true else { return }
        ask(review.worktree.folderQuestion, .folder(review.worktree), from: origin, on: review.activity)
    }

    public func takeReviewedToMain(from origin: Origin = .mac) {
        guard let review = reviews[origin], let work = review.work else { return }
        perform(.mainline(review.worktree, work, review.account, isAccountKnown: review.isAccountKnown), accepted: nil, from: origin, on: review.activity)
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

    public func openTerminal(from origin: Origin = .mac) {
        guard let review = reviews[origin] else { return }
        Task { do { try await actions.sessions.openTerminal(in: review.worktree.path) } catch { warn(Self.failure(error), on: review.activity) } }
    }

    /// Aviso da folha que o causou. Não passa por cima de uma ação em curso, que manteria os botões travados, nem de uma pergunta.
    private func warn(_ activity: Activity, on id: String) {
        guard reviews.values.contains(where: { $0.activity == id }), activities[id]?.isBusy != true, questions[id] == nil else { return }
        finish(activity, on: id)
    }

    /// Mostra no Finder a pasta da folha ou um arquivo dela.
    public func revealReviewed(_ file: String? = nil, from origin: Origin = .mac) {
        guard let review = reviews[origin] else { return }
        if !reveal(review.worktree.path + (file.map { "/" + $0 } ?? "")) { warn(.failed("não está mais lá"), on: review.activity) }
    }

    private func followReview() {
        for (viewer, review) in reviews {
            let exists = FileManager.default.fileExists(atPath: review.worktree.path)
            reviews[viewer]?.isGone = !exists
            // Com um retorno na tela, como o de restaurar, a folha espera ele sair.
            if let fresh = worktree(review.row) { reviews[viewer]?.worktree = fresh } else if !exists, activities[review.activity] == nil, activities[review.row] == nil { closeReview(on: viewer) }
        }
    }

    private func readReview(on viewer: Origin) {
        guard let review = reviews[viewer] else { return }
        let path = review.worktree.path, repository = review.worktree.repository, shell = builder.shell
        let others = (scan?.worktrees ?? snapshot?.projects.flatMap(\.worktrees) ?? []).filter { $0.repository == repository && $0.path != path }
        let siblings = [LooseWork.Sibling(name: nil, path: repository)] + others.map { .init(name: $0.branch ?? ($0.path as NSString).lastPathComponent, path: $0.path) }
        reading[viewer]?.cancel()
        reading[viewer] = Task {
            let base = await WorktreeFactsReader(shell: shell).baseBranch(of: repository)
            let work = await LooseWorkReader(shell: shell).read(path, base: base, siblings: siblings)
            // Outra folha pode ter sido aberta, ou uma leitura mais nova pedida.
            guard !Task.isCancelled, reviews[viewer]?.worktree.path == path else { return }
            reviews[viewer]?.reading = work.map(Review.Reading.ready) ?? .failed
        }
    }

    private func ask(_ question: String, _ target: ActionTarget, from origin: Origin, on id: String) {
        show(Question(target: target, accepted: question, origin: origin), question, on: id)
    }

    private func show(_ question: Question, _ text: String, on id: String) {
        // Antes do texto, que é o que avisa as telas.
        questions[id] = question
        let warning = question.origin == .phone ? question.target.remoteWarning ?? "" : ""
        finish(.confirming(warning + text), on: id, after: 60)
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
    /// Pelo celular todo lote pergunta. A conferência que outra tela deixou aberta dá lugar a esta.
    public func start(_ batch: Batch, from origin: Origin = .mac) {
        if let current = batches[batch.id] { guard current.phase == .confirming, current.owner != origin else { return } }
        guard batch.phase == .ready else { return }
        ended[batch.id] = nil
        var batch = batch
        (batch.owner, batch.number) = (origin, UUID())
        if batch.canChoose || batch.hasRisk || origin == .phone {
            batch.phase = .confirming
            show(batch)
            dismissLater(batch.id, after: 180)
        } else {
            run(batch)
        }
    }

    public func confirm(_ batch: Batch) {
        guard var asked = batches[batch.id], asked.phase == .confirming, asked.number == batch.number, !asked.included.isEmpty else { return }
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
        guard var asked = batches[batch.id], asked.phase == .confirming, asked.number == batch.number, asked.canChoose else { return }
        asked.toggle(step.id)
        show(asked)
        dismissLater(asked.id, after: 180)
    }

    private func run(_ batch: Batch) {
        dismissals.removeValue(forKey: batch.id)?.cancel()
        var batch = batch
        batch.steps = batch.included
        let taken = Set(batch.steps.map(\.id).filter(locks.isBusy))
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
        var actions = actions
        actions.origin = batch.owner
        Task { [batch, actions] in
            let end = await actions.run(batch) { await self.show($0) }
            show(end)
            ended[end.id] = end.phase
            // Com falha o cartão fica até o usuário ler.
            if case .done = end.phase { dismissLater(end.id, after: Self.patience(end.owner)) }
            await readDocker()
            await reload(nil)
        }
    }

    private var locks: ActionLocks { ActionLocks(activities: activities, reached: reached, batches: batches, snapshot: snapshot) }

    private func show(_ batch: Batch) {
        batches[batch.id] = batch
        redraw()
    }

    /// Linha da ação na tela de histórico.
    public static func historyRow(_ entry: HistoryEntry) -> String { "historico|\(entry.id)" }

    /// `id` é a linha que mostra o andamento: a do próprio item ou a do histórico.
    public func undo(_ entry: HistoryEntry, on id: String, from origin: Origin = .mac) {
        guard activities[id]?.isBusy != true else { return }
        show(.running(entry.undo.progress), on: id)
        Task {
            let patience = Self.patience(origin)
            do {
                let message = try await actions.undo(entry)
                finish(.done(message + (origin == .phone && entry.undo.opensOnMac ? " no Mac" : ""), undo: nil), on: id, after: patience)
            } catch {
                await readHistory()
                // Na linha do item o botão some com o aviso, então diz onde ele continua.
                let canRetry = origin == .mac && id != Self.historyRow(entry) && history?.first { $0.id == entry.id }?.canUndo == true
                finish(Self.failure(error, hint: canRetry ? ". Dá para tentar de novo pelo Histórico" : ""), on: id, after: patience)
            }
            await reload(entry.undo)
        }
    }

    /// `idleFor` é o prazo curto pelo qual a stack aparece como parada, conferido de novo antes de parar.
    private func perform(_ target: ActionTarget, accepted: String?, idleFor limit: TimeInterval? = nil, from origin: Origin, on id: String) {
        guard activities[id]?.isBusy != true else { return }
        let locks = locks
        guard !locks.isInRunningBatch(id) else { return finish(.failed("já está em andamento"), on: id) }
        var isTrashingFolder: Bool { if case .folder = target { true } else { false } }
        guard !locks.clashesWithDocker(id), !(isTrashingFolder && locks.isDockerBusy) else { return finish(.failed("há outra ação em curso no Docker, espere ela terminar"), on: id) }
        guard !locks.clashesWithOwner(id) else { return finish(.failed("há outra ação em curso nele, espere ela terminar"), on: id) }
        show(.running("Conferindo"), on: id)
        if case .copies(_, let items) = target { reached[id] = Set(items.flatMap { [$0.id, $0.owner] }) }
        if let owner = snapshot?.portOwner(id) { reached[id] = [owner] }
        var actions = actions
        actions.origin = origin
        let patience = Self.patience(origin)
        Task { [actions] in
            do {
                let entry = try await actions.perform(target, accepted: accepted, idleFor: limit) { await self.show(.running($0), on: id) }
                reached[id] = nil
                settled[id] = entry.id
                finish(.done(entry.detail, undo: entry.undo == .none ? nil : entry), on: id, after: patience)
                if case .disk(let item) = target { return await reloadDisk(item) }
                // Reiniciar não deixa o que desfazer, mas troca tudo o que se sabia dos containers.
                if case .restartDocker = target { await readDocker() }
                // Sem desfazer, nada mais avisa que o container parou.
                if case .container = target, entry.undo == .none { await readDocker() }
                if case .tab = target { return await readHistory() }
                await reload(entry.undo)
            } catch let error as ActionError where error.needsConfirmation || error.question != nil {
                reached[id] = nil
                ask(error.question ?? error.message, target, from: origin, on: id)
            } catch {
                reached[id] = nil
                finish(Self.failure(error), on: id, after: patience)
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
        // Uma pergunta de outra tela não pode dispensar o retorno desta ação.
        if !activity.isQuestion { questions[id] = nil }
        activities[id] = activity
    }

    /// O celular demora mais a mostrar, e lá o desfazer só existe na própria linha.
    private static func patience(_ origin: Origin) -> Double { origin == .phone ? 60 : 12 }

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
        if case .done = activities[item.id] { diskTracker.markErased(item.id) }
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

    func readHistory() async { history = try? await actions.history.entries() }

    private func scanWorktrees() async {
        guard !isScanning else { return needsRescan = true }
        isScanning = true
        repeat {
            needsRescan = false
            scan = await builder.scan(sparing: Array(rules.spared.keys))
        } while needsRescan
        folders = scan?.folders ?? []
        isScanning = false
        // A main ou outra worktree podem ter mudado sem que esta mude.
        reviews.keys.forEach(readReview)
    }

    /// Mostra logo o que já se sabe e só refaz a varredura se o `origin` foi consultado, com sucesso ou não.
    private func scanAndFetch() async {
        await scanWorktrees()
        if await builder.fetchRemotes() { await scanWorktrees() }
    }

    private func readDocker() async {
        await docker.read()
        await readTraffic()
    }
}
