import Foundation
import Testing
@testable import RondaEngine

@Suite struct CodexConversationTests {
    private let start = Date(timeIntervalSince1970: 1_735_689_600)
    private let header = #"{"type":"session_meta","payload":{"id":"main"}}"# + "\n"

    private func event(_ kind: String, at time: String = "2025-01-01T00:00:01.123Z") -> String {
        #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"\#(kind)"}}"# + "\n"
    }

    private func read(_ text: String, age: Double = 5, helper: String? = nil) throws -> CodexConversation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        func write(_ path: String, _ data: String, _ offset: Double) throws -> String {
            let url = root.appendingPathComponent(path)
            try Data(data.utf8).write(to: url)
            try manager.setAttributes([.modificationDate: start.addingTimeInterval(offset)], ofItemAtPath: url.path)
            return url.path
        }
        let index = try write("index", """
        {"id":"main","thread_name":"Primeiro"}
        {"id":"main","thread_name":"Último"}
        {"id":"aux","thread_name":"Auxiliar"}
        {"id":"main"
        """, 0)
        var paths = [root.appendingPathComponent("sumiu").path]
        if let helper {
            let meta = #"{"type":"session_meta","payload":{"id":"aux","parent_thread_id":"main"}}"#
            paths.append(try write("aux", meta + "\n" + helper, 15))
        }
        paths.append(try write("main", header + text, age))
        return try #require(CodexConversation.read(paths: paths, startedAt: start, index: index))
    }

    @Test(arguments: [false, true])
    func npmUsesChildOnlyWhenRootHasNoRollout(rootHasFile: Bool) {
        let root = ProcessSample(pid: 10, parent: 1, path: "/x/node", arguments: ["node", "/x/codex"], cwd: nil, startedAt: start, memoryBytes: 0)
        var calls = [Int32]()
        let result = CodexConversation.read(root, children: { pid in
            #expect(!rootHasFile && pid == 10)
            return [(11, "other", start), (12, "codex", start + 2)]
        }, lookup: { pid, time in
            calls.append(pid)
            if pid == 10 && !rootHasFile { return nil }
            return CodexConversation(name: "Teste", isWorking: true, lastActivity: time)
        })
        #expect(calls == (rootHasFile ? [10] : [10, 12]))
        #expect(result?.lastActivity == (rootHasFile ? start : start + 2))
    }

    @Test func latestStartWins() throws {
        #expect(try read(event("task_complete") + event("task_started")).isWorking)
    }

    @Test(arguments: ["turn_aborted", "task_complete"])
    func lastEndWins(_ kind: String) throws {
        #expect(try !read(event("task_started") + event(kind)).isWorking)
    }

    @Test func smallFileWithoutTurn() throws {
        #expect(try !read("").isWorking)
        #expect(CodexConversation.read(paths: [], startedAt: start, index: "") == nil)
    }

    @Test func longTurnUsesModificationTime() throws {
        let data = event("task_complete") + String(repeating: "x", count: 270000) + "\n"
        let active = try read(data)
        #expect(active.isWorking && active.name == "Último")
        let stale = try read(data, age: -10)
        #expect(!stale.isWorking && stale.lastActivity == start)
        #expect(try !read(data + event("turn_aborted")).isWorking)
    }

    @Test func interruptedBeforeRestart() throws {
        #expect(try !read(event("task_started", at: "2024-12-31T23:59:59Z")).isWorking)
    }

    @Test func anyActiveThreadCountsButOnlyMainNamesTheSession() throws {
        let result = try read(event("turn_aborted"), helper: event("task_started"))
        #expect(result.isWorking && result.name == "Último" && result.lastActivity == start.addingTimeInterval(15))
        #expect(try read(event("task_started"), helper: event("task_complete")).isWorking)
    }

    @Test func ignoresEventInsideMessage() throws {
        let fake = #"{"type":"response_item","payload":{"text":"\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\""}} "#
        #expect(try read(event("task_started") + fake + "\n").isWorking)
        #expect(try !read(#"{"type":"message","data":{"type":"event_msg","payload":{"type":"task_started"}}}"#).isWorking)
    }

    @Test func ignoresBrokenTail() throws {
        #expect(try read(event("task_started") + "?\n" + event("task_complete").dropLast(3)).isWorking)
    }

    @Test(arguments: [true, false])
    func collectorUsesReaderOnlyForCodex(_ busy: Bool) throws {
        func sample(_ pid: Int32, _ name: String) -> ProcessSample {
            ProcessSample(pid: pid, parent: 0, path: "/bin/" + name, arguments: [name], cwd: nil, startedAt: start, memoryBytes: 0)
        }
        var calls = [Int32]()
        let result = SessionCollector.collect(processes: [sample(10, "codex"), sample(11, "claude")], files: [], parent: { _ in nil }, codex: {
            calls.append($0.pid)
            return CodexConversation(name: "Teste", isWorking: busy, lastActivity: start)
        })
        let session = try #require(result.sessions.first { $0.pid == 10 })
        #expect(calls == [10])
        #expect(session.name == "Teste" && session.status == (busy ? "busy" : "idle") && session.lastActivity == start)
        #expect(session.sessionId == nil && !session.isResumable)
    }
}
