import AppKit

/// Pede ao app para sair, como o ⌘Q. Nunca força: o app pode perguntar se é para salvar, ou recusar.
struct AppActions: Sendable {
    let shell: Shell
    var askToQuit: @Sendable (Int32) -> Bool = { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false }
    /// Quanto esperar o app sair antes de dizer que ele continua aberto.
    var patience: Double = 15

    var sessions: @Sendable () -> [AgentSession] = {
        SessionCollector.collect(processes: ProcessCollector.collect(), files: SessionCollector.readFiles()).sessions
    }

    /// Com `restarting`, a pergunta é a de reiniciar o Docker, e não a de encerrar.
    func check(_ shown: MachineApp, accepted: String?, restarting: Bool = false) async throws -> MachineApp {
        guard shown.canQuit else { throw ActionError("este não é um app que se possa fechar por aqui") }
        guard ProcessCollector.startDate(of: shown.pid) == shown.startedAt else { throw ActionError("o app já foi fechado") }
        var current = shown
        if shown.isDocker {
            // Com outro contexto ativo, os containers lidos seriam os de outra máquina, e o Docker encerrado seria o deste Mac.
            guard let info = try? await shell.run(.docker, ["info", "--format", "{{.OperatingSystem}}"], timeout: 8), info.ok else { throw ActionError("o Docker não respondeu") }
            let context = try? await shell.run(.docker, ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"], timeout: 8)
            guard info.trimmed == "Docker Desktop", context?.ok == true, context?.trimmed.hasPrefix("unix://") == true else { throw ActionError("o comando docker está apontado para outra máquina, e não para o Docker deste Mac") }
            // O que para junto pode ter mudado desde a pergunta.
            guard let inventory = await DockerCollector.inventory(shell: shell) else { throw ActionError("o Docker não respondeu") }
            guard let known = shown.holding(inventory.stacks(usage: [:]).flatMap(\.containers)) else { throw ActionError("o Docker não deu os detalhes de todos os containers, tente de novo") }
            current = known
        } else {
            current.hostedSessions = sessions().filter { $0.host == AppCollector.name(of: shown.path) }.count
        }
        if let warning = restarting ? current.restartingWarning : current.quittingWarning, warning != accepted { throw ActionError(warning, needsConfirmation: true) }
        return current
    }

    func quit(_ app: MachineApp) async throws {
        if app.isDocker {
            // O jeito oficial, que espera os containers pararem.
            guard let result = try? await shell.run(.docker, ["desktop", "stop"], timeout: 120) else { throw NothingChanged(message: "o comando do Docker não foi encontrado") }
            guard result.ok else { throw ActionError(result.timedOut ? "o Docker não terminou de encerrar em 2 minutos" : "o Docker recusou: \(result.errorText)") }
            return
        }
        guard askToQuit(app.pid) else { throw NothingChanged(message: "o macOS não entregou o pedido ao app") }
        let limit = Date() + patience
        while ProcessCollector.startDate(of: app.pid) == app.startedAt {
            guard Date() < limit else { throw NothingChanged(message: "ele continua aberto. Veja se está perguntando algo, como salvar") }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Fecha e abre o Docker, e sobe de novo os containers que estavam no ar, na ordem em que tinham subido.
    func restartDocker(_ containers: [String], progress: @Sendable (String) async -> Void) async throws {
        await progress("Reiniciando o Docker")
        guard let result = try? await shell.run(.docker, ["desktop", "restart"], timeout: 240) else { throw NothingChanged(message: "o comando do Docker não foi encontrado") }
        guard result.ok else { throw ActionError(result.timedOut ? "o Docker não terminou de reiniciar em 4 minutos" : "o Docker recusou: \(result.errorText)") }
        let limit = Date() + patience * 4
        var inventory = await DockerCollector.inventory(shell: shell)
        while inventory == nil, Date() < limit {
            try? await Task.sleep(for: .seconds(1))
            inventory = await DockerCollector.inventory(shell: shell)
        }
        guard let inventory else { throw ActionError("o Docker reiniciou, mas ainda não respondeu") }
        // Os que têm reinício automático já voltaram sozinhos.
        let up = Set(inventory.rows.map(\.id)), missing = containers.filter { !up.contains($0) }
        if !missing.isEmpty {
            await progress("Subindo os containers")
            do { try await StackActions(shell: shell).start(missing) } catch { throw ActionError("o Docker reiniciou, mas nem todos os containers subiram: \((error as? ActionError)?.message ?? error.localizedDescription)") }
        }
        guard !containers.isEmpty else { return }
        // Subir não garante ficar no ar: o container pode cair logo em seguida.
        try? await Task.sleep(for: .seconds(patience / 5))
        guard let end = await DockerCollector.inventory(shell: shell) else { throw ActionError("os containers subiram, mas o Docker parou de responder") }
        let fallen = Set(containers).subtracting(end.rows.map(\.id)).count
        if fallen > 0 { throw ActionError("o Docker reiniciou, mas " + Format.count(fallen, "container não ficou", "containers não ficaram") + " no ar") }
    }

    func open(_ path: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else { throw ActionError("o app não está mais em \(path)") }
        guard (try? await shell.run(path: "/usr/bin/open", ["-a", path], timeout: 20))?.ok == true else { throw ActionError("o macOS não conseguiu abrir o app") }
    }
}
