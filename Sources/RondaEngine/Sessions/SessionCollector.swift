import Foundation

/// Arquivo `sessions/<pid>.json` do Claude. Não é contrato público: tudo opcional.
public struct SessionFile: Decodable, Sendable {
    var pid: Int32?
    var sessionId: String?
    var cwd: String?
    var name: String?
    var kind: String?
    var status: String?
    var procStart: String?
    var startedAt: Double?
    var updatedAt: Double?
    var jobId: String?
    var configDir: String?
    var hasTranscript = false

    private enum CodingKeys: String, CodingKey {
        case pid, sessionId, cwd, name, kind, status, procStart, startedAt, updatedAt, jobId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // `try?` por campo: mudança de tipo em um deles não derruba os outros.
        pid = try? c.decode(Int32.self, forKey: .pid)
        sessionId = try? c.decode(String.self, forKey: .sessionId)
        cwd = try? c.decode(String.self, forKey: .cwd)
        name = try? c.decode(String.self, forKey: .name)
        kind = try? c.decode(String.self, forKey: .kind)
        status = try? c.decode(String.self, forKey: .status)
        procStart = try? c.decode(String.self, forKey: .procStart)
        startedAt = try? c.decode(Double.self, forKey: .startedAt)
        updatedAt = try? c.decode(Double.self, forKey: .updatedAt)
        jobId = try? c.decode(String.self, forKey: .jobId)
    }

    /// Onde o Claude grava a conversa: a pasta de trabalho com tudo que não é letra ou número trocado por hífen.
    fileprivate var transcript: String? {
        guard let configDir, let cwd, let sessionId else { return nil }
        return "\(configDir)/projects/\(Self.projectFolder(cwd))/\(sessionId).jsonl"
    }

    static func projectFolder(_ cwd: String) -> String {
        String(cwd.utf16.map { unit in
            Character(UnicodeScalar(unit).flatMap { $0.isASCII && $0.properties.isAlphabetic || ("0"..."9").contains($0) ? $0 : nil } ?? "-")
        })
    }

    /// Confere se o arquivo é deste processo, e não de um anterior que usou o mesmo pid.
    func matches(_ process: ProcessSample) -> Bool {
        guard pid == process.pid else { return false }
        let start = process.startedAt.timeIntervalSince1970
        if let procStart {
            let dates = Self.parse(procStart)
            if !dates.isEmpty { return dates.contains { abs($0.timeIntervalSince1970 - start) <= 2 } }
        }
        guard let startedAt else { return false }
        return (-5...60).contains(startedAt / 1000 - start)
    }

    /// Hoje o campo vem em UTC. A leitura no fuso local fica como alternativa se isso mudar.
    private static func parse(_ text: String) -> [Date] {
        let normalized = text.split(separator: " ").joined(separator: " ")
        return [TimeZone(identifier: "UTC"), TimeZone.current].compactMap { zone in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
            return formatter.date(from: normalized)
        }
    }
}

public enum SessionCollector {
    /// Uma pasta por conta: `~/.claude` e `~/.claude-<perfil>`.
    public static func defaultConfigDirs() -> [String] {
        let home = NSHomeDirectory()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names.filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.sorted().map { "\(home)/\($0)" }
    }

    public static func readFiles(configDirs: [String] = defaultConfigDirs()) -> [SessionFile] {
        configDirs.flatMap { dir -> [SessionFile] in
            let folder = dir + "/sessions"
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return names.filter { $0.hasSuffix(".json") }.compactMap { name in
                guard let data = FileManager.default.contents(atPath: folder + "/" + name),
                      var file = try? JSONDecoder().decode(SessionFile.self, from: data) else { return nil }
                file.configDir = dir
                file.hasTranscript = file.transcript.map { FileManager.default.fileExists(atPath: $0) } ?? false
                return file
            }
        }
    }

    public struct Result: Sendable {
        public var sessions: [AgentSession]
        public var repeated: [RepeatedCommand]
        /// Todos os pids que pertencem a alguma sessão.
        public var ownedPids: Set<Int32>
    }

