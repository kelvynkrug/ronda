import Darwin
import Foundation

/// Um processo dentro de uma linha aberta. Dos argumentos fica só o que o processo é, porque eles podem ter senha.
struct ProcessItem: Sendable, Equatable, Identifiable {
    static let prefix = "processo|"

    var pid: Int32
    var startedAt: Date
    /// Vazio quando o programa já não existe no disco.
    var path: String
    var name: String
    var note: String
    var memoryBytes: UInt64
    var cpuPercent: Double?
    /// Ele e os que saem junto.
    var pids: [Int32]
    /// Linha de que ele faz parte, e o processo principal dela.
    var owner: String
    var root: Int32
    var fate: Fate
    /// Cópia do app aberta à parte, que costuma ser a parte esquecida.
    var isSeparate = false
    /// Página de navegador, que atende a uma ou mais abas.
    var isPage = false

    enum Fate: Sendable, Equatable {
        /// Dá para encerrar, depois desta pergunta.
        case ends(String)
        /// Por que não dá.
        case stays(String)
    }

    var id: String { "\(Self.prefix)\(pid)|\(startedAt.timeIntervalSince1970)" }
    var question: String? { if case .ends(let text) = fate { text } else { nil } }
}

/// Separa cada linha nos processos dela e decide quais podem ser encerrados sozinhos.
struct Interior {
    let tree: ProcessTree
    let sessions: [AgentSession]
    let running: [RunningApp]
    var shares: [Int32: Double] = [:]
    /// Sessões, o serviço das que estão em segundo plano, terminais abertos e a própria Ronda, com tudo o que os sustenta.
    private let supporting: Set<Int32>

    /// Navegadores em que uma página que cai só mostra erro e volta ao recarregar.
    static let browsers = BrowserTabs.supported.union(["company.thebrowser.Browser", "com.apple.Safari"])
    private static let kept = "Sustenta uma sessão ou um terminal aberto. Feche o que está nele primeiro"

    init(_ tree: ProcessTree, sessions: [AgentSession], running: [RunningApp], shares: [Int32: Double] = [:], own: Int32 = getpid(), parent: (Int32) -> Int32? = ProcessCollector.parent) {
        (self.tree, self.sessions, self.running, self.shares) = (tree, sessions, running, shares)
        var supporting = Set<Int32>()
        for start in sessions.map(\.pid) + tree.byPid.values.filter({ SessionCollector.isDaemon($0) || ProcessTree.isPrompt($0) }).map(\.pid) + [own] {
            var pid = start
            // O `login` do terminal é do sistema e não vem na leitura, mas o que o abriu continua do outro lado.
            while pid > 1, supporting.insert(pid).inserted, let next = tree.byPid[pid]?.parent ?? parent(pid) { pid = next }
        }
        self.supporting = supporting
    }

    func read(_ apps: AppCollector.Result, orphans: [Orphan]) -> [String: [ProcessItem]] {
        var result: [String: [ProcessItem]] = [:]
        for session in sessions { result[Board.rowId(session)] = items(of: session) }
        for app in apps.apps { result[Board.rowId(app)] = items(of: app, apps.members[app.path] ?? []) }
        for item in apps.background.items { result[Board.rowId(item)] = item.kind == .program ? items(of: item) : items(ofSimulator: item) }
        for orphan in orphans { result[Board.rowId(orphan)] = items(ofOrphan: orphan.pid, owner: Board.rowId(orphan)) }
        // Com um processo só, a linha já diz tudo.
        return result.filter { !$0.value.isEmpty }.mapValues { $0.sorted { ($0.isSeparate ? 1 : 0, $0.memoryBytes, $1.pid) > ($1.isSeparate ? 1 : 0, $1.memoryBytes, $0.pid) } }
    }

    // MARK: sessão

