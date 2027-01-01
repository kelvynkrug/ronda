import Foundation
import Observation

extension RondaMonitor {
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
        fileprivate(set) var pid: Int32
        fileprivate var readAt = Date.distantPast
        fileprivate var isBusy = false
    }
}

/// Linhas abertas numa tela e o que se lê para elas. Vale enquanto ela está à vista: o id leva o pid, que não serve para guardar.
@MainActor @Observable final class OpenRows {
    private(set) var ids: Set<String> = []
    /// Do que se tratava cada sessão aberta e as abas de cada navegador aberto. Só para a tela.
    private(set) var stories: [String: RondaMonitor.Story] = [:]
    private(set) var tabs: [String: RondaMonitor.Tabs] = [:]
    /// Lê do que se tratava uma sessão.
    @ObservationIgnored var readConversation: @Sendable (AgentSession) -> SessionStory? = { SessionStory.read($0) }

    func toggle(_ id: String) {
        if ids.remove(id) != nil { (stories[id], tabs[id]) = (nil, nil) } else { ids.insert(id) }
    }

    func open(_ wanted: Set<String>) {
        guard wanted != ids else { return }
        (stories, tabs) = (stories.filter { wanted.contains($0.key) }, tabs.filter { wanted.contains($0.key) })
        ids = wanted
    }

    func closeAll() { (ids, stories, tabs) = ([], [:], [:]) }

    /// `keeping` diz se a linha ainda tem um retorno na tela.
    func follow(_ snapshot: Snapshot, _ browser: BrowserTabs, keeping: @escaping @MainActor (String) -> Bool) {
        guard !ids.isEmpty else { return }
        for session in snapshot.projects.flatMap(\.sessions) where ids.contains(Board.rowId(session)) { readStory(session) }
        for app in snapshot.apps where ids.contains(Board.rowId(app)) && app.bundleId.map(BrowserTabs.supported.contains) == true { readTabs(app, browser, keeping: keeping) }
    }

    /// Só relê quando a conversa andou.
    private func readStory(_ session: AgentSession) {
        let id = Board.rowId(session), known = stories[id]
        guard known == nil || (known?.isBusy == false && known?.lastActivity != session.lastActivity) else { return }
        stories[id] = RondaMonitor.Story(story: known?.story, folder: session.cwd ?? session.projectDirectory, isReading: known == nil, lastActivity: session.lastActivity)
        let read = readConversation
        Task {
            let story = await Task.detached(priority: .userInitiated) { read(session) }.value
            guard ids.contains(id) else { return }
            stories[id]?.story = story
            stories[id]?.isReading = false
            stories[id]?.isBusy = false
        }
    }

    private static let tabsInterval: TimeInterval = 4

    private func readTabs(_ app: MachineApp, _ browser: BrowserTabs, keeping: @escaping @MainActor (String) -> Bool) {
        let id = Board.rowId(app), known = tabs[id]
        guard known?.isBusy != true, Date().timeIntervalSince(known?.readAt ?? .distantPast) >= Self.tabsInterval else { return }
        // Sem a permissão, quem decide pedir é o usuário, no botão.
        if known?.state == .locked { return }
        tabs[id] = known ?? RondaMonitor.Tabs(browser: app.name, state: .reading, pid: app.pid)
        let permission = browser.permission
        loadTabs(id, browser, keeping: keeping) { await Task.detached { permission(app.pid) }.value }
    }

    /// O macOS mostra o pedido dele, uma vez.
    func unlock(_ id: String, _ browser: BrowserTabs, keeping: @escaping @MainActor (String) -> Bool) {
        guard tabs[id]?.isBusy == false else { return }
        tabs[id]?.state = .reading
        loadTabs(id, browser, keeping: keeping) { .granted }
    }

    private func loadTabs(_ id: String, _ browser: BrowserTabs, keeping: @escaping @MainActor (String) -> Bool, _ permission: @escaping @Sendable () async -> BrowserTabs.Permission) {
        guard let pid = tabs[id]?.pid else { return }
        tabs[id]?.isBusy = true
        Task {
            let state: RondaMonitor.Tabs.State
            switch await permission() {
            case .unasked: state = .locked
            case .denied: state = .failed(BrowserTabs.deniedText)
            case .granted: do { state = .ready(try await browser.list(pid)) } catch { state = .failed((error as? ActionError)?.message ?? error.localizedDescription) }
            }
            guard var current = tabs[id] else { return }
            if case .ready(var fresh) = state, case .ready(let old) = current.state {
                // A aba recém-fechada fica até o retorno sair da tela.
                let present = Set(fresh.tabs.map(\.id))
                for (index, tab) in old.tabs.enumerated() where !present.contains(tab.id) && keeping(RondaMonitor.tabRow(tab, id)) { fresh.tabs.insert(tab, at: min(index, fresh.tabs.count)) }
                current.state = .ready(fresh)
            } else { current.state = state }
            (current.isBusy, current.readAt) = (false, Date())
            tabs[id] = current
        }
    }
}