    public static func collect(processes: [ProcessSample], files: [SessionFile], shares: [Int32: Double] = [:], own: Int32? = nil, parent: (Int32) -> Int32? = ProcessCollector.parent, codex: (ProcessSample) -> CodexConversation? = CodexConversation.read) -> Result {
        let tree = ProcessTree(processes)
        var fileByPid: [Int32: SessionFile] = [:]
        for file in files {
            if let pid = file.pid, let process = tree.byPid[pid], file.matches(process) { fileByPid[pid] = file }
        }

        // O arquivo de sessão manda: um processo reserva do Claude vira sessão sem trocar de argumentos.
        // O que a própria Ronda abre, como a pergunta à IA, não é sessão do usuário.
        let ours = Set(own.map { tree.subtree(of: $0).map(\.pid) } ?? [])
        let agents = processes.filter { !ours.contains($0.pid) }.compactMap { p in (agent(of: p) ?? (fileByPid[p.pid] == nil ? nil : .claude)).map { (process: p, agent: $0) } }
        let agentPids = Set(agents.map(\.process.pid))
        // Um agente dentro de outro só vira sessão separada quando tem arquivo próprio (sessões em segundo plano).
        let roots = agents.filter { item in
            fileByPid[item.process.pid] != nil || !tree.ancestors(of: item.process.pid).contains { agentPids.contains($0.pid) }
        }
        let rootPids = Set(roots.map(\.process.pid))

        var owned = Set<Int32>()
        var copies: [[String]: [(session: Int32, process: ProcessSample, bytes: UInt64)]] = [:]
        let sessions = roots.map { item -> AgentSession in
            let process = item.process, file = fileByPid[process.pid]
            let members = tree.subtree(of: process.pid, excluding: rootPids)
            let services = tree.subtree(of: process.pid).filter(isDaemon)
            let dependent = services.lazy.flatMap { tree.subtree(of: $0.pid) }.first { rootPids.contains($0.pid) && $0.pid != process.pid }
            owned.formUnion(members.map(\.pid))
            for child in tree.children(of: process.pid) where !rootPids.contains(child.pid) && isHelper(child) {
                let bytes = tree.subtree(of: child.pid, excluding: rootPids).reduce(0) { $0 + $1.memoryBytes }
                copies[child.arguments, default: []].append((process.pid, child, bytes))
            }
            let conversation = item.agent == .codex && file == nil ? codex(process) : nil
            return AgentSession(
                pid: process.pid, agent: item.agent, cwd: process.cwd ?? file?.cwd, startedAt: process.startedAt,
                memoryBytes: members.reduce(0) { $0 + $1.memoryBytes }, processCount: members.count,
                cpuSeconds: members.reduce(0) { $0 + $1.cpuSeconds },
                cpuPercent: shares[process.pid] == nil ? nil : members.reduce(0) { $0 + (shares[$1.pid] ?? 0) },
                host: host(of: process, in: tree, parent),
                sessionId: file?.sessionId, name: file?.name ?? conversation?.name, kind: file?.kind, status: file?.status ?? conversation.map { $0.isWorking ? "busy" : "idle" },
                lastActivity: file?.updatedAt.map { Date(timeIntervalSince1970: $0 / 1000) } ?? conversation?.lastActivity, configDir: file?.configDir,
                jobId: file?.jobId, isResumable: file?.hasTranscript ?? false, projectDirectory: file?.cwd,
                backgroundSession: dependent.map { fileByPid[$0.pid]?.name ?? "pid \($0.pid)" },
                openCommands: tree.children(of: process.pid).filter { !rootPids.contains($0.pid) && ProcessNames.shells.contains($0.invokedName) }.count
            )
        }

        let repeated = copies.values.compactMap { group -> RepeatedCommand? in
            let pids = Set(group.map(\.session))
            guard pids.count > 1, let first = group.first else { return nil }
            return RepeatedCommand(
                name: displayName(of: first.process), copies: group.count,
                memoryBytes: group.reduce(0) { $0 + $1.bytes }, sessionPids: pids.sorted(), pids: Set(group.map(\.process.pid)), fingerprint: OrphanCollector.fingerprint(of: first.process)
            )
        }
        return Result(
            sessions: sessions.sorted { $0.memoryBytes > $1.memoryBytes },
            repeated: repeated.sorted { ($0.memoryBytes, $1.name) > ($1.memoryBytes, $0.name) },
            ownedPids: owned
        )
    }

    /// Serviço que mantém as sessões em segundo plano de uma conta.
    static func isDaemon(_ process: ProcessSample) -> Bool {
        guard let (agent, arguments) = agentCommand(of: process) else { return false }
        return agent == .claude && arguments.first == "daemon"
    }

    static func agent(of process: ProcessSample) -> AgentSession.Agent? {
        // Ponte da extensão do Chrome: usa o mesmo binário, mas não é sessão.
        if process.arguments.contains(where: { $0.hasPrefix("--chrome-native-host") || $0.hasPrefix("chrome-extension://") }) { return nil }
        guard let (agent, arguments) = agentCommand(of: process), !isServer(agent, arguments) else { return nil }
        return agent
    }

    /// Servidores que usam o mesmo binário. O peso deles continua somado à sessão que os abriu.
    /// Só o subcomando conta, porque o pedido do usuário também vem nos argumentos.
    private static func isServer(_ agent: AgentSession.Agent, _ arguments: [String]) -> Bool {
        if agent == .claude {
            return ["daemon", "mcp", "bg-pty-host", "--bg-pty-host", "bg-spare", "--bg-spare"].contains(arguments.first)
        }
        if agent == .grok { return arguments.first == "mcp" }
        let withValue: Set = ["-c", "--config", "-m", "--model", "-p", "--profile", "-C", "--cd", "-s", "--sandbox", "-a", "--ask-for-approval", "--enable", "--disable"]
        var rest = arguments[...]
        while let option = rest.first, option.hasPrefix("-") { rest = rest.dropFirst(withValue.contains(option) ? 2 : 1) }
        return ["app-server", "mcp-server", "mcp"].contains(rest.first)
    }

