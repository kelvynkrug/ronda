import Foundation

/// Tamanho de pastas, com cache em disco porque medir uma worktree com node_modules é lento.
public actor DiskUsage {
    private struct Entry: Codable { var bytes: UInt64; var measuredAt: Date }

    private let shell: Shell
    private let cacheURL: URL
    private let maxAge: TimeInterval
    private var entries: [String: Entry]

    public init(shell: Shell, cacheURL: URL = DiskUsage.defaultCacheURL, maxAge: TimeInterval = 3600) {
        self.shell = shell
        self.cacheURL = cacheURL
        self.maxAge = maxAge
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: cacheURL))) ?? [:]
    }

    public static var defaultCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Ronda/disk.json")
    }

    public func size(of path: String, now: Date = Date(), fresh: Bool = false) async -> UInt64? {
        if !fresh, let entry = entries[path], now.timeIntervalSince(entry.measuredAt) < maxAge { return entry.bytes }
        // O `du` sai com erro se uma subpasta negar leitura, mas ainda imprime o total do que leu.
        guard let result = try? await shell.run(path: "/usr/bin/du", ["-sk", path], timeout: 60), !result.timedOut,
              let kilobytes = result.text.split(separator: "\t").first.flatMap({ UInt64($0) }) else { return entries[path]?.bytes }
        entries[path] = Entry(bytes: kilobytes * 1024, measuredAt: now)
        save()
        return kilobytes * 1024
    }

    private func save() {
        entries = entries.filter { FileManager.default.fileExists(atPath: $0.key) }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: cacheURL, options: .atomic)
    }
}
