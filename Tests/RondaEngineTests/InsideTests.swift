import Foundation
import Testing
@testable import RondaEngine

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let chrome = "/Applications/Google Chrome.app"

private func process(_ pid: Int32, _ path: String, _ parent: Int32 = 1, _ args: [String] = [], memory: UInt64 = 200 << 20) -> ProcessSample {
    ProcessSample(pid: pid, parent: parent, path: path, arguments: [path] + args, cwd: nil, startedAt: start.addingTimeInterval(Double(pid)), memoryBytes: memory)
}

private func session(_ pid: Int32, name: String = "Refatorar login") -> AgentSession {
    AgentSession(pid: pid, agent: .claude, cwd: nil, startedAt: start.addingTimeInterval(Double(pid)), memoryBytes: 1, processCount: 1, name: name)
}

private func interior(_ processes: [ProcessSample], sessions: [AgentSession] = [], windowed: [Int32] = [], parent: (Int32) -> Int32? = { _ in nil }) -> Interior {
    Interior(ProcessTree(processes), sessions: sessions, running: windowed.map { RunningApp(pid: $0, name: "App", path: chrome, bundleId: nil, isRegular: true) }, own: 9999, parent: parent)
}

private func app(_ pid: Int32, _ path: String = chrome, _ bundle: String = "com.google.Chrome") -> MachineApp {
    MachineApp(pid: pid, name: "Google Chrome", path: path, bundleId: bundle, startedAt: start.addingTimeInterval(Double(pid)), memoryBytes: 1, processCount: 1, canQuit: true)
}

@Suite struct InteriorTests {
    // Programas que existem em todo Mac: sem arquivo no disco, o item não pode ser encerrado.
    private let node = "/bin/ls", main = chrome + "/Contents/MacOS/Google Chrome", helper = chrome + "/Contents/Frameworks/Helper"

    private func end(_ item: ProcessItem?) -> Bool { item?.question != nil }

    @Test func browserSplitsPagesFromPiecesAndHeadlessCopies() throws {
        let list = [
            process(10, main), process(11, helper, 10, ["--type=renderer"]), process(12, helper, 10, ["--type=renderer", "--extension-process"]),
            process(13, helper, 10, ["--type=gpu-process"]), process(14, helper, 10, ["--type=utility", "--utility-sub-type=network.mojom.NetworkService"]),
            process(20, main, 1, ["--headless=new", "--user-data-dir=/tmp/segredo"]), process(21, helper, 20, ["--type=renderer"]),
        ]
        let items = Dictionary(uniqueKeysWithValues: interior(list, windowed: [10]).items(of: app(10), list.map(\.pid)).map { ($0.pid, $0) })
        #expect(items[10]?.question == nil && items[12]?.question == nil && items[13]?.question == nil)
        #expect(items[11]?.name == "Página 1" && items[12]?.name == "Extensão" && items[14]?.name == "Rede")
        // A cópia sem janela conta inteira, e as páginas dela não se misturam com as do usuário.
        #expect(items[20]?.name == "Google Chrome sem janela" && items[20]?.pids.sorted() == [20, 21])
        #expect(items[21] == nil)
        #expect(!String(describing: items).contains("segredo"))
    }

    @Test func windowedCopyIsNeverTakenForAHeadlessOne() {
        let list = [process(10, main), process(20, main, 1, ["--headless=new"]), process(30, main, 1, ["--user-data-dir=/tmp/x"])]
        let items = interior(list, windowed: [10, 20]).items(of: app(10), list.map(\.pid))
        #expect(items.allSatisfy { !end($0) })
    }

    @Test func electronWindowsAreExplainedNotEnded() throws {
        let editor = "/Applications/Editor.app", list = [process(10, editor + "/Contents/MacOS/Editor"), process(11, editor + "/Contents/Helper", 10, ["--type=renderer"])]
        let items = interior(list).items(of: app(10, editor, "com.editor"), [10, 11])
        #expect(items.count == 2 && items.allSatisfy { !end($0) })
    }

    @Test func whatHoldsASessionOrATerminalCannotBeEnded() throws {
        // 11 sustenta uma sessão. 12 abriu um terminal por um `login` que não vem na leitura.
        let list = [
            process(10, main), process(11, node, 10), process(5, "/opt/claude", 11, []),
            process(12, node, 10), process(14, "/bin/zsh", 13, ["-il"]), process(15, node, 10),
        ]
        let items = Dictionary(uniqueKeysWithValues: interior(list, sessions: [session(5)], parent: { $0 == 13 ? 12 : nil }).items(of: app(10), [10, 11, 12, 14, 15]).map { ($0.pid, $0) })
        #expect(items[11]?.question == nil && items[12]?.question == nil && items[14]?.question == nil)
    }

