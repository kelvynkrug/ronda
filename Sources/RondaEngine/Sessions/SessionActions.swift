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
        let deadline = Date().addingTimeInterval(openingTime)
        while !sessions(ProcessCollector.collect()).contains(where: { $0.sessionId == ticket.sessionId }) {
            guard Date() < deadline else { throw ActionError("o terminal abriu, mas a conversa não apareceu. Veja o que ele mostra") }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Texto digitado num shell interativo, então tudo que entra nele é validado ou vai entre aspas.
    static func resumeCommand(_ ticket: SessionTicket) -> String? {
        guard UUID(uuidString: ticket.sessionId) != nil, ticket.cwd.hasPrefix("/"), !ticket.cwd.contains(where: \.isNewline) else { return nil }
        let folder = (ticket.configDir as NSString).lastPathComponent, resume = "--resume \(ticket.sessionId)"
        guard folder.wholeMatch(of: /\.claude(-[A-Za-z0-9-]+)?/) != nil else { return nil }
        let start = "cd \(quoted(ticket.cwd)) && "
        // Com a variável definida o Claude procura outra credencial, mesmo que ela aponte para a pasta padrão.
        if folder == ".claude" { return start + "claude \(resume)" }
        let shortcut = String(folder.dropFirst())
        // Algumas contas têm opções próprias no atalho do shell, que a variável sozinha não traria.
        return start + "if type \(shortcut) >/dev/null 2>&1; then \(shortcut) \(resume); else CLAUDE_CONFIG_DIR=\(quoted(ticket.configDir)) claude \(resume); fi"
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
        _ = try? await shell.run(path: "/usr/bin/open", ["-a", "Orca"])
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
        guard let result = try? await shell.run(path: "/usr/bin/open", ["-a", "Terminal", file.path]), result.ok else { throw ActionError("o Terminal não abriu") }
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
