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

    func check(_ shown: MachineApp, accepted: String?) throws -> MachineApp {
        guard shown.canQuit else { throw ActionError("este não é um app que se possa fechar por aqui") }
        guard ProcessCollector.startDate(of: shown.pid) == shown.startedAt else { throw ActionError("o app já foi fechado") }
        var current = shown
        current.hostedSessions = sessions().filter { $0.host == AppCollector.name(of: shown.path) }.count
        if let warning = current.quittingWarning, warning != accepted { throw ActionError(warning, needsConfirmation: true) }
        return current
    }

    func quit(_ app: MachineApp) async throws {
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