    @Test func programInATerminalWarnsAboutUnsavedWork() {
        let list = [process(10, main), process(11, "/bin/zsh", 10, ["-il"]), process(12, node, 11), process(13, node, 10)]
        let items = Dictionary(uniqueKeysWithValues: interior(list).items(of: app(10), [10, 11, 12, 13]).map { ($0.pid, $0) })
        #expect(items[12]?.question?.contains("não foi salvo") == true && items[13]?.question?.contains("não foi salvo") == false)
    }

    @Test func agentServerOfAnotherAppStays() {
        let list = [process(10, main), process(11, node, 10), process(12, "/opt/codex", 11, ["app-server"]), process(13, node, 10)]
        let items = Dictionary(uniqueKeysWithValues: interior(list).items(of: app(10), [10, 11, 12, 13]).map { ($0.pid, $0) })
        #expect(items[11]?.name == "Codex" && items[11]?.question == nil && items[13]?.question != nil)
    }

    @Test func headlessBrowserIsNamedInsideAnyApp() {
        let host = "/Applications/Orca.app", list = [process(10, host + "/Contents/MacOS/Orca"), process(20, main, 1, ["--headless=new"]), process(21, helper, 20, ["--type=renderer"])]
        let item = interior(list).items(of: app(10, host, "com.orca"), [10, 20, 21]).first { $0.pid == 20 }
        #expect(item?.name == "Google Chrome sem janela" && item?.isSeparate == true && item?.pids.sorted() == [20, 21])
    }

    @Test func sessionToolsCommandsAndTheAgentItself() throws {
        let tool = "/usr/bin/true", list = [
            process(5, "/opt/node/bin/node", 1, []), process(6, "/opt/codex", 5, []), process(7, tool, 6, ["--token=abc123"]),
            process(8, "/bin/zsh", 6, ["-c", "PASSWORD=abc123 ls"]), process(9, tool, 8), process(20, "/opt/claude", 6, ["daemon"]), process(21, "/opt/claude", 20),
        ]
        let items = Dictionary(uniqueKeysWithValues: interior(list, sessions: [session(5), session(21, name: "Outra")]).items(of: session(5)).map { ($0.pid, $0) })
        // O lançador e o binário são o agente. As ferramentas estão debaixo do segundo.
        #expect(items[5]?.question == nil && items[5]?.pids.sorted() == [5, 6, 20] && items[6] == nil && items[20] == nil && items[21] == nil)
        #expect(items[7]?.question?.contains("Refatorar login") == true)
        #expect(items[8]?.pids.sorted() == [8, 9] && items[8]?.question != nil)
        #expect(!String(describing: items).contains("abc123"))
    }

    @Test func toolThatHoldsAnotherSessionStays() {
        let list = [process(5, "/opt/claude"), process(7, "/usr/bin/true", 5), process(8, "/opt/claude", 7)]
        #expect(interior(list, sessions: [session(5), session(8)]).items(of: session(5)).first { $0.pid == 7 }?.question == nil)
    }

    @Test func missingProgramShowsNoArguments() {
        let gone = process(7, "minha-ferramenta --token=abc123", 5), list = [process(5, "/opt/claude"), gone]
        let item = interior(list, sessions: [session(5)]).items(of: session(5)).first { $0.pid == 7 }
        #expect(item?.name == "minha-ferramenta" && item?.path == "" && item?.question == nil)
    }
}

@Suite struct OpenRowTests {
    private func snapshot(_ items: [ProcessItem]? = nil) -> Snapshot {
        var open = session(5)
        open.memoryBytes = 500 << 20
        let stack = DockerStack(name: "loja", path: nil, containers: [
            DockerContainer(id: "a1", name: "loja-db-1", startedAt: start, memoryBytes: 300, cpuPercent: 1), DockerContainer(id: "b2", name: "loja-web-1", startedAt: start, memoryBytes: 100, cpuPercent: 1),
        ])
        let project = Project(name: "loja", path: "/p/loja", sessions: [open], stacks: [stack], worktrees: [])
        var result = Snapshot(
            generatedAt: start, memory: SystemMemory(totalBytes: 1, usedBytes: 1, swapUsedBytes: 0, pressure: .normal), projects: [project],
            repeatedCommands: [RepeatedCommand(name: "exa", copies: 2, memoryBytes: 10, sessionPids: [5, 6], pids: [7])], orphans: [], warnings: []
        )
        result.inside[Board.rowId(open)] = items ?? [item(7, "exa"), item(8, "vitest")]
        return result
    }

