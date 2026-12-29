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
        environment: [String: String] = [:], timeout: TimeInterval = 15
    ) async throws -> CommandResult {
        guard let path = tools.path(tool) else { throw ShellError.toolNotFound(tool.rawValue) }
        return try await run(path: path, arguments, cwd: cwd, environment: environment, timeout: timeout)
    }

    public func git(
        _ arguments: [String], in directory: String, environment: [String: String] = [:], timeout: TimeInterval = 15
    ) async throws -> CommandResult {
        try await run(.git, ["-C", directory] + arguments, environment: [
            // Sem isto, um `git status` nosso disputa o index.lock com o agente que está na worktree.
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0",
            "SSH_ASKPASS_REQUIRE": "never",
            "LC_ALL": "C",
        ].merging(environment) { $1 }, timeout: timeout)
    }

    public func run(
        path: String, _ arguments: [String], cwd: String? = nil,
        environment: [String: String] = [:], timeout: TimeInterval = 15
    ) async throws -> CommandResult {
        await limiter.acquire()
        do {
            let result = try await launch(path: path, arguments, cwd: cwd, environment: environment, timeout: timeout)
            await limiter.release()
            return result
        } catch {
            await limiter.release()
            throw error
        }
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
        environment: [String: String], timeout: TimeInterval
    ) async throws -> CommandResult {
        // Saída em arquivo, e não em pipe: um neto que herde o pipe seguraria a leitura depois do timeout.
        let base = temporaryDirectory.appendingPathComponent("ronda-\(UUID().uuidString)")
        let outURL = base.appendingPathExtension("out"), errURL = base.appendingPathExtension("err")
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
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
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let out = try FileHandle(forWritingTo: outURL), err = try FileHandle(forWritingTo: errURL)
        process.standardOutput = out
        process.standardError = err
        defer { try? out.close(); try? err.close() }

        let watchdog = Watchdog(process)
        let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
                watchdog.arm(after: timeout)
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: ShellError.launchFailed("\(path): \(error.localizedDescription)"))
            }
        }
        // Falha aqui precisa aparecer: saída vazia de um `git status` seria lida como worktree limpa.
        return CommandResult(
            exitCode: exitCode,
            stdout: try Data(contentsOf: outURL),
            stderr: try Data(contentsOf: errURL),
            timedOut: watchdog.fired
        )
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
    private var didFire = false

    init(_ process: Process) { self.process = process }

    var fired: Bool { lock.withLock { didFire } }

    func arm(after seconds: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.process.isRunning else { return }
            self.lock.withLock { self.didFire = true }
            self.process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.process.isRunning else { return }
                kill(self.process.processIdentifier, SIGKILL)
            }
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
