import Foundation

/// Atualiza o `origin` só quando pedido, no máximo uma vez por janela em cada repositório.
public actor FetchPolicy {
    private let shell: Shell
    private let window: TimeInterval
    private var attempts: [String: Date] = [:]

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
            if result.ok { return .fetched }
            return .failed(result.timedOut ? "tempo esgotado" : result.errorText)
        } catch {
            return .failed("\(error)")
        }
    }

    /// O git trunca o FETCH_HEAD ao começar, então arquivo vazio indica fetch que falhou.
    static func lastFetch(of repository: String) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: repository + "/.git/FETCH_HEAD"),
              let size = attributes[.size] as? NSNumber, size.intValue > 0 else { return nil }
        return attributes[.modificationDate] as? Date
    }
}