    private func item(_ pid: Int32, _ name: String) -> ProcessItem {
        ProcessItem(pid: pid, startedAt: start, path: "/bin/ls", name: name, note: "ferramenta da sessão", memoryBytes: UInt64(pid), pids: [pid], owner: Board.rowId(session(5)), root: 5, fate: .ends("Encerrar?"))
    }

    private func rows(_ board: Board) -> [Board.Row] { board.groups.flatMap { $0.rows + $0.quiet } }

    @Test func partsComeOnlyWithTheRowOpen() throws {
        let data = snapshot(), id = Board.rowId(session(5))
        let closed = try #require(rows(Board(data)).first { $0.id == id }), open = try #require(rows(Board(data, open: [id])).first { $0.id == id })
        #expect(closed.opens && closed.parts.isEmpty)
        #expect(open.parts.map(\.title) == ["exa", "vitest"] && open.parts.allSatisfy { $0.action?.confirmation == "Encerrar?" })
    }

    @Test func stackOpensInContainers() throws {
        let row = try #require(rows(Board(snapshot(), open: ["stack|loja"])).first { $0.id == "stack|loja" })
        #expect(row.parts.map(\.title) == ["db", "web"])
        #expect(row.parts[0].action?.confirmation?.contains("podem depender dele") == true)
    }

    @Test func repeatedToolShowsWhoseCopyItIs() throws {
        let board = Board(snapshot(), open: ["exa#"]), row = try #require(board.repeated.first)
        #expect(row.parts.map(\.title) == ["Refatorar login"])
    }

    @Test func repeatedServerEndsEveryCopyAtOnce() throws {
        let data = snapshot(), row = try #require(Board(data).repeated.first)
        #expect(row.action?.title == "Encerrar" && row.action?.confirmation?.contains("sem exa até reabrir a sessão") == true)
        #expect(data.target(of: row) == .copies("exa", [item(7, "exa")]))
        // Sem cópia que dê para encerrar, a linha explica.
        var piece = item(7, "exa")
        piece.fate = .stays("parte do agente")
        let fixed = snapshot([piece])
        guard case .explain? = Board(fixed).repeated.first?.action?.effect else { Issue.record("deveria explicar"); return }
        #expect(fixed.target(of: row) == nil)
    }

    @Test func itemInActionStaysAfterItIsGone() throws {
        let id = Board.rowId(session(5)), first = Board(snapshot(), open: [id]), gone = item(7, "exa").id
        let next = Board(snapshot([item(8, "vitest")]), holding: [gone], open: [id], previous: first)
        #expect(rows(next).first { $0.id == id }?.parts.map(\.title) == ["exa", "vitest"])
        let after = Board(snapshot([item(8, "vitest")]), open: [id], previous: next)
        #expect(rows(after).first { $0.id == id }?.parts.map(\.title) == ["vitest"])
    }

    @Test func copyInActionStaysWhenTheCommandIsNoLongerRepeated() throws {
        let first = Board(snapshot(), open: ["exa#"]), gone = item(7, "exa").id
        var after = snapshot([item(8, "vitest")])
        after.repeatedCommands = []
        #expect(Board(after, holding: [gone], open: ["exa#"], previous: first).repeated.first?.parts.map(\.id) == [gone])
        #expect(Board(after, open: ["exa#"], previous: first).repeated.isEmpty)
    }

    @Test func nothingInsideReachesTheAIOrTheJSON() throws {
        let data = snapshot([item(7, "segredo-interno"), item(8, "outro")])
        var names = OpaqueNames()
        #expect(!Brief(data, names: &names).json.contains("segredo-interno"))
        #expect(!String(decoding: try JSONEncoder().encode(data), as: UTF8.self).contains("segredo-interno"))
        #expect(Board.catalog(data).allSatisfy { $0.row.parts.isEmpty })
    }

    @Test func targetsAreFoundByRow() {
        let data = snapshot(), tool = item(7, "exa")
        #expect(data.target(of: Board.row(tool, start)) == .process(tool))
        let stack = data.projects[0].stacks[0]
        #expect(data.target(of: Board.row(stack.containers[0], in: stack, start, 8)) == .container(stack.containers[0], stack))
    }
}

