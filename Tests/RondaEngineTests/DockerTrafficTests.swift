import Foundation
import Testing
@testable import RondaEngine

struct DockerTrafficTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func tool(_ name: String, _ body: String) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file.path
    }

    @Test func exactBytesAcrossInterfaces() {
        let json = #"{"networks":{"eth0":{"rx_bytes":54297120,"tx_bytes":29713804},"eth1":{"rx_bytes":2,"tx_bytes":3}}}"#
        #expect(DockerTraffic.bytes(Data(json.utf8)) == 84_010_929)
        #expect(DockerTraffic.bytes(Data(#"{"networks":{"eth0":{"rx_bytes":0,"tx_bytes":0}}}"#.utf8)) == 0)
    }

    @Test func unavailableCountersAreNotZero() {
        for json in ["{", "{}", #"{"networks":{}}"#, #"{"networks":{"eth0":{"rx_bytes":18446744073709551615,"tx_bytes":1}}}"#] {
            #expect(DockerTraffic.bytes(Data(json.utf8)) == nil)
        }
    }

    @Test func onlyUnixContexts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for endpoint in ["tcp://localhost:1234", "ssh://host", "unix:///tmp/docker.sock"] {
            _ = try tool("docker", """
                [ "$*" = 'context inspect --format {{.Endpoints.docker.Host}}' ] || exit 1
                echo '\(endpoint)'
                """)
            let shell = Shell(tools: Tools(searchPath: [folder.path]))
            let path = await DockerTraffic.socket(shell: shell)
            #expect(path == (endpoint.hasPrefix("unix:") ? "/tmp/docker.sock" : nil))
        }
    }

    @Test func skipsInvalidIDsAndKeepsSuccessfulReads() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let curl = try tool("curl", """
            for url do :; done
            echo "$url" >> "$0.calls"
            [ "$url" = 'http://localhost/containers/a1/stats?stream=false&one-shot=true' ] || exit 1
            echo '{"networks":{"eth0":{"rx_bytes":7,"tx_bytes":9}}}'
            """)
        let ids = ["a1", "b2", "", "a1/../c", "a1?x", "zz", "１２"]
        let result = await DockerTraffic.collect(ids: ids, socket: "/tmp/test.sock", curl: curl)
        #expect(result == ["a1": 16])
        let calls = try String(contentsOfFile: curl + ".calls", encoding: .utf8)
        #expect(calls.split(separator: "\n").count == 2)
        #expect(calls.contains("/b2/stats?"))
    }
}