    func items(of session: AgentSession) -> [ProcessItem] {
        guard let root = tree.byPid[session.pid] else { return [] }
        let owner = Board.rowId(session), name = session.displayName
        func item(_ p: ProcessSample, _ title: String, _ note: String, _ fate: ProcessItem.Fate, alone: Bool = false) -> ProcessItem {
            make(p, title, note, fate, alone: alone, owner: owner, root: root.pid)
        }
        // O agente é o processo da sessão mais as peças que ele abre de si mesmo, como o binário que o lançador chama.
        var agent = [root], items: [ProcessItem] = []
        var pending = tree.children(of: root.pid)
        while let p = pending.popLast() {
            // Outra sessão tem a própria linha.
            if sessions.contains(where: { $0.pid == p.pid }) { continue }
            if SessionCollector.agentCommand(of: p) != nil {
                agent.append(p)
                pending += tree.children(of: p.pid)
            } else if ProcessNames.shells.contains(p.invokedName) {
                let program = tree.subtree(of: p.pid).first { !ProcessNames.shells.contains($0.invokedName) }
                items.append(item(p, program.map(Self.name) ?? "Comando", "comando", .ends("O comando para no meio, e o agente recebe isso como falha. Encerrar mesmo assim?")))
            } else if p.invokedName == "caffeinate" {
                items.append(item(p, "caffeinate", "mantém o Mac acordado", .stays("Só mantém o Mac acordado enquanto o agente trabalha, e quase não ocupa memória")))
            } else {
                items.append(item(p, Self.name(p), "ferramenta", .ends("A sessão \(name) pode ficar sem esta ferramenta até ser reaberta. Encerrar mesmo assim?")))
            }
        }
        guard !items.isEmpty else { return [] }
        var own = item(root, Provider(session.agent).title, "a própria sessão", .stays("É a própria sessão. Para encerrar, use o botão da linha dela"), alone: true)
        own.pids = agent.map(\.pid)
        own.memoryBytes = agent.reduce(0) { $0 + $1.memoryBytes }
        own.cpuPercent = own.cpuPercent.map { _ in agent.reduce(0) { $0 + (shares[$1.pid] ?? 0) } }
        return [own] + items
    }

    // MARK: apps

