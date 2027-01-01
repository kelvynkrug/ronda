#if DEBUG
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

        /// Vai até o lugar, como o celular faz, e devolve o que ele mostra lá. Só o que foi mostrado aceita comando.
        @discardableResult func look(_ secret: String, _ tab: String, _ open: String..., grouping: String = "project", order: String = "memory") async throws -> [String: Any] {
            let place: [String: Any] = ["tab": tab, "open": open, "grouping": grouping, "order": order]
            let text = String(decoding: try JSONSerialization.data(withJSONObject: place), as: UTF8.self)
            #expect(try await command(secret, #""kind":"open","place":\#(text)"#) == #"{"ok":true}"#)
            return try await screen(secret)
        }

        func screen(_ secret: String) async throws -> [String: Any] {
            let body = try await ask("/stream", owner + ["Authorization: Bearer \(secret)"], seconds: 1).body
            let last = try #require(body.split(separator: "\n").last { $0.hasPrefix("{") })
            return try #require(JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
        }

        func settled(_ id: String) async throws -> RondaMonitor.Activity? {
            for _ in 0..<100 where monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
            return monitor.activities[id]
        }

        func end() async {
            panel.turn(on: false)
            await panel.settle()
            #expect(panel.phase == .off && tailscale.published == "{}\n")
            for folder in [docker.folder, tailscale.folder] { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Responde na hora, apontando a stack solta e uma regra.
    static func sampleConversation() -> Conversation {
        Conversation(read: { SampleMac.snapshot() }) { inquiry, _ in
            try? await Task.sleep(for: .milliseconds(400))
            let name = inquiry.brief.items.first { $0.name == "padaria" }?.id ?? ""
            return (RawReply(text: "A stack padaria está parada há 41 horas e nenhuma sessão usa o projeto. Pará-la devolve 1,2 GB.", actions: [.init(item: name, reason: "Parada há 41 horas, sem sessão no projeto.")], rule: .init(target: "stacks", hours: 8, project: "", suggest: true)), .claude)
        }
    }

    private func setup(port: UInt16 = 0, showing sample: Snapshot = SampleMac.snapshot()) async throws -> Setup {
        let docker = try FakeDocker(["c1"]), tailscale = try FakeTailscale(), defaults = try testDefaults(), data = docker.folder.appendingPathComponent("dados")
        let monitor = RondaMonitor(builder: SnapshotBuilder(roots: [docker.folder.path + "/nada"], shell: docker.actions.shell), defaults: defaults, history: History(directory: data))
        monitor.useSampleDisk()
        monitor.accountFolders = { ["/Users/eu/.claude", "/Users/eu/.claude-trabalho"] }
        monitor.readPast = { _ in nil }
        monitor.present(sample)
        let web = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/RondaPanel/Web").standardizedFileURL
        let panel = Panel(monitor: monitor, conversation: Self.sampleConversation(), directory: data, defaults: defaults, tailnet: tailscale.tailnet, web: web, port: port)
        panel.turn(on: true)
        await panel.settle()
        #expect(panel.phase == .on(URL(string: "https://mac.exemplo.ts.net:8445")!))
        return Setup(docker: docker, tailscale: tailscale, monitor: monitor, panel: panel)
    }

    @Test func nothingAnswersWithoutPairing() async throws {
        let s = try await setup()
        let state = #"{"id":"\#(UUID())","kind":"refresh"}"#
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

    /// Um arquivo que a página pede e o servidor não entrega, ou que fica fora da casca, deixa o app em branco sem rede.
    @Test func servesAndKeepsEveryFileOfThePage() async throws {
        let s = try await setup()
        let page = try await s.ask("/", s.owner).body, shell = try await s.ask("/sw.js", s.owner).body
        let files = page.matches(of: /(?:src|href)="([^"]+)"/).map { "/" + $0.1.drop { $0 == "/" } }
        #expect(files.contains("/movimento.js"))
        for file in files {
            #expect(try await s.ask(file, s.owner).status == 200, "\(file)")
            #expect(shell.contains("'\(file)'"), "\(file)")
        }
        await s.end()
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
        struct Screen: Decodable { struct Section: Decodable { struct Row: Decodable { var title: String }; var id: String; var rows: [Row] }; struct Home: Decodable { var sections: [Section] }; var home: Home }
        let screen = try JSONDecoder().decode(Screen.self, from: Data(first.utf8)).home
        #expect(screen.sections.map(\.id) == ["safe", "watch", "busy"] && screen.sections[0].rows.map(\.title).contains("padaria"))
        #expect(try await s.ask("/stream", s.owner + ["Authorization: Bearer \(secret)"]).status == 401)
        await s.end()
    }

    @Test func commandsActOnceAndOnlyOnWhatIsShown() async throws {
        let s = try await setup(), secret = try await s.pair(), id = "stack|padaria"
        // Antes de o celular ver a tela, nem o que existe aceita comando.
        #expect(try await s.command(secret, #""kind":"act","row":"\#(id)""#).contains("mudou"))
        try await s.look(secret, "home")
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

    /// O "Ok" e o "Cancelar" do celular podem chegar depois de alguém perguntar no Mac pela mesma linha.
    @Test func lateOkKeepsTheQuestionOpenOnTheMac() async throws {
        let s = try await setup(), secret = try await s.pair(), id = "disk|simulator|A1"
        try await s.look(secret, "disk")
        s.monitor.act(on: id)
        #expect(s.monitor.activity(id)?.isQuestion == true && s.monitor.activity(id, on: .phone) == nil)
        #expect(try await s.command(secret, #""kind":"cancel","row":"\#(id)""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"cancel","row":"\#(id)","question":"\#(UUID())""#).contains("mudou"))
        #expect(s.monitor.activity(id)?.isQuestion == true)
        await s.end()
    }

    /// Os botões do celular ficam travados até o retrato do lugar pedido chegar, e ele pode ser igual ao anterior.
    @Test func everyVisitBringsTheScreenBack() async throws {
        let s = try await setup(), secret = try await s.pair(), visit = #""kind":"open","place":{"tab":"more","open":[],"grouping":"project","order":"memory"}"#
        try await s.look(secret, "more")
        func screens(_ visits: Int) async throws -> Int {
            async let reading = s.ask("/stream", s.owner + ["Authorization: Bearer \(secret)"], seconds: 3)
            try await Task.sleep(for: .milliseconds(900))
            for _ in 0..<visits { _ = try await s.command(secret, visit); try await Task.sleep(for: .milliseconds(500)) }
            return try await reading.body.split(separator: "\n").filter { $0.hasPrefix("{") }.count
        }
        let quiet = try await screens(0)
        #expect(try await screens(2) >= quiet + 2)
        await s.end()
    }

    /// Fechar aba e apagar pasta nunca agem no primeiro toque.
    @Test func tabsAndFoldersAlwaysAsk() async throws {
        let app = MachineApp(pid: 920_009, name: "Chrome", path: "/Applications/Chrome.app", bundleId: "com.google.Chrome", startedAt: Date(), memoryBytes: 500 << 20, processCount: 2, canQuit: true), browser = Board.rowId(app)
        var sample = SampleMac.complete(worktree: "/Users/eu/worktrees/fix/frete-gratis", repository: "/Users/eu/loja")
        sample.apps = [app]
        sample.inside[browser] = [ProcessItem(pid: 920_010, startedAt: Date(), path: "/Chrome/Helper", name: "Página", note: "", memoryBytes: 100, pids: [920_010], owner: browser, root: app.pid, fate: .ends("Encerrar?"), isPage: true)]
        let s = try await setup(showing: sample), secret = try await s.pair()
        let script = s.docker.folder.appendingPathComponent("osascript"), log = s.docker.folder.appendingPathComponent("fechou")
        try Data("#!/bin/sh\n[ $# -eq 6 ] && touch '\(log.path)'\necho '{\"tabs\":[{\"id\":\"7\",\"title\":\"Cardápio\",\"url\":\"https://padaria.example\"}],\"hidden\":0}'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        s.monitor.useSampleTabs(script.path) { _ in .granted }
        try await s.look(secret, "all", browser)
        let tabs = try #require((try await s.screen(secret)["open"] as? [String: Any])?["tabs"] as? [String: Any]), row = try #require((tabs["rows"] as? [[String: Any]])?.first?["id"] as? String)
        #expect(try await s.command(secret, #""kind":"closeTab","row":"\#(row)""#) == #"{"ok":true}"#)
        #expect(s.monitor.phoneQuestion(on: row) != nil && !FileManager.default.fileExists(atPath: log.path))
        let folder = "worktree|/Users/eu/worktrees/fix/frete-gratis"
        #expect(try await s.command(secret, #""kind":"trash","row":"\#(folder)""#) == #"{"ok":true}"#)
        // Com arquivos por salvar ele só explica, sem oferecer o apagar.
        switch s.monitor.activity(folder, on: .phone) { case .confirming, .note: break; case let other: Issue.record("agiu sem perguntar: \(String(describing: other))") }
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
        try await s.look(secret, "home")
        #expect(try await s.command(secret, #""kind":"act","row":"\#(id)","seen":"Parar""#) == #"{"ok":true}"#)
        #expect(s.monitor.phoneQuestion(on: id) == nil)
        for _ in 0..<100 where s.monitor.activities[id]?.isBusy == true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.docker.up.isEmpty)
        await s.end()
    }

    /// Cada aba manda só o que é dela, e nada do que não aparece na tela.
    @Test func eachTabCarriesOnlyItsOwnScreen() async throws {
        let s = try await setup(showing: SampleMac.complete(worktree: "/Users/eu/worktrees/fix/frete-gratis", repository: "/Users/eu/loja")), secret = try await s.pair()
        let tabs = ["home", "all", "disk", "talk", "more"]
        let session = try #require(s.monitor.phoneBoard()?.items.first { $0.row.title == "Revisar financeiro" }).id, sheet = "worktree|/Users/eu/worktrees/fix/frete-gratis"
        for (tab, open) in tabs.map({ ($0, [String]()) }) + [("home", [session]), ("all", [sheet])] {
            let screen = open.isEmpty ? try await s.look(secret, tab) : try await s.look(secret, tab, open[0])
            #expect(tabs.filter { screen[$0] != nil } == [tab] && (screen["open"] != nil) == !open.isEmpty)
            let text = String(decoding: try JSONSerialization.data(withJSONObject: screen, options: .withoutEscapingSlashes), as: UTF8.self)
            for hidden in ["s910001", "/Users/eu/.claude", "configDir", "sessionId"] { #expect(!text.contains(hidden), "\(hidden) em \(tab)") }
        }
        let all = try #require(try await s.look(secret, "all", grouping: "none", order: "cpu")["all"] as? [String: Any])
        #expect((all["lists"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["esquecido", "repetidos", "portas", "orfaos"])
        #expect((all["gauges"] as? [Any])?.count == 4 && (all["groups"] as? [Any])?.count == 1)
        // A escolha do celular não mexe na do Mac.
        #expect(s.monitor.arrangement == Arrangement())
        await s.end()
    }

    @Test func batchRunsOnlyAsThePhoneShowedIt() async throws {
        let s = try await setup(), secret = try await s.pair(), id = Batch.sweepId
        try await s.look(secret, "home")
        #expect(try await s.command(secret, #""kind":"start","row":"\#(id)""#) == #"{"ok":true}"#)
        func batch() -> Batch? { s.monitor.phoneList(Arrangement(), after: nil)?.batch(id) }
        // A conferência é do celular: o popover não a mostra nem a confirma.
        let asked = try #require(batch()), number = try #require(asked.number)
        #expect(asked.owner == .phone && s.monitor.board?.sweep?.phase == .ready)
        s.monitor.confirm(try #require(s.monitor.board?.sweep))
        #expect(batch()?.phase == .confirming && s.docker.up == ["c1"])
        try await s.look(secret, "home", id)
        for step in asked.steps where step.id != "stack|padaria" {
            let off = #""kind":"step","row":"\#(id)","question":"\#(number)","step":"\#(step.id)","on":false"#
            #expect(try await s.command(secret, off) == #"{"ok":true}"#)
            // Pedido de novo, ele continua desmarcado.
            #expect(try await s.command(secret, off) == #"{"ok":true}"#)
        }
        let all = asked.steps.map { #""\#($0.id)""# }.joined(separator: ",")
        #expect(try await s.command(secret, #""kind":"run","row":"\#(id)","question":"\#(number)","steps":[\#(all)]"#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"run","row":"\#(id)","question":"\#(UUID())","steps":["stack|padaria"]"#).contains("mudou"))
        #expect(s.docker.up == ["c1"])
        #expect(try await s.command(secret, #""kind":"run","row":"\#(id)","question":"\#(number)","steps":["stack|padaria"]"#) == #"{"ok":true}"#)
        for _ in 0..<100 where !s.docker.up.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.docker.up.isEmpty)
        for _ in 0..<100 where s.monitor.history?.first?.state != .done { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.monitor.history?.count == 1 && s.monitor.history?.first?.isRemote == true)
        await s.end()
    }

    /// A folha age sobre a pasta, então leva o commit e a conta que estavam na tela.
    @Test func sheetActsOnTheWorktreeThatWasSeen() async throws {
        let sandbox = try await GitSandbox()
        try sandbox.write("novo.txt", "x\n", in: sandbox.worktree)
        var sample = SampleMac.complete(worktree: sandbox.worktree, repository: sandbox.repo)
        let head = try await sandbox.git("rev-parse", "HEAD", in: sandbox.worktree)
        sample.projects[0].worktrees[1].head = head
        sample.projects[0].worktrees[1].branch = sandbox.branch
        let s = try await setup(showing: sample), secret = try await s.pair(), id = "worktree|" + sandbox.worktree, sheet = "folha|" + sandbox.worktree
        try await s.look(secret, "all", id)
        for _ in 0..<60 where s.monitor.review(on: .phone)?.reading == .loading { try await Task.sleep(for: .milliseconds(50)) }
        #expect(s.monitor.review == nil)
        let seen = try #require((try await s.screen(secret)["open"] as? [String: Any])?["sheet"] as? [String: Any])
        #expect(seen["count"] as? Int == 1 && seen["commit"] as? String == head && (seen["account"] as? [String: Any])?["names"] as? [String] == ["padrão", "trabalho"])
        let base = #""row":"\#(id)","commit":"\#(head)""#
        #expect(try await s.command(secret, #""kind":"discard","row":"\#(id)","commit":"outro""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"take",\#(base),"account":"trabalho""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"account",\#(base),"account":"/Users/eu/.claude""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"discard",\#(base)"#) == #"{"ok":true}"#)
        #expect(s.monitor.activity(sheet) == nil)
        try await s.look(secret, "all", id)
        let question = try #require(s.monitor.phoneQuestion(on: sheet))
        #expect(try await s.command(secret, #""kind":"confirm","row":"\#(sheet)","question":"\#(question)""#) == #"{"ok":true}"#)
        guard case .done(_, let entry?) = try await s.settled(sheet) else { Issue.record("não descartou"); return }
        #expect(!FileManager.default.fileExists(atPath: sandbox.worktree + "/novo.txt") && entry.isRemote == true)
        #expect(try await s.command(secret, #""kind":"undo","row":"\#(sheet)","entry":"\#(entry.id)""#) == #"{"ok":true}"#)
        _ = try await s.settled(sheet)
        #expect(FileManager.default.fileExists(atPath: sandbox.worktree + "/novo.txt"))
        await s.end()
    }

    @Test func conversationPointsAndOnlyTheCardActs() async throws {
        let s = try await setup(), secret = try await s.pair(), id = "stack|padaria"
        try await s.look(secret, "talk")
        #expect(try await s.command(secret, #""kind":"ask","text":"  ""#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"ask","text":"o que dá para parar?""#) == #"{"ok":true}"#)
        #expect(try await s.command(secret, #""kind":"ask","text":"e agora?""#).contains("ainda está respondendo"))
        var turn: [String: Any] = [:]
        for _ in 0..<5 {
            turn = ((try await s.screen(secret)["talk"] as? [String: Any])?["turns"] as? [[String: Any]])?.last ?? [:]
            if turn["state"] as? String == "answered" { break }
        }
        let number = try #require(turn["id"] as? Int), card = try #require((turn["cards"] as? [[String: Any]])?.first?["row"] as? [String: Any])
        #expect(card["id"] as? String == id && turn["rule"] != nil)
        // A regra proposta só vale depois do toque, e volta ao que era.
        #expect(s.monitor.rules.stackHours == 24)
        #expect(try await s.command(secret, #""kind":"applyRule","turn":\#(number + 1)"#).contains("mudou"))
        #expect(try await s.command(secret, #""kind":"applyRule","turn":\#(number)"#) == #"{"ok":true}"#)
        #expect(s.monitor.rules.stackHours == 8)
        #expect(try await s.command(secret, #""kind":"undoRule","turn":\#(number)"#) == #"{"ok":true}"#)
        #expect(s.monitor.rules.stackHours == 24)
        #expect(try await s.command(secret, #""kind":"undoRule","turn":\#(number)"#).contains("mudou"))
        #expect(s.docker.up == ["c1"])
        #expect(try await s.command(secret, #""kind":"act","row":"\#(id)""#) == #"{"ok":true}"#)
        #expect(s.monitor.phoneQuestion(on: id) != nil)
        await s.end()
    }

    /// Nada vem livre do celular: prazo, projeto e pasta têm de ser os que o Mac ofereceu.
    @Test func rulesAndFoldersTakeOnlyWhatTheMacOffers() async throws {
        let s = try await setup(), secret = try await s.pair()
        let folders = try #require((try await s.look(secret, "more", "pastas")["open"] as? [String: Any])?["folders"] as? [[String: Any]])
        #expect(folders.count == s.monitor.folders.count)
        for bad in [#""kind":"rule","row":"sessions","hours":5"#, #""kind":"rule","row":"outra","hours":4"#, #""kind":"rule","row":"/nao/existe","on":false"#, #""kind":"folder","row":"/etc","on":true"#, #""kind":"folder","row":"/etc","on":false"#] {
            #expect(try await s.command(secret, bad).contains("mudou"), "aceitou \(bad)")
        }
        #expect(s.monitor.rules == CleaningRules())
        #expect(try await s.command(secret, #""kind":"rule","row":"sessions","hours":4"#) == #"{"ok":true}"#)
        #expect(try await s.command(secret, #""kind":"rule","row":"/Users/eu/loja","on":false"#) == #"{"ok":true}"#)
        #expect(s.monitor.rules.sessionHours == 4 && s.monitor.rules.spared == ["/Users/eu/loja": "loja"])
        // Escolhida no Mac, ela sai da lista ao ser tirada, e mesmo assim o celular consegue devolvê-la.
        let path = s.docker.folder.appendingPathComponent("projetos").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try s.monitor.addFolder(path)
        let kept = try #require(s.monitor.folders.first { $0.path.hasSuffix("/projetos") }).path
        #expect(try await s.command(secret, #""kind":"folder","row":"\#(kept)","on":false"#) == #"{"ok":true}"#)
        #expect(!s.monitor.folders.contains { $0.path == kept && $0.state != .removed })
        #expect(try await s.command(secret, #""kind":"folder","row":"\#(kept)","on":true"#) == #"{"ok":true}"#)
        #expect(s.monitor.folders.contains { $0.path == kept && $0.state != .removed })
        await s.end()
    }

    @Test func diskAlwaysAsks() async throws {
        let s = try await setup(), secret = try await s.pair()
        try await s.look(secret, "disk")
        for id in ["disk|simulator|A1", "disk|image|i2"] {
            #expect(try await s.command(secret, #""kind":"act","row":"\#(id)","seen":"Apagar""#) == #"{"ok":true}"#)
            #expect(s.monitor.phoneQuestion(on: id) != nil, "não perguntou por \(id)")
        }
        // Fora da aba, o item sai da tela e o comando deixa de valer.
        try await s.look(secret, "more")
        #expect(try await s.command(secret, #""kind":"act","row":"disk|simulator|A1""#).contains("mudou"))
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
        let sandbox = try await GitSandbox()
        for n in 1...11 { try sandbox.write("Sources/Carrinho/Etapas/Frete/calculo-do-frete-gratis-\(n).swift", "let n = \(n)\n", in: sandbox.worktree) }
        try sandbox.write("f.txt", "a\nc\n", in: sandbox.worktree)
        try await sandbox.git("add", "f.txt", in: sandbox.worktree)
        try await sandbox.commitAll("feat: calcula o frete pelo peso", in: sandbox.worktree)
        try sandbox.write("Sources/Carrinho/Etapas/Frete/regras-por-estado.swift", "let estados = 27\n", in: sandbox.worktree)
        try sandbox.write("f.txt", "a\nb\nd\n", in: sandbox.worktree)
        var sample = SampleMac.complete(worktree: sandbox.worktree, repository: sandbox.repo)
        sample.projects[0].worktrees[1].head = try await sandbox.git("rev-parse", "HEAD", in: sandbox.worktree)
        let s = try await setup(port: UInt16(ProcessInfo.processInfo.environment["RONDA_PAINEL_PORTA"] ?? "") ?? 47399, showing: sample), now = Date()
        let story = SessionStory(subject: "Frete grátis acima de R$ 200", request: "falta a regra por estado, e confere se o cupom soma com ela", reply: "A regra por estado entrou. Falta decidir se o cupom vale junto com o frete grátis.", branch: "fix/frete-gratis")
        s.monitor.readConversation = { _ in story }
        s.monitor.readPast = { _ in PastConversation(story: story, date: now - 6 * 86_400, ticket: try! JSONDecoder().decode(SessionTicket.self, from: Data(#"{"sessionId":"x","cwd":"","configDir":""}"#.utf8))) }
        let data = s.docker.folder.appendingPathComponent("dados"), history = History(directory: data)
        for (title, detail, state, hours) in [("feat/cupom", "Worktree na Lixeira, 900 MB", HistoryEntry.State.done, 30.0), ("padaria", "Stack parada, 1,2 GB", .done, 9), ("Revisar banner", "Sessão encerrada, 800 MB", .undone, 2)] {
            var entry = HistoryEntry(title: title, detail: detail, undo: title == "padaria" ? .startStack(containers: ["c1"]) : .none)
            (entry.state, entry.date) = (state, now - hours * 3600)
            try await history.add(entry)
        }
        let calendar = Calendar.current, days = [6, 5, 7, 4, 3, 5, 2, 3, 2, 1, 0, 2, 1]
        let records = days.enumerated().map { index, total in
            let parts = calendar.dateComponents([.year, .month, .day], from: now - Double(days.count - 1 - index) * 86_400)
            return BaselineRecord(day: String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!), worktrees: total / 2, sessions: total - total / 2, stacks: 0)
        }
        try JSONEncoder().encode(records).write(to: data.appendingPathComponent("baseline.json"))
        await s.monitor.readHistory()
        s.panel.offerCode()
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RONDA_PAINEL_CODIGO"]!), end = Date() + seconds
        try Data(s.panel.code!.text.utf8).write(to: file)
        // Quem captura apaga o arquivo quando termina.
        while Date() < end, FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(300)) }
        await s.end()
    }
}
#endif
