import CryptoKit
import Foundation
import Observation
import RondaEngine

/// O painel do iPhone: outra tela para o mesmo `RondaMonitor` do popover. Nasce desligado.
@MainActor @Observable
public final class Panel {
    public enum Phase: Sendable, Equatable {
        case off, starting
        /// Endereço do painel na rede do Tailscale.
        case on(URL)
        case failed(String)
    }

    public private(set) var phase = Phase.off
    /// Última vez que o iPhone pediu algo.
    public private(set) var lastSeen: Date?
    public var pairedAt: Date? { pairing.device?.pairedAt }
    public var code: (text: String, expiresAt: Date)? { pairing.code.map { ($0.text, $0.expiresAt) } }
    /// Ligado pelo usuário, mesmo que agora não esteja respondendo.
    public private(set) var isWanted: Bool

    private static let wantedKey = "painelDoIPhone"
    static let port: UInt16 = 47381

    private let monitor: RondaMonitor
    private let conversation: Conversation?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let tailnet: Tailnet
    @ObservationIgnored private let web: URL?
    @ObservationIgnored private let requestedPort: UInt16
    private var pairing: Pairing

    @ObservationIgnored private var server: HTTPServer?
    @ObservationIgnored private(set) var localPort: UInt16 = 0
    @ObservationIgnored private(set) var identity: Tailnet.Identity?
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Fluxos abertos. O celular renova o dele a cada minuto, e entre um e outro a tela continua contando como aberta.
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var leaving: Task<Void, Never>?
    private var place = Place()
    /// Todo `open` pede um retrato inteiro de volta, mesmo que nada tenha mudado: o celular espera por ele para soltar os botões.
    private var visits = 0
    /// As duas guardam quem já estava na tela, para as linhas não pularem.
    @ObservationIgnored private var home: PhoneBoard?
    @ObservationIgnored private var list: Board?
    /// Linhas do último retrato enviado. Só elas recebem comando.
    @ObservationIgnored private var shown: Set<String> = []
    private var metric: Baseline.Summary?
    private var inverses: [Int: RuleChange] = [:]
    private var removedFolders: [ProjectFolder] = []
    @ObservationIgnored private var version = ""
    @ObservationIgnored private var replies: [(id: UUID, reply: Reply)] = []

    @ObservationIgnored var grace: TimeInterval = 6
    @ObservationIgnored var checkInterval: TimeInterval = 300
    private static let streamLife: TimeInterval = 60
    private static let heartbeat: TimeInterval = 5
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var watching: Task<Void, Never>?

    public convenience init(monitor: RondaMonitor, conversation: Conversation) {
        self.init(monitor: monitor, conversation: conversation, directory: History.defaultDirectory, defaults: .standard, tailnet: Tailnet(), web: Self.bundledWeb, port: Self.port)
    }

    init(monitor: RondaMonitor, conversation: Conversation? = nil, directory: URL, defaults: UserDefaults, tailnet: Tailnet, web: URL?, port: UInt16) {
        self.monitor = monitor
        self.conversation = conversation
        self.defaults = defaults
        self.tailnet = tailnet
        self.web = web
        requestedPort = port
        pairing = Pairing(directory: directory)
        isWanted = defaults.bool(forKey: Self.wantedKey)
    }

    private static var bundledWeb: URL? {
        #if DEBUG
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Web")
        #else
        return Bundle.main.resourceURL?.appendingPathComponent("Web")
        #endif
    }

    // MARK: ligar e desligar

    /// Volta a ligar o que já estava ligado quando a Ronda abriu.
    public func resume() { if isWanted { turn(on: true, offeringCode: false) } }

    public func turn(on: Bool) { turn(on: on, offeringCode: on) }

    /// O código só nasce quando há alguém na frente do Mac para lê-lo.
    private func turn(on: Bool, offeringCode: Bool) {
        isWanted = on
        defaults.set(on, forKey: Self.wantedKey)
        retry?.cancel()
        let before = switching
        switching = Task {
            await before?.value
            guard isWanted == on else { return }
            if on { await start(offeringCode: offeringCode) } else { await stop() }
        }
    }

    func settle() async { await switching?.value }