    func items(of app: MachineApp, _ members: [Int32]) -> [ProcessItem] {
        let owner = Board.rowId(app), processes = members.compactMap { tree.byPid[$0] }, bundle = app.path + "/"
        guard processes.count > 1 else { return [] }
        let isBrowser = app.bundleId.map(Self.browsers.contains) == true, windowed = Set(running.filter(\.isRegular).map(\.pid))
        var items: [ProcessItem] = [], covered = Set<Int32>()
        func add(_ p: ProcessSample, _ title: String, _ note: String, _ fate: ProcessItem.Fate, alone: Bool = true) {
            let item = make(p, title, note, fate, alone: alone, owner: owner, root: app.pid)
            covered.formUnion(item.pids)
            items.append(item)
        }
        // Um navegador sem janela, aberto por outro programa, soma na mesma linha e costuma ficar esquecido.
        for p in processes where p.pid != app.pid && !windowed.contains(p.pid) && Self.isHeadless(p) {
            add(p, Self.name(p) + " sem janela", "aberto por outro programa", .ends("Foi aberto sem janela por outro programa, como um teste automático. Se ainda estiver em uso, o que depende dele falha. Encerrar mesmo assim?"), alone: false)
            items[items.count - 1].isSeparate = true
        }
        let inner = processes.filter { $0.path.hasPrefix(bundle) && !covered.contains($0.pid) }
        var pages: [ProcessSample] = []
        for p in inner {
            if p.pid == app.pid {
                add(p, app.name, "processo principal", .stays(app.canQuit ? "É o próprio app. Para fechar, use o Sair da linha dele" : "É o próprio app. " + app.explanation))
            } else if isBrowser, Self.isPage(p) {
                pages.append(p)
            } else {
                let (title, reason) = Self.part(p)
                add(p, title, "peça do app", .stays(reason))
            }
        }
        if app.bundleId == "com.apple.Safari" { pages += processes.filter { ($0.path as NSString).lastPathComponent == "com.apple.WebKit.WebContent" } }
        // A ordem de abertura não muda, então o número de cada página também não.
        for (index, p) in pages.sorted(by: { ($0.startedAt, $0.pid) < ($1.startedAt, $1.pid) }).enumerated() {
            add(p, "Página \(index + 1)", "uma ou mais abas", .ends("As abas deste processo mostram erro até você recarregar, e o que não foi salvo nelas se perde. Encerrar mesmo assim?"))
            items[items.count - 1].isPage = true
        }
        let outer = processes.filter { !$0.path.hasPrefix(bundle) && !covered.contains($0.pid) }, ids = Set(outer.map(\.pid))
        for p in outer where !covered.contains(p.pid) {
            if BackgroundCollector.isTerminal(p) {
                // Um comando que abre o próprio shell conta com o comando.
                if tree.ancestors(of: p.pid).contains(where: { ids.contains($0.pid) && BackgroundCollector.isProgram($0) }) { continue }
                add(p, "Terminal", "aba aberta no app", .stays("É uma aba de terminal. Feche pela janela do app"))
            } else if p.path.hasSuffix("crashpad_handler") {
                add(p, "Relatório de falhas", "peça de outro programa", .stays("Só anota falhas do programa que o abriu, e quase não ocupa memória"))
            } else if BackgroundCollector.isProgram(p) {
                if tree.ancestors(of: p.pid).contains(where: { ids.contains($0.pid) && BackgroundCollector.isProgram($0) }) { continue }
                let agent = agent(in: p), isInTerminal = tree.ancestors(of: p.pid).contains(where: ProcessTree.isPrompt)
                add(p, agent ?? Self.name(p), agent == nil ? "programa" : "agente aberto pelo app", ending(p, isInTerminal ? "Está aberto num terminal, e o que não foi salvo nele se perde. Encerrar mesmo assim?" : "O que depende dele para de funcionar. Encerrar mesmo assim?"), alone: false)
            } else {
                add(p, Self.name(p), "peça do macOS", .stays("É uma peça do macOS que atende a este app"))
            }
        }
        return items.count > 1 ? items : []
    }

    func items(of program: BackgroundItem) -> [ProcessItem] {
        let owner = Board.rowId(program), roots = program.roots.compactMap { tree.byPid[$0.pid] }
        guard program.processCount > 1, let first = roots.first else { return [] }
        if roots.count > 1 {
            return roots.map { make($0, Self.name($0), "uma das cópias", ending($0, "O que depende desta cópia para de funcionar. Encerrar mesmo assim?"), owner: owner, root: $0.pid) }
        }
        return family(of: first, owner: owner)
    }

    /// Quem não tem dono pode ser encerrado inteiro.
    func items(ofOrphan pid: Int32, owner: String) -> [ProcessItem] {
        guard let root = tree.byPid[pid] else { return [] }
        return [make(root, Self.name(root), "o programa inteiro", ending(root, "Nenhum app ou sessão aberta responde por ele, mas algo pode depender dele. Encerrar mesmo assim?"), owner: owner, root: pid)]
            + family(of: root, owner: owner).filter { $0.pid != pid }
    }

    func family(of root: ProcessSample, owner: String) -> [ProcessItem] {
        [make(root, Self.name(root), "processo principal", .stays("É o programa inteiro. Para encerrar, use o botão da linha dele"), alone: true, owner: owner, root: root.pid)]
            + tree.children(of: root.pid).map { make($0, Self.name($0), "aberto por ele", ending($0, "O programa que o abriu pode parar de funcionar direito. Encerrar mesmo assim?"), owner: owner, root: root.pid) }
    }

    // MARK: regras

    /// Agente que não aparece como sessão, como o Codex que o chat de um app mantém aberto.
    private func agent(in p: ProcessSample) -> String? {
        tree.subtree(of: p.pid).lazy.compactMap { SessionCollector.agentCommand(of: $0) }.first.map { Provider($0.0).title }
    }

