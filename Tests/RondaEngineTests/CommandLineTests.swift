import Foundation
import Testing
@testable import RondaEngine

@Suite struct LeakAndMatchTests {
    private func name(_ arguments: String...) -> String {
        SessionCollector.displayName(of: ProcessSample(pid: 1, parent: 1, path: arguments[0], arguments: arguments, cwd: nil, startedAt: Date(), memoryBytes: 0))
    }

    @Test func displayNameNeverCarriesInlineCodeOrCredentials() {
        #expect(name("python3", "-c", "key='sk-123'") == "python3")
        #expect(name("node", "--eval", "fetch('x?k=sk-123')") == "node")
        #expect(name("uvx", "--from", "git+https://user:ghp_x@github.com/a/b", "tool") == "uvx")
        #expect(name("node", "--api-key", "sk-123") == "node")
        #expect(name("node", "servidor.js", "-p", "3000") == "servidor")
    }

    @Test(arguments: [["codex", "app-server"], ["codex", "-c", "x=1", "mcp-server"], ["claude", "mcp", "serve"], ["claude", "daemon", "run"]])
    func serversAreNotSessions(arguments: [String]) {
        let process = ProcessSample(pid: 1, parent: 1, path: arguments[0], arguments: arguments, cwd: nil, startedAt: Date(), memoryBytes: 0)
        #expect(SessionCollector.agent(of: process) == nil)
    }
}

@Suite struct CommandLineTests {
    private func process(_ arguments: [String]) -> ProcessSample {
        ProcessSample(pid: 1, parent: 1, path: arguments[0], arguments: arguments, cwd: nil, startedAt: Date(), memoryBytes: 0)
    }

    @Test(arguments: [
        ["python3", "-uc", "key='sk-1'"], ["php", "-r", "$k='sk-1.php';"], ["npx", "-c", "KEY=sk-1 foo"],
        ["npx", "--token", "sk-1", "pkg"], ["node", "-pe", "'sk-1.js'"], ["node", "--eval=x", "sk-1.js"],
        ["bun", "exec", "TOKEN=sk-1 run.sh"],
    ]) func displayNameFallsBackToProgram(arguments: [String]) {
        #expect(SessionCollector.displayName(of: process(arguments)) == arguments[0])
    }

    @Test func displayNameKeepsKnownForms() {
        #expect(SessionCollector.displayName(of: process(["/x/foo --token=ab/sk-1"])) == "foo")
        #expect(SessionCollector.displayName(of: process(["npm", "exec", "pkg@latest"])) == "pkg")
        #expect(SessionCollector.displayName(of: process(["npx", "-y", "pkg@1", "--token", "sk-1"])) == "pkg")
        #expect(SessionCollector.displayName(of: process(["python3", "-u", "-m", "http.server"])) == "http.server")
        #expect(SessionCollector.displayName(of: process(["deno", "run", "--allow-net", "--node-modules-dir=none", "scripts/worker.ts"])) == "worker")
    }

    @Test(arguments: [
        ["claude", "-p", "app-server"], ["claude explique o app-server"], ["codex", "exec", "app-server"], ["claude", "explique", "mcp"],
    ]) func promptMentioningServerIsStillASession(arguments: [String]) {
        #expect(SessionCollector.agent(of: process(arguments)) != nil)
    }

    @Test func serverStartedThroughNodeIsNotASession() {
        #expect(SessionCollector.agent(of: process(["claude", "bg-pty-host"])) == nil)
        #expect(SessionCollector.agent(of: process(["claude", "--bg-pty-host"])) == nil)
        #expect(SessionCollector.agent(of: process(["node", "/x/bin/claude", "mcp", "serve"])) == nil)
        #expect(SessionCollector.agent(of: process(["node", "/x/bin/codex", "-c", "a=b", "app-server"])) == nil)
    }

    /// O processo reserva só é sessão depois que ganha arquivo próprio.
    @Test func spareBecomesSessionWhenItHasAFile() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let spare = ProcessSample(pid: 9, parent: 1, path: "/x/claude", arguments: ["claude", "bg-spare", "--bg-spare", "/tmp/a.sock"], cwd: "/p", startedAt: start, memoryBytes: 1)
        let file = try JSONDecoder().decode(SessionFile.self, from: Data(#"{"pid":9,"sessionId":"s","startedAt":1800000001000}"#.utf8))
        #expect(SessionCollector.collect(processes: [spare], files: []).sessions.isEmpty)
        #expect(SessionCollector.collect(processes: [spare], files: [file]).sessions.map(\.pid) == [9])
    }
}
