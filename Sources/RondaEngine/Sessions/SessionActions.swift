import Darwin
import Foundation

/// O necessário para abrir a conversa de novo.
public struct SessionTicket: Codable, Sendable, Equatable {
    public var sessionId: String
    public var cwd: String
    public var configDir: String
    public var host: String?
}

struct SessionActions: Sendable {
    let shell: Shell
    var configDirs: @Sendable () -> [String] = { SessionCollector.defaultConfigDirs() }
    /// Quanto esperar a conversa aparecer depois de abrir o terminal.
    var openingTime: Double = 25
    /// Pasta dos arquivos `.command` abertos no Terminal.
    var scripts: URL = History.defaultDirectory.appendingPathComponent("retomar")

    /// Abre um app do Mac, com ou sem arquivo. `false` quando ele não abriu.
    var launch: @Sendable (_ app: String, _ file: String?) async -> Bool = { app, file in
        (try? await Shell().run(path: "/usr/bin/open", ["-a", app] + (file.map { [$0] } ?? [])))?.ok == true
    }

    private func sessions(_ processes: [ProcessSample]) -> [AgentSession] {
        SessionCollector.collect(processes: processes, files: SessionCollector.readFiles(configDirs: configDirs())).sessions
    }

    /// Relê a sessão e recusa se ela mudou. `accepted` é o aviso que o usuário leu: se o de agora for outro, pergunta de novo.
    func check(_ shown: AgentSession, accepted: String?) throws -> AgentSession {
        guard let current = sessions(ProcessCollector.collect()).first(where: { $0.pid == shown.pid && $0.startedAt == shown.startedAt }) else {
            throw ActionError("a sessão já foi encerrada")
        }
        if let name = current.backgroundSession { throw ActionError("ela mantém aberta a sessão em segundo plano \(name)") }
        guard current.sessionId == shown.sessionId else { throw ActionError("a sessão mudou de conversa, confira de novo") }
        if let warning = current.closingWarning, warning != accepted { throw ActionError(warning, needsConfirmation: true) }
        return current
    }

    func close(_ session: AgentSession) async throws {
        if session.kind == "bg", let job = session.jobId {
            let result = try? await shell.run(.claude, ["stop", job], environment: Self.account(session.configDir), timeout: 20)
            guard result?.ok == true else { throw ActionError("o claude stop falhou: \(result?.errorText ?? "comando não encontrado")") }
            guard await gone([Target(session)], within: 5) else { throw ActionError("a sessão continua aberta") }
            return
        }
        let processes = ProcessCollector.collect()
        var targets = try Self.targets(of: session.pid, in: processes, sessionPids: Set(sessions(processes).map(\.pid))).map(Target.init)
        let root = [Target(session)]
        // Primeiro só a sessão: ela grava a conversa e fecha os próprios filhos.
        send(SIGTERM, to: root)
        _ = await gone(root, within: 5)
        // O encerramento pode ter aberto processos novos, como hooks, debaixo dos que ainda vivem.
        let later = ProcessCollector.collect(), others = Set(sessions(later).map(\.pid))
        for target in targets where target.isAlive {
            let known = Set(targets.map(\.pid))
            targets += try Self.targets(of: target.pid, in: later, sessionPids: others).filter { !known.contains($0.pid) }.map(Target.init)
        }
        send(SIGTERM, to: targets)
        if await gone(targets, within: 2) { return }
        send(SIGKILL, to: targets)
        guard await gone(targets, within: 2) else { throw ActionError("alguns processos não encerraram") }
    }

    /// Processos que saem com a sessão. Ficam de fora outras sessões, o que as sustenta e o `claude daemon`, que atende
    /// todas as sessões em segundo plano mesmo sendo filho de uma sessão comum.
    static func targets(of root: Int32, in processes: [ProcessSample], sessionPids: Set<Int32>, own: Int32 = getpid()) throws -> [ProcessSample] {
        let tree = ProcessTree(processes)
        let others = sessionPids.subtracting([root]).union(processes.filter(SessionCollector.isDaemon).map(\.pid)).union([own])
        let supporting = Set(others.flatMap { tree.ancestors(of: $0).map(\.pid) })
        guard !tree.ancestors(of: own).contains(where: { $0.pid == root }) else { throw ActionError("a Ronda foi aberta por esta sessão") }
        return tree.subtree(of: root, excluding: others).filter { $0.pid == root || !supporting.contains($0.pid) }
    }