    static func agentCommand(of process: ProcessSample) -> (AgentSession.Agent, [String])? {
        let words = process.words
        let name = process.invokedName, executable = (process.path as NSString).lastPathComponent
        if name == "claude" || process.path.contains("/claude/versions/") { return (.claude, Array(words.dropFirst())) }
        if name == "codex" || executable == "codex" { return (.codex, Array(words.dropFirst())) }
        if name == "grok" || process.path.contains("/.grok/") { return (.grok, Array(words.dropFirst())) }
        if name == "node", words.count > 1 {
            switch (words[1] as NSString).lastPathComponent {
            case "claude": return (.claude, Array(words.dropFirst(2)))
            case "codex": return (.codex, Array(words.dropFirst(2)))
            default: break
            }
        }
        return nil
    }

    /// Servidores auxiliares (MCPs) abertos pela sessão. Shells são comandos do agente, não servidores.
    private static func isHelper(_ process: ProcessSample) -> Bool {
        !process.arguments.isEmpty && !ProcessNames.shells.contains(process.invokedName) && process.invokedName != "caffeinate"
    }

    private static func host(of process: ProcessSample, in tree: ProcessTree, _ parent: (Int32) -> Int32?) -> String? {
        var ancestors = tree.ancestors(of: process.pid)
        // O `login` do terminal é do sistema, então não vem na leitura e corta a linha. O pai dele continua do outro lado.
        if let cut = (ancestors.last ?? process).parent as Int32?, cut > 1, let above = parent(cut), let next = tree.byPid[above] {
            ancestors += [next] + tree.ancestors(of: above)
        }
        // Um servidor de terminal pode ter perdido o pai. Aí quem responde pelo shell ainda aponta para o app.
        for ancestor in ancestors + ancestors.compactMap({ tree.byPid[AppCollector.responsible($0.pid)] }) {
            if (ancestor.path as NSString).lastPathComponent.hasPrefix("orca") { return "Orca" }
            // O próprio Claude vem num pacote `.app`, mas não hospeda ninguém.
            guard let bundle = AppCollector.bundlePath(ancestor.path), !bundle.contains("/claude/versions/") else { continue }
            let name = AppCollector.name(of: bundle)
            return name.hasPrefix("Orca") ? "Orca" : name
        }
        return nil
    }

    /// Nome curto, sem os argumentos, que podem carregar segredos.
    static func displayName(of process: ProcessSample) -> String {
        let words = process.words
        guard let first = words.first else { return (process.path as NSString).lastPathComponent }
        // Com o título inteiro numa palavra só, os argumentos vêm grudados no caminho.
        let program = words.count == 1 ? first.range(of: " -").map { String(first[..<$0.lowerBound]) } ?? first : first
        let name = (program as NSString).lastPathComponent
        if ["npm", "npx", "bunx", "uvx"].contains(name) {
            guard let package = target(of: name, words.dropFirst()),
                  !package.contains(":") else { return name }
            return package.dropFirst().firstIndex(of: "@").map { String(package[..<$0]) } ?? package
        }
        guard ProcessNames.isInterpreter(name) else { return name }
        if name.lowercased().hasPrefix("python"), let module = words.firstIndex(of: "-m"), module + 1 < words.count,
           words[1..<module].allSatisfy(flags.contains) { return words[module + 1] }
        guard let script = target(of: name, words.dropFirst()),
              !script.contains(":"), script.hasPrefix("/") || !(script as NSString).pathExtension.isEmpty else { return name }
        let generic: Set = ["index", "main", "cli", "server", "app", "src", "dist", "bin", "build", "lib", "mcp"]
        for part in (script as NSString).pathComponents.reversed() where part != "/" {
            let stem = (part as NSString).deletingPathExtension
            if !generic.contains(stem) { return stem }
        }
        return name
    }

    private static let flags: Set = [
        "-y", "--yes", "-u", "-jar", "--no-warnings", "--enable-source-maps", "--watch", "--hot", "--inspect",
    ]

    /// Script ou pacote que o comando executa. Uma opção desconhecida pode trazer código ou senha na palavra
    /// seguinte, então qualquer uma fora das listas devolve `nil` e só o nome do programa aparece.
    private static func target(of program: String, _ words: ArraySlice<String>) -> String? {
        let nodeFiles: Set = ["-r", "--require", "--import", "--loader", "--experimental-loader"]
        var rest = words
        while let word = rest.first {
            if word == "run" || (word == "exec" && program == "npm") || flags.contains(word) || word.hasPrefix("--allow-") {
                rest = rest.dropFirst()
            } else if program == "node", nodeFiles.contains(word) {
                rest = rest.dropFirst(2)
            } else if word.hasPrefix("--"), word.contains("="), !word.hasPrefix("--eval="), !word.hasPrefix("--print=") {
                rest = rest.dropFirst()
            } else {
                return word.hasPrefix("-") ? nil : word
            }
        }
        return nil
    }
}
