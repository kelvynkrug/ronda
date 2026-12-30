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

    func check(_ shown: MachineApp, accepted: String?) async throws -> MachineApp {
        guard shown.canQuit else { throw ActionError("este não é um app que se possa fechar por aqui") }
        guard ProcessCollector.startDate(of: shown.pid) == shown.startedAt else { throw ActionError("o app já foi fechado") }
        var current = shown
        if shown.isDocker {
            // O que para junto pode ter mudado desde a pergunta.
            guard let inventory = await DockerCollector.inventory(shell: shell) else { throw ActionError("o Docker não respondeu") }
            guard let known = shown.holding(inventory.stacks(usage: [:]).flatMap(\.containers)) else { throw ActionError("o Docker não deu os detalhes de todos os containers, tente de novo") }
            current = known
        } else {
            current.hostedSessions = sessions().filter { $0.host == AppCollector.name(of: shown.path) }.count
        }
        if let warning = current.quittingWarning, warning != accepted { throw ActionError(warning, needsConfirmation: true) }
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

    func open(_ path: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else { throw ActionError("o app não está mais em \(path)") }
        guard (try? await shell.run(path: "/usr/bin/open", ["-a", path], timeout: 20))?.ok == true else { throw ActionError("o macOS não conseguiu abrir o app") }
    }
}