    private func ending(_ p: ProcessSample, _ question: String) -> ProcessItem.Fate {
        agent(in: p).map { .stays("É um agente \($0) aberto por outro programa, e pode estar trabalhando. Feche a conversa por lá") } ?? .ends(question)
    }

    func make(_ p: ProcessSample, _ name: String, _ note: String, _ fate: ProcessItem.Fate, alone: Bool = false, owner: String, root: Int32) -> ProcessItem {
        let group = alone ? [p] : tree.subtree(of: p.pid, excluding: Set(sessions.map(\.pid))), known = group.compactMap { shares[$0.pid] }
        var fate = fate
        if case .ends = fate, supporting.contains(p.pid) { fate = .stays(Self.kept) }
        if case .ends = fate, BackgroundCollector.path(p).isEmpty { fate = .stays("O programa já não está no disco, então não dá para conferir o que ele é") }
        return ProcessItem(
            pid: p.pid, startedAt: p.startedAt, path: BackgroundCollector.path(p), name: name, note: note, memoryBytes: group.reduce(0) { $0 + $1.memoryBytes },
            cpuPercent: known.isEmpty ? nil : known.reduce(0, +), pids: group.map(\.pid), owner: owner, root: root, fate: fate
        )
    }

    /// Nome curto. Quem não está no disco tem o caminho tirado do título que escreveu, e ali pode haver argumentos.
    static func name(_ p: ProcessSample) -> String {
        let executable = (p.path as NSString).lastPathComponent
        if BackgroundCollector.path(p).isEmpty { return executable.split(separator: " ").first.map(String.init) ?? "Programa" }
        let short = SessionCollector.displayName(of: p)
        return short.isEmpty || short.contains(where: \.isWhitespace) || short.contains("=") ? executable : short
    }

    /// Tipo que o Chromium e o Electron dão a cada processo auxiliar. `nil` no principal.
    private static func kind(_ p: ProcessSample) -> String? { value("--type=", p) }

    private static func value(_ option: String, _ p: ProcessSample) -> String? {
        p.arguments.first { $0.hasPrefix(option) }.map { String($0.dropFirst(option.count)) }
    }

    /// Navegador aberto sem janela por outro programa, em geral um teste automático.
    private static func isHeadless(_ p: ProcessSample) -> Bool {
        kind(p) == nil && p.path.contains(".app/Contents/MacOS/") && p.arguments.contains { $0 == "--headless" || $0.hasPrefix("--headless=") }
    }

    private static func isPage(_ p: ProcessSample) -> Bool {
        kind(p) == "renderer" && !p.arguments.contains("--extension-process") && !p.arguments.contains { $0.hasPrefix("--top-chrome-webui") }
    }

    private static func part(_ p: ProcessSample) -> (title: String, reason: String) {
        let piece = "É uma peça do app. Sem ela, ele deixa de funcionar direito"
        switch kind(p) {
        case "renderer" where p.arguments.contains("--extension-process"): return ("Extensão", "É uma extensão do navegador. Para liberar, desligue-a na página de extensões dele")
        case "renderer" where p.arguments.contains { $0.hasPrefix("--top-chrome-webui") }: return ("Interface do navegador", piece)
        case "renderer": return ("Janela do app", "É uma janela do app. Encerrada por fora, ela ficaria em branco: feche pelo próprio app")
        case "gpu-process": return ("Vídeo e gráficos", "O app o abre de novo na hora, então encerrar não libera memória")
        case "utility":
            let service = value("--utility-sub-type=", p) ?? ""
            let names = ["network": "Rede", "storage": "Armazenamento", "audio": "Áudio", "video_capture": "Câmera"]
            return (names[String(service.prefix { $0 != "." })] ?? "Serviço do app", piece)
        default:
            let name = name(p)
            return (name.contains("crashpad") ? "Relatório de falhas" : name, piece)
        }
    }
}
