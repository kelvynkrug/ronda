import Foundation

/// Atualiza o `origin` só quando pedido, no máximo uma vez por janela em cada repositório.
public actor FetchPolicy {
    private let shell: Shell
    private let window: TimeInterval
    private var attempts: [String: Date] = [:]
    private var errors: [String: String] = [:]

    /// Repositórios cuja última atualização falhou. O estado das worktrees deles pode estar velho.
    var failures: [String] {
        errors.sorted { $0.key < $1.key }.map { "\(($0.key as NSString).lastPathComponent): \(Self.reason($0.value)). O estado das worktrees dele pode estar desatualizado." }
    }

    /// O que o git disse, em palavras de quem vai resolver.
    static func reason(_ error: String) -> String {
        let text = error.lowercased()
        if text.contains("repository not found") || text.contains("does not appear to be a git repository") { return "o repositório não existe mais no endereço configurado, ou sua conta não tem acesso a ele" }
        if text.contains("could not resolve host") || text.contains("network is") || text.contains("could not connect") { return "sem conexão com o servidor do git" }
        if text.contains("permission denied") || text.contains("authentication failed") || text.contains("could not read username") { return "o login do git foi recusado" }
        if error == "tempo esgotado" { return "o servidor do git demorou demais para responder" }
        return "não foi possível atualizar (\(PlainText.line(error, limit: 120)))"
    }

    public init(shell: Shell, window: TimeInterval = 600) {
        self.shell = shell
        self.window = window
    }

    public enum Outcome: Sendable, Equatable { case fetched, recent, failed(String) }

    public func fetchIfNeeded(_ repository: String, now: Date = Date()) async -> Outcome {
        let last = [attempts[repository], Self.lastFetch(of: repository)].compactMap(\.self).max()
        if let last, now.timeIntervalSince(last) < window { return .recent }
        attempts[repository] = now
        do {
            let result = try await shell.git(["fetch", "--quiet", "--no-tags", "origin"], in: repository, timeout: 30)
            errors[repository] = result.ok ? nil : result.timedOut ? "tempo esgotado" : result.errorText
        } catch {
            errors[repository] = "\(error)"
        }
        return errors[repository].map(Outcome.failed) ?? .fetched
    }

    /// O git trunca o FETCH_HEAD ao começar, então arquivo vazio indica fetch que falhou.
    static func lastFetch(of repository: String) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: repository + "/.git/FETCH_HEAD"),
              let size = attributes[.size] as? NSNumber, size.intValue > 0 else { return nil }
        return attributes[.modificationDate] as? Date
    }
}