    private func start(offeringCode: Bool) async {
        if case .on = phase { return }
        phase = .starting
        do {
            guard let web, FileManager.default.fileExists(atPath: web.appendingPathComponent("index.html").path) else { throw PanelError("Faltam os arquivos da página. Instale a Ronda de novo.") }
            version = Self.version(of: web)
            let found = try await tailnet.identity()
            let server = HTTPServer(died: { [weak self] in Task { await self?.fail("O painel parou de responder.") } }) { [weak self] request in
                await self?.respond(to: request) ?? Response(status: 404)
            }
            do { localPort = try await server.start(port: requestedPort) } catch { throw PanelError("A porta \(requestedPort) deste Mac já está em uso.") }
            self.server = server
            identity = found
            try await tailnet.publish(localPort)
            phase = .on(Self.address(found))
            failures = 0
            watch()
            if offeringCode, pairing.device == nil { pairing.offerCode() }
        } catch { fail(Self.message(error)) }
    }

    private static func address(_ identity: Tailnet.Identity) -> URL { URL(string: "https://\(identity.name):\(Tailnet.port)")! }
    private static func message(_ error: any Error) -> String { (error as? PanelError)?.message ?? error.localizedDescription }

    /// Tenta de novo sozinho: no login do Mac a Ronda abre antes de o Tailscale estar pronto.
    private func fail(_ message: String) {
        guard isWanted else { return }
        close()
        phase = .failed(message)
        failures += 1
        let delay = min(30 * Double(failures), 300)
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isWanted, case .failed = self.phase else { return }
            self.turn(on: true, offeringCode: false)
        }
    }

    /// O Tailscale pode cair, trocar de conta ou perder a publicação com a Ronda aberta há dias.
    private func watch() {
        watching?.cancel()
        watching = Task { [weak self] in
            while let interval = self?.checkInterval {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, case .on = self.phase else { return }
                do {
                    let found = try await self.tailnet.identity()
                    try await self.tailnet.publish(self.localPort)
                    guard !Task.isCancelled else { return }
                    if found != self.identity {
                        self.identity = found
                        self.phase = .on(Self.address(found))
                    }
                } catch {
                    if !Task.isCancelled { self.fail(Self.message(error)) }
                    return
                }
            }
        }
    }

    private func stop() async {
        close()
        pairing.withdrawCode()
        phase = .off
        do { try await tailnet.unpublish(localPort == 0 ? requestedPort : localPort) } catch { phase = .failed(Self.message(error)) }
    }

    private func close() {
        watching?.cancel()
        server?.stop()
        server = nil
        identity = nil
    }

    #if DEBUG
    /// Situações de mentira para as capturas. Nada é ligado, gravado nem publicado.
    public func useSample(_ state: String) {
        isWanted = state != "desligado"
        phase = state == "falhou" ? .failed("O Tailscale está desligado. Ligue e tente de novo.") : state == "desligado" ? .off : .on(URL(string: "https://mac.exemplo.ts.net:8445")!)
        pairing = Pairing(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ronda-painel-\(getpid())"))
        if state == "parear" { pairing.offerCode() } else if state == "pareado" || state == "outro" { pairing.useSample(pairedAt: Date() - 2 * 86_400); lastSeen = Date() - 180 }
        if state == "outro" { pairing.offerCode() }
    }
    #endif

    // MARK: pareamento

    public func offerCode() { pairing.offerCode() }
    public func withdrawCode() { pairing.withdrawCode() }

    /// Vale na hora: derruba também o que o iPhone tem aberto. `false` quando o registro não pôde ser apagado.
    @discardableResult public func unpair() -> Bool {
        do { try pairing.unpair() } catch { return false }
        lastSeen = nil
        removedFolders = []
        server?.closeAll()
        return true
    }

    // MARK: pedidos

    private static let files: [String: (name: String, type: String)] = [
        "/": ("index.html", "text/html; charset=utf-8"), "/app.css": ("app.css", "text/css; charset=utf-8"),
        "/desenho.js": ("desenho.js", "text/javascript; charset=utf-8"), "/telas.js": ("telas.js", "text/javascript; charset=utf-8"),
        "/movimento.js": ("movimento.js", "text/javascript; charset=utf-8"), "/app.js": ("app.js", "text/javascript; charset=utf-8"), "/sw.js": ("sw.js", "text/javascript; charset=utf-8"),
        "/app.webmanifest": ("app.webmanifest", "application/manifest+json"),
        "/icon-180.png": ("icon-180.png", "image/png"),
    ]

    private static let versionMark = "VERSAO-DA-PAGINA"

    private static func version(of web: URL) -> String {
        var digest = SHA256()
        for name in ["index.html", "app.css", "desenho.js", "telas.js", "movimento.js", "app.js"] { digest.update(data: (try? Data(contentsOf: web.appendingPathComponent(name))) ?? Data()) }
        return digest.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func respond(to request: Request) async -> Response {
        guard let identity else { return Response(status: 404) }
        let host = "\(identity.name):\(Tailnet.port)"
        // Outro nome apontando para cá seria uma página de fora tentando se passar pelo painel.
        guard request.headers["host"]?.lowercased() == host else { return Response(status: 421) }
        guard request.headers["tailscale-user-login"] == identity.login else { return Response(status: 403) }

        if request.method == "GET", let file = Self.files[request.path] {
            guard let web, var data = try? Data(contentsOf: web.appendingPathComponent(file.name)) else { return Response(status: 404) }
            if file.name == "index.html" { data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: Self.versionMark, with: version).utf8) }
            return Response(status: 200, type: file.type, body: .data(data))
        }
        if request.method == "POST" {
            guard request.headers["origin"] == "https://" + host, request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else { return Response(status: 403) }
            if request.path == "/pair" { return pair(request.body) }
        }
        let prefix = "Bearer "
        guard let header = request.headers["authorization"], header.hasPrefix(prefix), pairing.accepts(String(header.dropFirst(prefix.count))) else { return Response(status: 401) }
        lastSeen = Date()
        switch (request.method, request.path) {
        case ("GET", "/stream"): return Response(status: 200, type: "application/x-ndjson", body: .stream(stream()))
        case ("POST", "/command"):
            guard let command = try? JSONDecoder().decode(Command.self, from: request.body) else { return Response(status: 400) }
            return json(run(command))
        default: return Response(status: 404)
        }
    }

    private func json(_ value: some Encodable, status: Int = 200) -> Response { Response(status: status, body: .data((try? JSONEncoder().encode(value)) ?? Data())) }

    private func pair(_ body: Data) -> Response {
        struct Typed: Decodable { var code: String }
        guard let typed = try? JSONDecoder().decode(Typed.self, from: body) else { return Response(status: 400) }
        do {
            let secret = try pairing.pair(typed.code)
            lastSeen = Date()
            return json(["secret": secret])
        } catch Pairing.Refusal.wrong { return json(Reply(ok: false, text: "Código errado. Confira no Mac."), status: 403) } catch Pairing.Refusal.expired {
            return json(Reply(ok: false, text: "Este código não vale mais. Gere outro na Ronda, no Mac."), status: 403)
        } catch { return json(Reply(ok: false, text: "O Mac não conseguiu guardar o pareamento."), status: 403) }
    }

    // MARK: fluxo

    private func stream() -> AsyncStream<Data> {
        // Cada linha é a tela inteira, então só a mais nova importa.
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(1))
        arrive()
        let device = pairing.device
        let task = Task {
            let end = Date() + Self.streamLife
            var last: Data?, seen = visits
            while !Task.isCancelled, Date() < end, pairing.device == device {
                let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
                let state = withObservationTracking {
                    // Pareado outro iPhone, o fluxo deste acaba na hora.
                    _ = (pairing.device, visits)
                    return encodedState()
                } onChange: { changed.yield() }
                // Linha vazia só para o celular saber que o Mac continua aí.
                let isNews = state != last || visits != seen, line = state + Data("\n".utf8)
                if case .dropped(let lost) = continuation.yield(isNews ? line : Data("\n".utf8)), !isNews, lost.count > 1 { continuation.yield(line) }
                (last, seen) = (state, visits)
                let timer = Task {
                    try? await Task.sleep(for: .seconds(Self.heartbeat))
                    changed.yield()
                }
                for await _ in changes { break }
                timer.cancel()
                try? await Task.sleep(for: .milliseconds(200))
            }
            continuation.finish()
            leave()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func arrive() {
        viewers += 1
        leaving?.cancel()
        monitor.setOpen(true, on: .phone)
    }

    private func leave() {
        viewers -= 1
        guard viewers == 0 else { return }
        leaving?.cancel()
        leaving = Task { [weak self] in
            guard let grace = self?.grace else { return }
            try? await Task.sleep(for: .seconds(grace))
            guard !Task.isCancelled, let self, self.viewers == 0 else { return }
            self.monitor.setOpen(false, on: .phone)
            (self.place, self.home, self.list, self.shown) = (Place(), nil, nil, [])
        }
    }

    private func currentList() -> Board? { monitor.phoneList(Arrangement(grouping: place.grouping, order: place.order), after: list) }

    private func encodedState() -> Data {
        home = monitor.phoneBoard(after: home)
        list = currentList()
        var painter = PanelPainter(monitor, conversation, place, home: home, list: list)
        (painter.metric, painter.undoableRules, painter.removedFolders) = (metric, Set(inverses.keys), removedFolders)
        let state = painter.paint(version: version)
        shown = painter.shown
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(state)) ?? Data("{}".utf8)
    }

    // MARK: comandos

    func run(_ command: Command) -> Reply {
        if let known = replies.first(where: { $0.id == command.id }) { return known.reply }
        let reply = execute(command)
        replies = replies.suffix(99) + [(command.id, reply)]
        return reply
    }

    private func execute(_ command: Command) -> Reply {
        switch command.kind {
        case .open: return command.place.map(go) ?? .changed
        case .refresh: refresh()
        case .measure: Task { await monitor.readDisk(fresh: true) }
        case .act, .trash, .confirm, .cancel, .undo, .keep, .closeTab, .revealFolder, .start, .step, .run:
            // Só o que está na tela do celular pode receber comando.
            guard let id = command.row, shown.contains(id) else { return .changed }
            return execute(command, on: id)
        case .discard, .trashSheet, .take, .account, .resume, .terminal, .reveal: return executeOnSheet(command)
        case .ask, .stop, .retry, .renew, .reset, .applyRule, .undoRule: return converse(command)
        case .rule: return change(command)
        case .folder: return folder(command)
        }
        return Reply()
    }

    private func go(_ wanted: Place) -> Reply {
        var wanted = wanted
        wanted.open = Array(wanted.open.suffix(6))
        let before = place
        place = wanted
        visits += 1
        // Como ao abrir o popover: numa aba recém-aberta a ordem volta a ser por peso.
        if before.tab != wanted.tab, !monitor.isHolding(on: .phone) { (home, list) = (nil, nil) }
        monitor.openOnPhone(wanted.open)
        if before.tab != wanted.tab {
            if wanted.tab == .disk { Task { await monitor.readDisk() } }
            if wanted.tab == .more { Task { metric = try? await monitor.recentBaseline() } }
        }
        return Reply()
    }

    private func refresh() {
        let done = monitor.refresh(from: .phone)
        Task {
            await done.value
            if !monitor.isHolding(on: .phone) { (home, list) = (nil, nil) }
        }
    }

    private func execute(_ command: Command, on id: String) -> Reply {
        let activity = monitor.activity(id, on: .phone)
        switch command.kind {
        case .act:
            // Vindo da folha, traz também o commit que estava nela.
            if let commit = command.commit {
                guard let review = monitor.review(on: .phone), review.row == id, review.worktree.head == commit, !review.isGone else { return .changed }
            }
            switch monitor.row(id).map(monitor.onPhone)?.action?.effect {
            case .end, .explain, .reveal, .launch: monitor.act(on: id, from: .phone, seen: command.seen)
            case .review, .open, nil: return .changed
            }
        case .trash: monitor.trashFolder(on: id, from: .phone)
        case .confirm:
            guard let question = command.question, monitor.confirm(id, number: question) else { return .changed }
        case .cancel:
            if let batch = currentList()?.batch(id) {
                guard batch.isActive, batch.phase != .confirming || batch.number == command.question else { return .changed }
            } else if monitor.activities[id]?.isQuestion == true {
                // Uma pergunta feita no Mac nesse meio tempo não tem número aqui.
                guard let question = command.question, monitor.phoneQuestion(on: id) == question else { return .changed }
            }
            monitor.dismiss(id)
        case .undo:
            var offered = [monitor.outcome(of: id)] + (monitor.history ?? []).filter { RondaMonitor.historyRow($0) == id }
            if case .done(_, let entry)? = activity { offered.append(entry) }
            guard let entry = offered.compactMap(\.self).first(where: { $0.id == command.entry && $0.canUndo }) else { return .changed }
            monitor.undo(entry, on: id, from: .phone)
        case .keep:
            guard let keep = command.on, let row = currentList().flatMap({ list in (keep ? list.orphans : list.kept).first { $0.id == id } }) else { return .changed }
            monitor.setKept(row, keep)
        case .closeTab:
            for (app, tabs) in monitor.tabs(on: .phone) {
                guard case .ready(let listing) = tabs.state, let tab = listing.tabs.first(where: { RondaMonitor.tabRow($0, app) == id }) else { continue }
                monitor.close(tab, in: app, from: .phone)
                return Reply()
            }
            return .changed
        case .revealFolder: monitor.revealFolder(of: id, from: .phone)
        case .start:
            guard let batch = currentList()?.batch(id), !batch.isActive else { return .changed }
            monitor.start(batch, from: .phone)
        case .step:
            guard let batch = asked(command, id), let step = batch.steps.first(where: { $0.id == command.step }) else { return .changed }
            // O celular diz como quer o item, e não "inverta": o pedido repetido não o desmarca de novo.
            if step.isIncluded != command.on { monitor.toggle(step, in: batch) }
        case .run:
            guard let batch = asked(command, id), let steps = command.steps, Set(steps) == Set(batch.included.map(\.id)) else { return .changed }
            monitor.confirm(batch)
        default: return .changed
        }
        return Reply()
    }

    /// A conferência que o celular abriu e ainda mostra.
    private func asked(_ command: Command, _ id: String) -> Batch? {
        currentList()?.batch(id).flatMap { $0.phase == .confirming && $0.number != nil && $0.number == command.question ? $0 : nil }
    }

    /// Todo pedido da folha leva a worktree e o commit que estavam na tela.
    private func executeOnSheet(_ command: Command) -> Reply {
        guard let review = monitor.review(on: .phone), review.row == command.row, review.worktree.head == command.commit, !review.isGone else { return .changed }
        switch command.kind {
        case .discard: monitor.discardReviewed(from: .phone)
        case .trashSheet: monitor.trashReviewedFolder(from: .phone)
        case .take:
            // A sessão abre numa conta, e o diagnóstico do código vai junto.
            guard review.account.name == command.account else { return .changed }
            monitor.takeReviewedToMain(from: .phone)
        case .account:
            guard let account = review.accounts.first(where: { $0.name == command.account }) else { return .changed }
            monitor.choose(account, on: .phone)
        case .resume: monitor.resumePast(from: .phone)
        case .terminal: monitor.openTerminal(from: .phone)
        case .reveal: monitor.revealReviewed(from: .phone)
        default: return .changed
        }
        return Reply()
    }

    private func converse(_ command: Command) -> Reply {
        guard let conversation else { return .changed }
        switch command.kind {
        case .ask:
            guard let text = command.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return .changed }
            guard !conversation.isThinking else { return Reply(ok: false, text: "A Ronda ainda está respondendo a pergunta anterior.") }
            conversation.ask(text)
        case .stop: conversation.stop()
        case .reset:
            guard conversation.turns.last?.id == command.turn else { return .changed }
            conversation.reset()
        default:
            guard let turn = conversation.turns.last, turn.id == command.turn else { return .changed }
            switch command.kind {
            case .retry: conversation.retry()
            case .renew: conversation.refresh()
            case .applyRule:
                guard let change = turn.rule else { return .changed }
                inverses[turn.id] = change.inverse(in: monitor.rules)
                monitor.change(change)
            default:
                guard turn.rule?.isApplied(in: monitor.rules) == true, let inverse = inverses.removeValue(forKey: turn.id) else { return .changed }
                monitor.change(inverse)
            }
        }
        return Reply()
    }

    private func change(_ command: Command) -> Reply {
        if let hours = command.hours {
            guard CleaningRules.choices.contains(hours) else { return .changed }
            switch command.row {
            case "sessions": monitor.change(.sessions(hours: hours))
            case "stacks": monitor.change(.stacks(hours: hours))
            default: return .changed
            }
            return Reply()
        }
        guard let isOn = command.on, let project = monitor.ruleProjects.first(where: { $0.id == command.row }) else { return .changed }
        monitor.change(.project(id: project.id, name: project.name, isSpared: !isOn))
        return Reply()
    }

    /// Só tira o que está na lista e só devolve o que saiu dela: pasta nova se escolhe no Mac.
    private func folder(_ command: Command) -> Reply {
        let listed = monitor.folders.first { $0.path == command.row }
        if command.on == false {
            guard var folder = listed, folder.state != .removed else { return .changed }
            monitor.removeFolder(folder)
            folder.state = .removed
            removedFolders = removedFolders.filter { $0.path != folder.path } + [folder]
            return Reply()
        }
        guard let folder = [listed].compactMap(\.self).first(where: { $0.state == .removed }) ?? removedFolders.first(where: { $0.path == command.row }) else { return .changed }
        do { try monitor.addFolder(folder.path) } catch { return Reply(ok: false, text: (error as? ActionError)?.message.capitalizedFirst ?? "Não deu para incluir a pasta.") }
        removedFolders.removeAll { $0.path == folder.path }
        return Reply()
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
