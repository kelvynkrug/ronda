import Foundation

/// Só para a folha de revisão. O texto da conversa não faz parte do retrato nem do histórico.
public struct PastConversation: Sendable, Equatable {
    public let story: SessionStory
    public let date: Date
    public let ticket: SessionTicket

    public func isOpen(in sessions: [AgentSession]) -> Bool {
        sessions.contains { $0.sessionId == ticket.sessionId }
    }

    public static func latest(in worktree: String, configDirs: [String] = SessionCollector.defaultConfigDirs()) -> Self? {
        guard worktree.hasPrefix("/") else { return nil }
        let folder = SessionFile.projectFolder(worktree)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var candidates: [(file: URL, date: Date, ticket: SessionTicket)] = []
        for config in configDirs {
            let projects = URL(fileURLWithPath: config).appendingPathComponent("projects")
            // Uma sessão aberta numa subpasta tem a própria pasta, com o nome da worktree no começo.
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []).filter { $0 == folder || $0.hasPrefix(folder + "-") }
            let files = names.flatMap { (try? FileManager.default.contentsOfDirectory(at: projects.appendingPathComponent($0), includingPropertiesForKeys: Array(keys))) ?? [] }
            for file in files where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: id) != nil, let info = try? file.resourceValues(forKeys: keys),
                      info.isRegularFile == true, info.isSymbolicLink != true, let date = info.contentModificationDate else { continue }
                candidates.append((file, date, SessionTicket(sessionId: id, cwd: worktree, configDir: config)))
            }
        }
        for candidate in candidates.sorted(by: { $0.date > $1.date }) {
            var ticket = candidate.ticket
            if candidate.file.deletingLastPathComponent().lastPathComponent != folder {
                // Retomar pede a pasta exata em que ela começou.
                guard let start = initialDirectory(candidate.file), PathMatch.contains(worktree, start) else { continue }
                ticket.cwd = start
            }
            if let story = claude(candidate.file, ticket: ticket) {
                return Self(story: story, date: candidate.date, ticket: ticket)
            }
        }
        return nil
    }

    private static func claude(_ file: URL, ticket: SessionTicket) -> SessionStory? {
        // Duas pastas diferentes podem virar o mesmo nome dentro de projects.
        let story = SessionStory.read(file.path) { records in
            // O agente entra em subpastas e pode terminar fora daqui, então basta uma prova.
            let folders = records.lazy.filter { $0["isSidechain"] as? Bool != true }.compactMap { $0["cwd"] as? String }
            guard folders.contains(where: { PathMatch.contains(ticket.cwd, $0) }) || initialDirectory(file) == ticket.cwd else { return SessionStory() }
            return SessionStory.claude(records)
        }
        guard let story, story.request != nil || story.reply != nil else { return nil }
        return story
    }

    /// A janela do fim pode trazer o texto sem repetir a pasta do início.
    private static func initialDirectory(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256 * 1024) else { return nil }
        for line in data.split(separator: 10) {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  record["isSidechain"] as? Bool != true, let cwd = record["cwd"] as? String else { continue }
            return cwd
        }
        return nil
    }
}
