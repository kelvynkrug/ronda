import Foundation
import Testing
@testable import RondaEngine
@testable import RondaPanel

/// Um `tailscale` de mentira, que guarda o que foi publicado num arquivo.
private struct FakeTailscale {
    let folder: URL, tailnet: Tailnet
    private var config: URL { folder.appendingPathComponent("serve.json") }

    init(serving: String = "{}", state: String = "Running") throws {
        folder = try scratch()
        let tool = folder.appendingPathComponent("tailscale")
        try Data("""
            #!/bin/sh
            cd "\(folder.path)"; echo "$*" >> log
            case "$*" in
            "status --json --peers=false") echo '{"BackendState":"\(state)","Self":{"DNSName":"Mac.exemplo.ts.net.","UserID":7},"User":{"7":{"LoginName":"dono@exemplo.com"}}}';;
            "serve status --json") cat serve.json;;
            "serve --bg --https=8445 "*) echo "{\\"TCP\\":{\\"8445\\":{\\"HTTPS\\":true}},\\"Web\\":{\\"mac.exemplo.ts.net:8445\\":{\\"Handlers\\":{\\"/\\":{\\"Proxy\\":\\"$4\\"}}}}}" > serve.json;;
            "serve --https=8445 off") echo '{}' > serve.json;;
            *) exit 1;;
            esac
            """.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        tailnet = Tailnet(candidates: [tool.path])
        try Data(serving.utf8).write(to: config)
    }

    var log: [String] { ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var published: String { (try? String(contentsOf: config, encoding: .utf8)) ?? "" }
}

@Suite struct TailnetTests {
    private static func serving(_ proxy: String, funnel: Bool = false) -> String {
        #"{"TCP":{"8445":{"HTTPS":true}},"Web":{"mac.exemplo.ts.net:8445":{"Handlers":{"/":{"Proxy":"\#(proxy)"}}}}\#(funnel ? #","AllowFunnel":{"mac.exemplo.ts.net:8445":true}"# : "")}"#
    }

    @Test func readsWhoOwnsTheMac() async throws {
        let fake = try FakeTailscale()
        #expect(try await fake.tailnet.identity() == .init(name: "mac.exemplo.ts.net", login: "dono@exemplo.com"))
        await #expect(throws: PanelError.self) { try await FakeTailscale(state: "Stopped").tailnet.identity() }
        await #expect(throws: PanelError.self) { try await Tailnet(candidates: ["/nao-existe"]).identity() }
    }

    @Test func publishesOnceAndTakesDownOnlyItsOwn() async throws {
        let fake = try FakeTailscale()
        try await fake.tailnet.publish(5000)
        try await fake.tailnet.publish(5000)
        #expect(fake.log.filter { $0.hasPrefix("serve --bg") } == ["serve --bg --https=8445 http://127.0.0.1:5000"])
        try await fake.tailnet.unpublish(5000)
        #expect(fake.published == "{}\n")
    }

    @Test(arguments: [serving("http://127.0.0.1:3000"), serving("http://127.0.0.1:5000", funnel: true), #"{"TCP":{"8445":{"TCPForward":"127.0.0.1:22"}}}"#])
    func neverTouchesWhatIsNotItsOwn(config: String) async throws {
        let fake = try FakeTailscale(serving: config)
        await #expect(throws: PanelError.self) { try await fake.tailnet.publish(5000) }
        try await fake.tailnet.unpublish(5000)
        #expect(fake.published == config)
    }
}

@Suite struct PairingTests {
    @Test func codeWorksOnceAndOnlyTheDigestIsKept() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var pairing = Pairing(directory: folder)
        pairing.offerCode()
        let code = try #require(pairing.code).text
        #expect(code.count == 8)
        let secret = try pairing.pair(code.prefix(4).lowercased() + "-" + code.suffix(4))
        #expect(Data(base64Encoded: secret)?.count == 32)
        #expect(throws: Pairing.Refusal.expired) { try pairing.pair(code) }
        let file = folder.appendingPathComponent("iphone.json")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(secret))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        // Vale depois de a Ronda abrir de novo, até desparear.
        var again = Pairing(directory: folder)
        #expect(again.accepts(secret) && !again.accepts("") && !again.accepts(secret + "x"))
        try again.unpair()
        #expect(!again.accepts(secret) && !Pairing(directory: folder).accepts(secret))
    }

    @Test func codeDiesWithTimeAndWithWrongGuesses() throws {
        var pairing = Pairing(directory: try scratch())
        pairing.offerCode(at: Date() - Pairing.codeLife)
        let late = try #require(pairing.code).text
        #expect(throws: Pairing.Refusal.expired) { try pairing.pair(late) }
        pairing.offerCode()
        let code = try #require(pairing.code).text
        for _ in 0..<4 { #expect(throws: Pairing.Refusal.wrong) { try pairing.pair("00000000") } }
        #expect(throws: Pairing.Refusal.expired) { try pairing.pair("00000000") }
        #expect(throws: Pairing.Refusal.expired) { try pairing.pair(code) }
    }

    @Test func pairingAnotherReplacesTheFirst() throws {
        var pairing = Pairing(directory: try scratch())
        pairing.offerCode()
        let first = try pairing.pair(pairing.code!.text)
        pairing.offerCode()
        #expect(pairing.accepts(first))
        let second = try pairing.pair(pairing.code!.text)
        #expect(!pairing.accepts(first) && pairing.accepts(second))
    }
}

@Suite struct RequestTests {
    @Test func readsHeadersWithoutCase() throws {
        let request = try Request(head: Data("POST /command?x=1 HTTP/1.1\r\nHost: a:1\r\nContent-Length: 5\r\nX-A: 1\r\nx-a: 2".utf8))
        #expect(request.method == "POST" && request.path == "/command" && request.headers == ["host": "a:1", "content-length": "5", "x-a": "1, 2"])
        #expect(try request.bodyLength() == 5)
    }

    /// O que dois servidores poderiam entender de jeitos diferentes não passa.
    @Test(arguments: [
        "GET / HTTP/2", "GET / HTTP/1.0", "GET  / HTTP/1.1", "GET http://a/ HTTP/1.1", "GET /", "", "GET / HTTP/1.1\r\nHost: a\r\nHost: b", "GET / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 1",
        "POST / HTTP/1.1\r\nTransfer-Encoding: chunked", "POST / HTTP/1.1\r\nContent-Length: +1", "POST / HTTP/1.1\r\nContent-Length: -1", "POST / HTTP/1.1\r\nContent-Length: 65537",
        "POST / HTTP/1.1\r\nContent-Length : 1", "GET / HTTP/1.1\r\nA: 1\r\n dobra", "GET / HTTP/1.1\r\nA: 1\nB: 2", "GET / HTTP/1.1\r\nsem dois pontos",
    ]) func refusesAmbiguity(head: String) { #expect(throws: Request.Problem.self) { try Request(head: Data(head.utf8)) } }
}

/// Quem se conecta e não se comporta não pode prender o servidor.
@Suite struct HTTPServerTests {
    private func connect(_ port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try #require(result == 0)
        return fd
    }

    private func status(_ port: UInt16) async throws -> String {
        try await Shell().run(path: "/usr/bin/curl", ["-s", "--max-time", "2", "-o", "/dev/null", "-w", "%{http_code}", "http://127.0.0.1:\(port)/"], timeout: 5).text
    }

    @Test(arguments: [false, true]) func stuckClientsLoseTheirPlace(isStream: Bool) async throws {
        let server = HTTPServer(requestTimeout: isStream ? 5 : 1, streamTimeout: 1) { request in
            guard request.path == "/fluxo" else { return Response(status: 200) }
            return Response(status: 200, body: .stream(AsyncStream { $0.yield(Data(count: 8 << 20)) }))
        }
        let port = try await server.start(port: 0)
        defer { server.stop() }
        // Um não termina o pedido, o outro pede o fluxo e nunca lê.
        let text = isStream ? "GET /fluxo HTTP/1.1\r\n\r\n" : "GET / HTTP/1.1\r\nHost"
        let clients = try (0..<16).map { _ in try connect(port) }
        defer { clients.forEach { close($0) } }
        for client in clients { _ = text.withCString { send(client, $0, strlen($0), 0) } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await status(port) == "000")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(try await status(port) == "200")
    }

    /// O fim do fluxo fecha a conexão, sem esperar o prazo.
    @Test func endedStreamClosesTheConnection() async throws {
        let server = HTTPServer { _ in Response(status: 200, body: .stream(AsyncStream { $0.yield(Data("a\n".utf8)); $0.yield(Data("b\n".utf8)); $0.finish() })) }
        let port = try await server.start(port: 0), started = Date()
        defer { server.stop() }
        #expect(try await Shell().run(path: "/usr/bin/curl", ["-sN", "--max-time", "5", "http://127.0.0.1:\(port)/"]).text == "a\nb\n")
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func refusesHugeHeadsAndLeftovers() async throws {
        let server = HTTPServer { _ in Response(status: 200) }
        let port = try await server.start(port: 0)
        defer { server.stop() }
        let curl = ["-s", "--max-time", "3", "-o", "/dev/null", "-w", "%{http_code}"], url = "http://127.0.0.1:\(port)/"
        #expect(try await Shell().run(path: "/usr/bin/curl", curl + ["-H", "X: " + String(repeating: "a", count: 20_000), url]).text != "200")
        #expect(try await Shell().run(path: "/usr/bin/curl", curl + ["-H", "Content-Length: 1", "--data-binary", "abc", url]).text == "400")
        #expect(try await status(port) == "200")
    }
}

/// O painel inteiro, com pedidos de verdade na porta local.
@Suite(.serialized) @MainActor struct PanelTests {
    @MainActor private struct Setup {
        let docker: FakeDocker, tailscale: FakeTailscale, monitor: RondaMonitor, panel: Panel
        var base: String { "http://127.0.0.1:\(panel.localPort)" }
        let owner = ["Host: mac.exemplo.ts.net:8445", "Tailscale-User-Login: dono@exemplo.com"]
        let page = ["Origin: https://mac.exemplo.ts.net:8445", "Content-Type: application/json"]

        /// Um `curl` de verdade: devolve o corpo e o estado.
        func ask(_ path: String, _ headers: [String], body: String? = nil, base: String? = nil, seconds: Int = 5) async throws -> (status: Int, body: String) {
            let arguments = ["-sN", "--max-time", "\(seconds)", "-w", "\n%{http_code}"] + headers.flatMap { ["-H", $0] } + (body.map { ["--data-binary", $0] } ?? []) + [(base ?? self.base) + path]
            let lines = try await Shell().run(path: "/usr/bin/curl", arguments, timeout: 15).text.components(separatedBy: "\n")
            return (Int(lines.last ?? "") ?? 0, lines.dropLast().joined(separator: "\n"))
        }

        func pair() async throws -> String {
            panel.offerCode()
            let answer = try await ask("/pair", owner + page, body: #"{"code":"\#(panel.code!.text)"}"#)
            return try #require(JSONDecoder().decode([String: String].self, from: Data(answer.body.utf8))["secret"])
        }

        func command(_ secret: String, _ fields: String, id: UUID = UUID()) async throws -> String {
            try await ask("/command", owner + page + ["Authorization: Bearer \(secret)"], body: #"{"id":"\#(id)",\#(fields)}"#).body
        }

        func end() async {
            panel.turn(on: false)
            await panel.settle()
            #expect(panel.phase == .off && tailscale.published == "{}\n")
            for folder in [docker.folder, tailscale.folder] { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private func setup(port: UInt16 = 0) async throws -> Setup {
        let docker = try FakeDocker(["c1"]), tailscale = try FakeTailscale(), defaults = try testDefaults(), data = docker.folder.appendingPathComponent("dados")
        let monitor = RondaMonitor(builder: SnapshotBuilder(roots: [docker.folder.path + "/nada"], shell: docker.actions.shell), defaults: defaults, history: History(directory: data))
        monitor.present(try await PanelSample.snapshot(docker))
        let web = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/RondaPanel/Web").standardizedFileURL
        let panel = Panel(monitor: monitor, directory: data, defaults: defaults, tailnet: tailscale.tailnet, web: web, port: port)
        panel.turn(on: true)
        await panel.settle()
        #expect(panel.phase == .on(URL(string: "https://mac.exemplo.ts.net:8445")!))
        return Setup(docker: docker, tailscale: tailscale, monitor: monitor, panel: panel)
    }

    @Test func nothingAnswersWithoutPairing() async throws {
        let s = try await setup()
        let state = #"{"id":"\#(UUID())","kind":"open"}"#
        #expect(try await s.ask("/stream", s.owner).status == 401)
        #expect(try await s.ask("/stream", s.owner + ["Authorization: Bearer x"]).status == 401)
        #expect(try await s.ask("/command", s.owner + s.page, body: state).status == 401)
        #expect(try await s.ask("/", s.owner).body.contains("app.js"))
        #expect(try await s.ask("/../Panel.swift", s.owner + ["--path-as-is"]).status != 200)
        // Outro nome, outra conta ou outra página.
        #expect(try await s.ask("/", ["Host: 127.0.0.1", s.owner[1]]).status == 421)
        #expect(try await s.ask("/", [s.owner[0]]).status == 403)
        #expect(try await s.ask("/", [s.owner[0], "Tailscale-User-Login: outra@exemplo.com"]).status == 403)
        // Parear é o único pedido que muda algo sem segredo, então também só vale da própria página.
        s.panel.offerCode()
        let typed = #"{"code":"\#(s.panel.code!.text)"}"#
        for origin in [[], ["Origin: https://mac.exemplo.ts.net"], ["Origin: https://mac.exemplo.ts.net:8443"]] {
            #expect(try await s.ask("/pair", s.owner + [s.page[1]] + origin, body: typed).status == 403)
        }
        #expect(try await s.ask("/pair", s.owner + s.page, body: #"{"code":"00000000"}"#).body.contains("Código errado"))
        #expect(s.panel.pairedAt == nil)
        let secret = try await s.pair(), key = "Authorization: Bearer \(secret)"
        #expect(try await s.ask("/command", s.owner + [key, s.page[1]], body: state).status == 403)
        #expect(try await s.ask("/command", s.owner + [key, s.page[1], "Origin: https://mac.exemplo.ts.net"], body: state).status == 403)
        #expect(try await s.ask("/command", s.owner + [key, s.page[0], "Content-Type: text/plain"], body: state).status == 403)
        #expect(try await s.ask("/command", s.owner + s.page + [key], body: state).status == 200)
        await s.end()
        #expect(try await s.ask("/", s.owner, seconds: 2).status == 0)
    }

    /// Ao abrir a Ronda de novo ele volta sozinho, sem deixar um código solto.
    @Test func comesBackWithoutOfferingACode() async throws {
        let s = try await setup()
        #expect(s.panel.code != nil)
        s.panel.withdrawCode()
        s.panel.resume()
        await s.panel.settle()
        #expect(s.panel.code == nil && s.panel.isWanted)
        await s.end()
        s.panel.resume()
        #expect(s.panel.phase == .off)
    }

    /// Só o próprio Mac fala com a porta. O resto da rede passa pelo Tailscale.
    @Test(.enabled(if: !Host.current().addresses.filter { $0.contains(".") && !$0.hasPrefix("127.") }.isEmpty)) func otherAddressesOfThisMacDoNotAnswer() async throws {
        let s = try await setup()
        for address in Host.current().addresses.filter({ $0.contains(".") && !$0.hasPrefix("127.") }) {
            #expect(try await s.ask("/", s.owner, base: "http://\(address):\(s.panel.localPort)", seconds: 2).status == 0, "respondeu em \(address)")
        }
        #expect(try await s.ask("/", s.owner).status == 200)
        await s.end()
    }

    @Test func streamsTheScreenAndEndsWhenUnpaired() async throws {
        let s = try await setup(), secret = try await s.pair()
        async let reading = s.ask("/stream", s.owner + ["Authorization: Bearer \(secret)"], seconds: 10)
        for _ in 0..<60 where s.panel.lastSeen == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(700))
        let started = Date()
        #expect(s.panel.unpair())
        let body = try await reading.body
        #expect(Date().timeIntervalSince(started) < 3)
        let first = try #require(body.split(separator: "\n").first)
        struct Screen: Decodable { struct Section: Decodable { struct Row: Decodable { var title: String }; var id: String; var rows: [Row] }; var sections: [Section] }
        let screen = try JSONDecoder().decode(Screen.self, from: Data(first.utf8))
        #expect(screen.sections.map(\.id) == ["safe", "watch", "busy"] && screen.sections[0].rows.map(\.title).contains("padaria"))
        #expect(try await s.ask("/stream", s.owner + ["Authorization: Bearer \(secret)"]).status == 401)
        await s.end()
    }

    @Test func commandsActOnceAndOnlyOnWhatIsShown() async throws {
        let s = try await setup(), secret = try await s.pair(), id = "stack|padaria"
        #expect(try await s.command(secret, #""kind":"act","row":"stack|outra""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"act","row":"worktree|/p""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"act","row":"\#(id)""#) == #"{"ok":true}"#)
        let question = try #require(s.monitor.phoneQuestion(on: id))
        #expect(try await s.command(secret, #""kind":"confirm","row":"\#(id)","question":"\#(UUID())""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"cancel","row":"\#(id)","question":"\#(UUID())""#).contains("mudou"))
        #expect(s.docker.up == ["c1"])
        let command = UUID(), confirm = #""kind":"confirm","row":"\#(id)","question":"\#(question)""#
        #expect(try await s.command(secret, confirm, id: command) == #"{"ok":true}"#)
        // A resposta se perdeu e o celular repetiu: vale o que já aconteceu.
        #expect(try await s.command(secret, confirm, id: command) == #"{"ok":true}"#)
        for _ in 0..<100 where s.monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
        guard case .done(_, let entry?) = s.monitor.activities[id] else { Issue.record("não terminou"); return }
        #expect(s.docker.up.isEmpty && s.docker.log.components(separatedBy: "stop").count == 2)
        #expect(try await s.command(secret, #""kind":"undo","row":"\#(id)","entry":"\#(UUID())""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"undo","row":"\#(id)","entry":"\#(entry.id)""#) == #"{"ok":true}"#)
        for _ in 0..<100 where s.monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.docker.up == ["c1"])
        await s.end()
    }

    /// Outro iPhone entrou: o primeiro sai na hora, e sem ninguém olhando o monitor volta ao ritmo de fundo.
    @Test func anotherPhoneTakesOverAndTheMonitorRests() async throws {
        let s = try await setup(), first = try await s.pair()
        s.panel.grace = 0.3
        #expect(!s.monitor.isOpen)
        async let reading = s.ask("/stream", s.owner + ["Authorization: Bearer \(first)"], seconds: 10)
        for _ in 0..<100 where !s.monitor.isOpen { try await Task.sleep(for: .milliseconds(20)) }
        #expect(s.monitor.isOpen)
        let started = Date()
        _ = try await s.pair()
        _ = try await reading
        #expect(Date().timeIntervalSince(started) < 4)
        #expect(try await s.ask("/stream", s.owner + ["Authorization: Bearer \(first)"]).status == 401)
        for _ in 0..<100 where s.monitor.isOpen { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!s.monitor.isOpen)
        await s.end()
    }

    /// Botão cheio age num toque, com o rótulo visto vindo pelo pedido.
    @Test func fullButtonActsThroughTheServer() async throws {
        let s = try await setup(), secret = try await s.pair(), id = "stack|padaria"
        #expect(try await s.command(secret, #""kind":"act","row":"\#(id)","seen":"Parar""#) == #"{"ok":true}"#)
        #expect(s.monitor.phoneQuestion(on: id) == nil)
        for _ in 0..<100 where s.monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.docker.up.isEmpty)
        await s.end()
    }

    /// Alguém limpou o `tailscale serve`: a Ronda percebe e publica de novo.
    @Test func publishesAgainWhenTheAddressIsGone() async throws {
        let s = try await setup()
        s.panel.turn(on: false)
        await s.panel.settle()
        s.panel.checkInterval = 0.2
        s.panel.turn(on: true)
        await s.panel.settle()
        try Data("{}".utf8).write(to: s.tailscale.folder.appendingPathComponent("serve.json"))
        for _ in 0..<100 where !s.tailscale.published.contains("8445") { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.tailscale.published.contains("8445"))
        // Outro serviço tomou a porta: diz isso em vez de seguir "No ar", e não mexe nela.
        let other = #"{"TCP":{"8445":{"TCPForward":"127.0.0.1:22"}}}"#
        try Data(other.utf8).write(to: s.tailscale.folder.appendingPathComponent("serve.json"))
        for _ in 0..<100 { if case .failed = s.panel.phase { break }; try await Task.sleep(for: .milliseconds(50)) }
        guard case .failed = s.panel.phase else { Issue.record("seguiu no ar"); return }
        #expect(s.tailscale.published == other)
        s.panel.turn(on: false)
        await s.panel.settle()
        for folder in [s.docker.folder, s.tailscale.folder] { try? FileManager.default.removeItem(at: folder) }
    }

    /// Só para as capturas: deixa o painel no ar com dados inventados, no máximo pelo tempo pedido.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RONDA_PAINEL_AMOSTRA"] != nil)) func servesSampleForCaptures() async throws {
        let seconds = Double(ProcessInfo.processInfo.environment["RONDA_PAINEL_AMOSTRA"] ?? "") ?? 60
        let s = try await setup(port: 47399)
        s.panel.offerCode()
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RONDA_PAINEL_CODIGO"]!), end = Date() + seconds
        try Data(s.panel.code!.text.utf8).write(to: file)
        // Quem captura apaga o arquivo quando termina.
        while Date() < end, FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(300)) }
        await s.end()
    }
}

/// Um Mac inventado, com um pouco de tudo o que a tela inicial mostra.
enum PanelSample {
    static func snapshot(_ docker: FakeDocker) async throws -> Snapshot {
        // Adiante de agora, para a leitura de verdade não tomar o lugar dele.
        let now = Date() + 86_400, gb = { (value: Double) in UInt64(value * 1_073_741_824) }
        func stack(_ name: String, _ ids: [(String, String, Double)], hours: Double) -> DockerStack {
            var stack = DockerStack(name: name, path: nil, containers: ids.map { DockerContainer(id: $0.0, name: "\(name)-\($0.1)") })
            for index in ids.indices {
                stack.containers[index].memoryBytes = gb(ids[index].2)
                stack.containers[index].cpuPercent = 1
                stack.containers[index].startedAt = now - hours * 3600
            }
            return stack
        }
        func session(_ pid: Int32, _ agent: AgentSession.Agent, _ name: String, _ size: Double, hours: Double, status: String? = "idle", resumable: Bool = true) -> AgentSession {
            var session = AgentSession(pid: pid, agent: agent, startedAt: now - hours * 3600, memoryBytes: gb(size), processCount: 4)
            (session.name, session.status, session.lastActivity, session.isResumable, session.cwd) = (name, status, now - (status == "busy" ? 5 : hours * 3600), resumable, "/Users/eu/projetos")
            (session.sessionId, session.projectDirectory, session.configDir) = ("s\(pid)", "/Users/eu/projetos", "/Users/eu/.claude")
            return session
        }
        func app(_ pid: Int32, _ name: String, _ bundle: String, _ size: Double, _ processes: Int) -> MachineApp {
            MachineApp(pid: pid, name: name, path: "/Applications/\(name).app", bundleId: bundle, startedAt: now - 80_000, memoryBytes: gb(size), cpuPercent: 2, processCount: processes, canQuit: true)
        }
        var snapshot = Snapshot(
            generatedAt: now, memory: SystemMemory(totalBytes: gb(48), usedBytes: gb(41.3), swapUsedBytes: gb(2), pressure: .warning),
            projects: [
                Project(name: "loja", path: "/Users/eu/loja", sessions: [session(910_001, .claude, "Revisar financeiro", 1.4, hours: 50)],
                        stacks: [stack("padaria", [("c1", "db", 1.2)], hours: 41), stack("loja-social", [("x1", "db", 1.2), ("x2", "studio", 0.64), ("x3", "storage", 0.51), ("x4", "realtime", 0.42), ("x5", "kong", 0.38)], hours: 41)], worktrees: []),
                Project(name: "painel", path: "/Users/eu/painel", sessions: [session(910_002, .claude, "Painel no iPhone com um nome comprido", 1.1, hours: 3, status: "busy"), session(910_003, .codex, "Testes do motor", 0.6, hours: 0.4)], stacks: [], worktrees: []),
                Project(name: "site", path: "/Users/eu/site", sessions: [session(910_004, .codex, "Trocar o banner", 0.9, hours: 70, resumable: false)], stacks: [], worktrees: []),
            ], repeatedCommands: [], orphans: [], warnings: []
        )
        snapshot.apps = [app(920_001, "Google Chrome", "x.chrome", 9.8, 50), app(920_002, "Orca", "com.stablyai.orca", 3.9, 31), app(920_003, "Xcode", "x.xcode", 2.9, 6), app(920_004, "Figma", "x.figma", 1.6, 9), app(920_005, "Tailscale", "io.tailscale.ipn.macsys", 0.1, 2)]
        snapshot.load.cpuPercent = 38
        return snapshot
    }
}
