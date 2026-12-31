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
    @ObservationIgnored private var board: PhoneBoard?
    private var opened: String?
    @ObservationIgnored private var replies: [(id: UUID, reply: Reply)] = []

    @ObservationIgnored var grace: TimeInterval = 6
    @ObservationIgnored var checkInterval: TimeInterval = 300
    private static let streamLife: TimeInterval = 60
    private static let heartbeat: TimeInterval = 5
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var watching: Task<Void, Never>?

    public convenience init(monitor: RondaMonitor) {
        self.init(monitor: monitor, directory: History.defaultDirectory, defaults: .standard, tailnet: Tailnet(), web: Self.bundledWeb, port: Self.port)
    }

    init(monitor: RondaMonitor, directory: URL, defaults: UserDefaults, tailnet: Tailnet, web: URL?, port: UInt16) {
        self.monitor = monitor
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
        server?.closeAll()
        return true
    }

    // MARK: pedidos

    private static let files: [String: (name: String, type: String)] = [
        "/": ("index.html", "text/html; charset=utf-8"), "/app.css": ("app.css", "text/css; charset=utf-8"),
        "/app.js": ("app.js", "text/javascript; charset=utf-8"), "/sw.js": ("sw.js", "text/javascript; charset=utf-8"),
        "/app.webmanifest": ("app.webmanifest", "application/manifest+json"),
        "/icon-180.png": ("icon-180.png", "image/png"),
    ]

    func respond(to request: Request) async -> Response {
        guard let identity else { return Response(status: 404) }
        let host = "\(identity.name):\(Tailnet.port)"
        // Outro nome apontando para cá seria uma página de fora tentando se passar pelo painel.
        guard request.headers["host"]?.lowercased() == host else { return Response(status: 421) }
        guard request.headers["tailscale-user-login"] == identity.login else { return Response(status: 403) }

        if request.method == "GET", let file = Self.files[request.path] {
            guard let web, let data = try? Data(contentsOf: web.appendingPathComponent(file.name)) else { return Response(status: 404) }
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
            var last: Data?
            while !Task.isCancelled, Date() < end, pairing.device == device {
                let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
                let state = withObservationTracking {
                    // Pareado outro iPhone, o fluxo deste acaba na hora.
                    _ = pairing.device
                    return encodedState()
                } onChange: { changed.yield() }
                // Linha vazia só para o celular saber que o Mac continua aí.
                continuation.yield((state == last ? Data() : state) + Data("\n".utf8))
                last = state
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
            self.board = nil
            self.opened = nil
        }
    }

    private func encodedState() -> Data {
        board = monitor.phoneBoard(after: board)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(PanelState(board, monitor, opened: opened))) ?? Data("{}".utf8)
    }

    // MARK: comandos

    func run(_ command: Command) -> Reply {
        if let known = replies.first(where: { $0.id == command.id }) { return known.reply }
        let reply = execute(command)
        replies = replies.suffix(99) + [(command.id, reply)]
        return reply
    }

    private func execute(_ command: Command) -> Reply {
        if command.kind == .open {
            opened = command.row
            return Reply()
        }
        // Só o que está na tela do celular pode receber comando.
        guard let id = command.row, let item = monitor.phoneBoard(after: board)?.items.first(where: { $0.id == id }) else { return .changed }
        let activity = monitor.activities[id]
        switch command.kind {
        case .open: break
        case .act:
            switch item.row.action?.effect {
            case .end, .explain: monitor.act(on: id, from: .phone, seen: command.seen)
            default: return .changed
            }
        case .confirm:
            guard let question = command.question, monitor.confirm(id, number: question) else { return .changed }
        case .cancel:
            if activity?.isQuestion == true { guard let question = command.question, monitor.phoneQuestion(on: id) == question else { return .changed } }
            monitor.dismiss(id)
        case .undo:
            guard case .done(_, let entry?) = activity, entry.id == command.entry else { return .changed }
            monitor.undo(entry, on: id, from: .phone)
        }
        return Reply()
    }
}
