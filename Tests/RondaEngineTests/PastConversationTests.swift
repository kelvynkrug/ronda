import Foundation
import Testing
@testable import RondaEngine

struct PastConversationTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private var worktree: String { root.appendingPathComponent("a/b").path }
    private var config: String { root.appendingPathComponent(".claude").path }

    private func message(_ cwd: String, sidechain: Bool = false) throws -> String {
        let fields: [String: Any] = ["type": "user", "cwd": cwd, "isSidechain": sidechain, "message": ["content": "Teste"]]
        return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }

    @discardableResult
    private func write(_ lines: [String], account: String? = nil, in folder: String? = nil, at offset: TimeInterval = 0,
                       id: String = UUID().uuidString.lowercased()) throws -> URL {
        let directory = URL(fileURLWithPath: account ?? config).appendingPathComponent("projects")
            .appendingPathComponent(SessionFile.projectFolder(folder ?? worktree))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(id + ".jsonl")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date + offset], ofItemAtPath: file.path)
        return file
    }

    @Test func latestAcrossAccountsCarriesTheRightTicket() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let other = config + "-trabalho"
        try write([message(worktree)])
        let id = UUID().uuidString.lowercased()
        try write([message(worktree), #"{"type":"assistant","message":{"content":"OK"}}"#,
                   #"{"type":"assistant","isSidechain":true,"message":{"content":"Outro"}}"#,
                   #"{"type":"custom-title","customTitle":"Exemplo"}"#], account: other, at: 60, id: id)
        let found = PastConversation.latest(in: worktree, configDirs: [config, other])
        let result = try #require(found)
        #expect(result.date == date + 60)
        #expect(result.ticket == SessionTicket(sessionId: id, cwd: worktree, configDir: other))
        #expect(SessionActions.resumeCommand(result.ticket) != nil)
        #expect(result.story.subject == "Exemplo")
        #expect(result.story.request == "Teste")
        #expect(result.story.reply == "OK")
        var session = AgentSession(pid: 111, agent: .claude, cwd: worktree, startedAt: date, memoryBytes: 1,
                                   processCount: 1, sessionId: UUID().uuidString)
        #expect(!result.isOpen(in: [session]))
        session.sessionId = id
        #expect(result.isOpen(in: [session]))
    }

    @Test func sameEncodedFolderIsNotProofOfWorktree() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let collision = root.appendingPathComponent("a.b").path
        #expect(SessionFile.projectFolder(collision) == SessionFile.projectFolder(worktree))
        try write([message(collision), message(worktree, sidechain: true)], at: 10)
        try write([#"{"type":"user","message":{"content":"Teste"}}"#], at: 20)
        #expect(PastConversation.latest(in: worktree, configDirs: [config]) == nil)
        try write([message(worktree)])
        #expect(PastConversation.latest(in: worktree, configDirs: [config])?.date == date)
        // Terminou numa subpasta, ou saiu da worktree depois de começar nela.
        try write([message(worktree + "/Sources")], at: 30)
        #expect(PastConversation.latest(in: worktree, configDirs: [config])?.date == date + 30)
        try write([message(worktree), message("/outra")], at: 40)
        #expect(PastConversation.latest(in: worktree, configDirs: [config])?.date == date + 40)
    }

    @Test func conversationStartedInASubfolderCountsButASiblingDoesNot() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = worktree + "/apps/web", sibling = worktree + "-2"
        try write([message(sibling)], in: sibling, at: 50)
        #expect(PastConversation.latest(in: worktree, configDirs: [config]) == nil)
        try write([message(worktree)])
        try write([message(inside)], in: inside, at: 20)
        let found = try #require(PastConversation.latest(in: worktree, configDirs: [config]))
        #expect(found.date == date + 20 && found.ticket.cwd == inside)
    }

    @Test func ignoresEmptyBrokenAndAuxiliaryFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(PastConversation.latest(in: worktree, configDirs: [config]) == nil)
        try write([])
        try write(["{"])
        try write([message(worktree, sidechain: true)])
        try write([message(worktree)], id: "agent-abcd")
        try write([#"{"type":"custom-title","customTitle":"Teste","cwd":"\#(worktree)"}"#])
        #expect(PastConversation.latest(in: worktree, configDirs: [config]) == nil)
    }

    @Test func readsOnlyTheEdgesOfALargeTranscript() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try write([#"{"type":"system","cwd":"\#(worktree)"}"#, ""])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: (1 << 30) + 1024)
        let end = """

        {"type":"user","message":{"content":"Teste"}}
        {"type":"assistant","message":{"content":"OK"}}
        """
        try handle.write(contentsOf: Data(end.utf8))
        try handle.close()
        let result = try #require(PastConversation.latest(in: worktree, configDirs: [config]))
        #expect(result.story.request == "Teste")
        #expect(result.story.reply == "OK")
    }
}