@Suite struct ProcessActionTests {
    /// Um pai e dois filhos de verdade, só deste teste.
    private func family() throws -> (parent: Process, children: [Int32]) {
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        parent.arguments = ["-e", "for (1..2) { if (!fork) { exec '/bin/sleep', '60' } } sleep 60"]
        try parent.run()
        for _ in 0..<50 {
            let children = ProcessCollector.collect().filter { $0.parent == parent.processIdentifier && $0.path == "/bin/sleep" }.map(\.pid)
            if children.count == 2 { return (parent, children) }
            usleep(50_000)
        }
        throw ActionError("os filhos não abriram")
    }

    private func item(_ pid: Int32, root: Int32) throws -> ProcessItem {
        let list = ProcessCollector.collect()
        return try #require(Interior(ProcessTree(list), sessions: [], running: []).items(ofOrphan: root, owner: Board.orphanPrefix + "\(root)").first { $0.pid == pid })
    }

    @Test func endsOneChildAndLeavesTheRest() async throws {
        let (parent, children) = try family()
        defer { parent.terminate(); children.forEach { kill($0, SIGKILL) } }
        let actions = ProcessActions(sessions: { _ in SessionCollector.Result(sessions: [], repeated: [], ownedPids: []) }, restartWindow: 0), shown = try item(children[0], root: parent.processIdentifier)
        #expect(throws: ActionError.self) { try actions.check(shown, accepted: nil) }
        try await actions.end(try actions.check(shown, accepted: shown.question))
        #expect(ProcessCollector.startDate(of: children[0]) == nil)
        #expect(ProcessCollector.startDate(of: children[1]) != nil && parent.isRunning)
    }

    /// Uma cópia que já saiu não impede as outras, e o retorno diz quantas foram.
    @Test func copiesEndEvenWhenOneIsGone() async throws {
        let (parent, children) = try family()
        defer { parent.terminate(); children.forEach { kill($0, SIGKILL) } }
        let live = try item(children[0], root: parent.processIdentifier)
        var gone = try item(children[1], root: parent.processIdentifier)
        gone.startedAt = .distantPast
        let actions = ProcessActions(sessions: { _ in SessionCollector.Result(sessions: [], repeated: [], ownedPids: []) }, restartWindow: 0)
        await #expect(throws: ActionError("1 de 2 encerradas: já foi encerrado")) { try await actions.end([gone, live]) { _ in } }
        #expect(ProcessCollector.startDate(of: children[0]) == nil && ProcessCollector.startDate(of: children[1]) != nil)
        await #expect(throws: NothingChanged(message: "já foi encerrado")) { try await actions.end([gone]) { _ in } }
    }

    /// Quem recebeu o sinal e não saiu fica no histórico como falha, e não como se nada tivesse sido feito.
    @Test func copyThatIgnoresTheSignalIsAFailure() async throws {
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        parent.arguments = ["-e", "$SIG{TERM} = 'IGNORE'; if (!fork) { exec '/bin/sleep', '60' } sleep 60"]
        try parent.run()
        var child: Int32?
        for _ in 0..<50 where child == nil {
            child = ProcessCollector.collect().first { $0.parent == parent.processIdentifier && $0.path == "/bin/sleep" }?.pid
            usleep(50_000)
        }
        let pid = try #require(child)
        defer { kill(pid, SIGKILL); kill(parent.processIdentifier, SIGKILL) }
        let actions = ProcessActions(sessions: { _ in SessionCollector.Result(sessions: [], repeated: [], ownedPids: []) }, patience: 0.5, restartWindow: 0)
        let shown = try item(pid, root: parent.processIdentifier)
        await #expect(throws: ActionError("0 de 1 encerradas: ele ainda não saiu, mas recebeu o pedido e pode sair daqui a pouco")) { try await actions.end([shown]) { _ in } }
    }

    /// Um pid da conferência que já não é filho dele pode ser de qualquer um.
    @Test func strangerInTheListIsLeftAlone() async throws {
        let (parent, children) = try family(), stranger = Process()
        defer { parent.terminate(); stranger.terminate(); children.forEach { kill($0, SIGKILL) } }
        stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stranger.arguments = ["60"]
        try stranger.run()
        var shown = try item(children[0], root: parent.processIdentifier)
        shown.pids.append(stranger.processIdentifier)
        try await ProcessActions(restartWindow: 0).end(shown)
        #expect(ProcessCollector.startDate(of: children[0]) == nil && stranger.isRunning)
    }

