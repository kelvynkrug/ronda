import Foundation

/// Atualiza o `origin` só quando pedido, no máximo uma vez por janela em cada repositório.
public actor FetchPolicy {
    private let shell: Shell
    private let window: TimeInterval
    private var attempts: [String: Date] = [:]
    private var errors: [String: String] = [:]

    /// Repositórios cuja última atualização falhou. O estado das worktrees deles pode estar velho.
    var failures: [String] {
        errors.sorted { $0.key < $1.key }.map { "fetch de \(($0.key as NSString).lastPathComponent) falhou: \($0.value)" }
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
