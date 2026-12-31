import Foundation

public struct CommandResult: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public var ok: Bool { exitCode == 0 && !timedOut }
    public var text: String { String(decoding: stdout, as: UTF8.self) }
    public var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var errorText: String { String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
}

public enum ShellError: Error, Equatable {
    case toolNotFound(String)
    case launchFailed(String)
}

/// Executa comandos sempre com lista de argumentos, nunca por string de shell.
public struct Shell: Sendable {
    public let tools: Tools
    private let limiter = Limiter(limit: 8)

    private let temporaryDirectory: URL

    public init(tools: Tools = Tools(), temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.tools = tools
        self.temporaryDirectory = temporaryDirectory
    }

    public func run(
        _ tool: Tools.Name, _ arguments: [String], cwd: String? = nil,
        environment: [String: String] = [:], timeout: TimeInterval = 15, input: Data? = nil
    ) async throws -> CommandResult {
        guard let path = tools.path(tool) else { throw ShellError.toolNotFound(tool.rawValue) }
        return try await run(path: path, arguments, cwd: cwd, environment: environment, timeout: timeout, input: input)
    }

    public func git(
        _ arguments: [String], in directory: String, environment: [String: String] = [:], timeout: TimeInterval = 15, input: Data? = nil
    ) async throws -> CommandResult {
        // O `core.fsmonitor` é um comando que o git executa, e a configuração vem do repositório lido.
        try await run(.git, ["-c", "core.fsmonitor=false", "-C", directory] + arguments, environment: [
            // Sem isto, um `git status` nosso disputa o index.lock com o agente que está na worktree.
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0",
            "SSH_ASKPASS_REQUIRE": "never",
            "LC_ALL": "C",
        ].merging(environment) { $1 }, timeout: timeout, input: input)
    }

    public func run(
        path: String, _ arguments: [String], cwd: String? = nil,
        environment: [String: String] = [:], timeout: TimeInterval = 15, input: Data? = nil
    ) async throws -> CommandResult {
        await limiter.acquire()
        do {
            let result = try await launch(path: path, arguments, cwd: cwd, environment: environment, timeout: timeout, input: input)
            await limiter.release()
            return result
        } catch {
            await limiter.release()
            throw error
        }
    }

    /// Pergunta a um agente. O pedido vai pela entrada padrão, porque os argumentos de um processo qualquer outro lê.
    /// Leva só o ambiente mínimo: uma chave herdada do terminal mudaria a conta usada. Cancelar a tarefa encerra o processo.
    func ask(_ tool: Tools.Name, _ arguments: [String], input: String, cwd: String, timeout: TimeInterval) async throws -> CommandResult {
        try Task.checkCancellation()
        guard let path = tools.path(tool) else { throw ShellError.toolNotFound(tool.rawValue) }
        let kept = tools.environment.filter { ["HOME", "PATH", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"].contains($0.key) }
        return try await launch(path: path, arguments, cwd: cwd, environment: kept, timeout: timeout, input: Data(input.utf8), isAgent: true)
    }

    /// Linhas de um comando que não termina sozinho. Ele é encerrado quando quem lê para de ler.
    func lines(_ tool: Tools.Name, _ arguments: [String]) -> AsyncStream<String> {
        AsyncStream { continuation in
            guard let path = tools.path(tool) else { return continuation.finish() }
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.environment = tools.environment
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            let running = RunningProcess(process)
            continuation.onTermination = { _ in running.stop() }
            nonisolated(unsafe) var pending = Data()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return continuation.finish()
                }
                pending.append(data)
                while let end = pending.firstIndex(of: 0x0A) {
                    continuation.yield(String(decoding: pending[..<end], as: UTF8.self))
                    pending = Data(pending[(end + 1)...])
                }
            }
            do { try process.run() } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.finish()
            }
        }
    }

    private func launch(
        path: String, _ arguments: [String], cwd: String?,
        environment: [String: String], timeout: TimeInterval, input: Data? = nil, isAgent: Bool = false
    ) async throws -> CommandResult {
        // Saída em arquivo, e não em pipe: um neto que herde o pipe seguraria a leitura depois do timeout.
        let base = temporaryDirectory.appendingPathComponent("ronda-\(UUID().uuidString)")
        let outURL = base.appendingPathExtension("out"), errURL = base.appendingPathExtension("err")
        let unlink = { for url in [outURL, errURL] { try? FileManager.default.removeItem(at: url) } }
        defer { unlink() }
        for url in [outURL, errURL] {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = tools.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"] { env[key] = nil }
        env.merge(environment) { $1 }
        // Para um agente, o ambiente é só o que foi passado.
        process.environment = isAgent ? environment : env
        let feed = input.map { _ in Pipe() }
        process.standardInput = feed ?? FileHandle.nullDevice
        let out = try FileHandle(forWritingTo: outURL), err = try FileHandle(forWritingTo: errURL)
        let outReader = try FileHandle(forReadingFrom: outURL), errReader = try FileHandle(forReadingFrom: errURL)
        // Sem nome no disco desde já: se o app cair no meio, a saída some junto com quem a escrevia.
        unlink()
        process.standardOutput = out
        process.standardError = err
        defer { for handle in [out, err, outReader, errReader] { try? handle.close() } }

        let watchdog = Watchdog(process)
        let exitCode: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                    watchdog.arm(after: timeout)
                    if let feed, let input { Self.write(input, to: feed) }
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: ShellError.launchFailed("\(path): \(error.localizedDescription)"))
                }
            }
        } onCancel: {
            // Os outros comandos seguem até o fim: trocar o ritmo de leitura não pode cortar um `git fetch` no meio.
            if isAgent { watchdog.stop() }
        }
        // Falha aqui precisa aparecer: saída vazia de um `git status` seria lida como worktree limpa.
        return CommandResult(
            exitCode: exitCode,
            stdout: try outReader.readToEnd() ?? Data(),
            stderr: try errReader.readToEnd() ?? Data(),
            timedOut: watchdog.fired
        )
    }

    /// Fora da tarefa, porque um pedido maior que o buffer espera o outro lado ler.
    private static func write(_ input: Data, to pipe: Pipe) {
        try? pipe.fileHandleForReading.close()
        let handle = pipe.fileHandleForWriting
        // Processo que sai sem ler geraria um SIGPIPE, que derrubaria o app.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global().async {
            try? handle.write(contentsOf: input)
            try? handle.close()
        }
    }
}

private final class RunningProcess: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func stop() { if process.isRunning { process.terminate() } }
}

private final class Watchdog: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var didFire = false, isRunning = false, shouldStop = false

    init(_ process: Process) { self.process = process }

    var fired: Bool { lock.withLock { didFire } }

    func arm(after seconds: TimeInterval) {
        if lock.withLock({ isRunning = true; return shouldStop }) { end() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.process.isRunning else { return }
            self.lock.withLock { self.didFire = true }
            self.end()
        }
    }

    /// Pode chegar antes de o processo abrir, e aí vale assim que ele abrir.
    func stop() { if lock.withLock({ shouldStop = true; return isRunning }) { end() } }

    private func end() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.process.isRunning else { return }
            kill(self.process.processIdentifier, SIGKILL)
        }
    }
}

private actor Limiter {
    private var available: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { available = limit }

    func acquire() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { available += 1 } else { waiting.removeFirst().resume() }
    }
}