    // MARK: retomar

    func resume(_ ticket: SessionTicket) async throws {
        guard let command = Self.resumeCommand(ticket) else { throw ActionError("dados da sessão inválidos") }
        guard FileManager.default.fileExists(atPath: ticket.cwd) else { throw ActionError("a pasta da sessão não está no lugar. Se era de uma worktree, restaure ela primeiro") }
        guard !sessions(ProcessCollector.collect()).contains(where: { $0.sessionId == ticket.sessionId }) else { throw ActionError("a conversa já está aberta") }
        let script = scripts.appendingPathComponent(ticket.sessionId + ".command")
        defer { try? FileManager.default.removeItem(at: script) }
        let isInOrca = ticket.host == nil || ticket.host == "Orca"
        if !(isInOrca ? await openInOrca(command, cwd: ticket.cwd) : false) { try await openInTerminal(command, script) }
        // O terminal abrir não garante a conversa: a volta só vale quando a sessão aparece.
        guard await appeared(ticket.sessionId) else { throw ActionError("o terminal abriu, mas a conversa não apareceu. Veja o que ele mostra") }
    }

    private func appeared(_ sessionId: String) async -> Bool {
        let deadline = Date().addingTimeInterval(openingTime)
        while !sessions(ProcessCollector.collect()).contains(where: { $0.sessionId == sessionId }) {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return true
    }

    // MARK: abrir

    /// Sessões abertas na pasta ou abaixo dela.
    func open(in folder: String) -> [AgentSession] {
        sessions(ProcessCollector.collect()).filter { session in [session.cwd, session.projectDirectory].contains { $0.map { PathMatch.contains(folder, $0) } == true } }
    }

    /// Abre uma conversa em modo de plano com o pedido, no Orca ou no Terminal. Devolve o que dizer ao usuário.
    func start(_ request: String, in cwd: String, account: ClaudeAccount) async throws -> String {
        let id = UUID().uuidString.lowercased(), manager = FileManager.default, file = scripts.appendingPathComponent(id + ".md"), script = scripts.appendingPathComponent(id + ".command")
        // O texto vem de um arquivo para o shell não interpretar nada dele. O Claude o recebe como um argumento só.
        guard let command = Self.command("--permission-mode plan --session-id \(id) \"$(cat \(Self.quoted(file.path)))\"", in: cwd, configDir: account.configDir) else { throw ActionError("não dá para abrir uma sessão nesta pasta") }
        do {
            try manager.createDirectory(at: scripts, withIntermediateDirectories: true)
            removeOldFiles()
            try Data(request.utf8).write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { throw ActionError("não foi possível preparar o pedido") }
        let isInOrca = await openInOrca(command, cwd: cwd)
        if !isInOrca { try await openInTerminal(command, script) }
        let place = isInOrca ? "no Orca" : "no Terminal"
        // Na primeira vez numa pasta o Claude pergunta se pode confiar nela, e a conversa só começa depois.
        return await appeared(id) ? "Sessão aberta \(place), em modo de plano. Siga por lá" : "Abri \(place), mas a conversa ainda não começou. Veja o que ele pede"
    }

    /// O pedido é lido quando o terminal abre, sem hora certa. Por isso só sai depois de um dia.
    func removeOldFiles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where ((try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()) < Date().addingTimeInterval(-86400) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func openTerminal(in cwd: String) async throws {
        if let workspace = await OrcaWorkspaces.containing(cwd, shell: shell),
           // O Orca abre na raiz do espaço, que pode ser o projeto em volta desta pasta.
           case let move = PathMatch.canonical(workspace) == PathMatch.canonical(cwd) ? [] : ["--command", "cd " + Self.quoted(cwd)],
           let result = try? await shell.run(.orca, ["terminal", "create", "--worktree", "path:" + workspace] + move + ["--focus", "--json"], timeout: 20), result.ok {
            _ = await launch("Orca", nil)
            return
        }
        guard await launch("Terminal", cwd) else { throw ActionError("o Terminal não abriu") }
    }

    /// Texto digitado num shell interativo, então tudo que entra nele é validado ou vai entre aspas.
    static func resumeCommand(_ ticket: SessionTicket) -> String? {
        guard UUID(uuidString: ticket.sessionId) != nil else { return nil }
        return command("--resume \(ticket.sessionId)", in: ticket.cwd, configDir: ticket.configDir)
    }

    private static func command(_ options: String, in cwd: String, configDir: String) -> String? {
        guard cwd.hasPrefix("/"), !cwd.contains(where: \.isNewline) else { return nil }
        let folder = (configDir as NSString).lastPathComponent
        guard folder.wholeMatch(of: /\.claude(-[A-Za-z0-9-]+)?/) != nil else { return nil }
        let start = "cd \(quoted(cwd)) && "
        // Com a variável definida o Claude procura outra credencial, mesmo que ela aponte para a pasta padrão.
        // O terminal pode ter herdado a de outra conta.
        if folder == ".claude" { return start + "unset CLAUDE_CONFIG_DIR && claude \(options)" }
        let shortcut = String(folder.dropFirst())
        // Algumas contas têm opções próprias no atalho do shell, que a variável sozinha não traria.
        return start + "if type \(shortcut) >/dev/null 2>&1; then \(shortcut) \(options); else CLAUDE_CONFIG_DIR=\(quoted(configDir)) claude \(options); fi"
    }

    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func account(_ configDir: String?) -> [String: String] {
        guard let configDir, (configDir as NSString).lastPathComponent != ".claude" else { return [:] }
        return ["CLAUDE_CONFIG_DIR": configDir]
    }

    private func openInOrca(_ command: String, cwd: String) async -> Bool {
        guard let workspace = await OrcaWorkspaces.containing(cwd, shell: shell),
              let result = try? await shell.run(.orca, ["terminal", "create", "--worktree", "path:" + workspace, "--command", command, "--focus", "--json"], timeout: 20),
              result.ok else { return false }
        _ = await launch("Orca", nil)
        return true
    }

    private func openInTerminal(_ command: String, _ file: URL) async throws {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: scripts, withIntermediateDirectories: true)
            // `-i` carrega os atalhos de conta do usuário.
            try Data("#!/bin/zsh\nexec /bin/zsh -ilc \(Self.quoted(command))\n".utf8).write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch { throw ActionError("não foi possível preparar o Terminal") }
        guard await launch("Terminal", file.path) else { throw ActionError("o Terminal não abriu") }
    }

    // MARK: sinais

    /// Pid mais início: um pid sozinho pode já ser de outro processo.
    private struct Target: Sendable {
        var pid: Int32, startedAt: Date
        init(_ process: ProcessSample) { pid = process.pid; startedAt = process.startedAt }
        init(_ session: AgentSession) { pid = session.pid; startedAt = session.startedAt }
        var isAlive: Bool { ProcessCollector.startDate(of: pid) == startedAt }
    }

    private func send(_ signal: Int32, to targets: [Target]) {
        for target in targets where target.isAlive { kill(target.pid, signal) }
    }

    private func gone(_ targets: [Target], within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while targets.contains(where: \.isAlive) {
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}

/// Espaços que o Orca conhece, pelo próprio Orca.
enum OrcaWorkspaces {
    /// `nil` quando o Orca não está instalado ou não respondeu.
    static func paths(shell: Shell) async -> [String]? {
        struct Reply: Decodable {
            struct Result: Decodable { var worktrees: [Item] }
            struct Item: Decodable { var path: String }
            var result: Result
        }
        guard let reply = try? await shell.run(.orca, ["worktree", "list", "--limit", "500", "--json"], timeout: 10), reply.ok else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: reply.stdout))?.result.worktrees.map(\.path)
    }

    /// O mais específico entre os que contêm a pasta.
    static func containing(_ path: String, shell: Shell) async -> String? {
        await (paths(shell: shell) ?? []).filter { PathMatch.contains($0, path) }.max { $0.count < $1.count }
    }
}

extension AgentSession {
    /// O que o usuário precisa saber antes de encerrar. `nil` quando não há risco.
    var closingRisk: String? {
        let doing: String? = switch status {
        case "busy": "Está trabalhando agora"
        case "shell": "Tem um comando rodando"
        case "waiting": "Está esperando você"
        default: openCommands > 0 ? "Deixou " + Format.count(openCommands, "comando aberto", "comandos abertos") : nil
        }
        let warnings = [doing, isResumable ? nil : "A conversa não pode ser retomada pela Ronda"].compactMap(\.self)
        return warnings.isEmpty ? nil : warnings.joined(separator: ". ")
    }

    var closingWarning: String? { closingRisk.map { $0 + (isResumable ? ". Hibernar mesmo assim?" : ". Encerrar mesmo assim?") } }
}