    @Test func reusedPidIsRefused() throws {
        let (parent, children) = try family()
        defer { parent.terminate(); children.forEach { kill($0, SIGKILL) } }
        let actions = ProcessActions(sessions: { _ in SessionCollector.Result(sessions: [], repeated: [], ownedPids: []) })
        var shown = try item(children[0], root: parent.processIdentifier)
        shown.startedAt -= 30
        #expect(throws: ActionError("já foi encerrado")) { try actions.check(shown, accepted: shown.question) }
        #expect(ProcessCollector.startDate(of: children[0]) != nil)
    }
}

@Suite struct SessionStoryTests {
    private func file(_ lines: [String]) throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try Data(lines.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    @Test func readsSubjectRequestAndLastReply() throws {
        let path = try file([
            #"{"type":"ai-title","aiTitle":"Título antigo"}"#,
            #"{"type":"user","origin":{"kind":"human"},"gitBranch":"feat/login","message":{"content":"Arrume o **login**"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Pronto,\n\no login funciona."}]}}"#,
            #"{"type":"user","origin":{"kind":"task-notification"},"message":{"content":"aviso interno"}}"#,
            #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#,
            #"{"type":"user","isMeta":true,"message":{"content":"meta"}}"#,
            #"{"type":"user","message":{"content":"<command-name>/model</command-name>"}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"saída"}]}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"ajudante"}]}}"#,
            #"{"type":"ai-title","aiTitle":"Login quebrado"}"#, #"{"type":"custom-title","cust"#,
        ])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(SessionStory.read(path, SessionStory.claude) == SessionStory(subject: "Login quebrado", request: "Arrume o login", reply: "Pronto, o login funciona.", branch: "feat/login"))
    }

    @Test func longConversationIsReadFromTheEnd() throws {
        let filler = #"{"type":"progress","data":""# + String(repeating: "x", count: 1 << 20) + #""}"#
        let path = try file([#"{"type":"last-prompt","lastPrompt":"pedido antigo"}"#, filler, filler, #"{"type":"last-prompt","lastPrompt":"pedido novo"}"#])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(SessionStory.read(path, SessionStory.claude)?.request == "pedido novo")
    }

    @Test func codexSkipsInjectedInstructions() throws {
        func message(_ role: String, _ kind: String, _ text: String) -> String { #"{"type":"response_item","payload":{"type":"message","role":"\#(role)","content":[{"type":"\#(kind)","text":"\#(text)"}]}}"# }
        let path = try file([message("user", "input_text", "Revise o plano"), message("assistant", "output_text", "Revisado"), message("user", "input_text", "<environment_context>x"), message("user", "input_text", "# AGENTS.md instructions")])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(SessionStory.read(path, SessionStory.codex) == SessionStory(request: "Revise o plano", reply: "Revisado"))
    }
}

@Suite struct BrowserTabsTests {
    /// Um `osascript` de mentira, que anota os argumentos e responde com o conteúdo de um arquivo.
    private func browser(_ answers: String...) throws -> (tabs: BrowserTabs, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (index, answer) in answers.enumerated() { try Data(answer.utf8).write(to: root.appendingPathComponent("\(index)")) }
        let script = "#!/bin/sh\ncd '\(root.path)'\nn=$(cat n 2>/dev/null || echo 0)\necho $((n+1)) > n\nif [ -f $n ]; then cat $n; else cat \(answers.count - 1); fi\n"
        let file = root.appendingPathComponent("osascript")
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (BrowserTabs(shell: Shell(), osascript: file.path), root)
    }

    private let one = #"{"tabs":[{"id":"7","title":"Extrato","url":"https://www.banco.com/conta?token=abc123"}],"hidden":2}"#

    @Test func listsTitleAndSiteWithoutTheAddress() async throws {
        let (tabs, root) = try browser(one)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await tabs.list(1) == BrowserListing(tabs: [BrowserTab(id: "7", title: "Extrato", site: "banco.com")], hidden: 2))
    }

    @Test func closesOnlyWhileTheTabIsOnTheSameSite() async throws {
        let empty = #"{"tabs":[],"hidden":0}"#, (tabs, root) = try browser(one, "ok", empty)
        defer { try? FileManager.default.removeItem(at: root) }
        try await tabs.close(BrowserTab(id: "7", title: "Outro título", site: "banco.com"), in: 1)
        let (moved, other) = try browser(one)
        defer { try? FileManager.default.removeItem(at: other) }
        await #expect(throws: ActionError("a aba foi para outro site, confira de novo")) { try await moved.close(BrowserTab(id: "7", title: "Extrato", site: "loja.com"), in: 1) }
    }
}
