import Foundation

enum DockerTraffic {
    static func socket(shell: Shell) async -> String? {
        let args = ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"]
        guard let result = try? await shell.run(.docker, args, timeout: 8), result.ok,
              result.trimmed.hasPrefix("unix:///") else { return nil }
        return String(result.trimmed.dropFirst("unix://".count))
    }

    static func bytes(_ json: Data) -> UInt64? {
        struct Interface: Decodable {
            let rx_bytes: UInt64
            let tx_bytes: UInt64
        }
        struct Stats: Decodable { let networks: [String: Interface] }
        guard let stats = try? JSONDecoder().decode(Stats.self, from: json), !stats.networks.isEmpty else { return nil }
        var total: UInt64 = 0
        for network in stats.networks.values {
            let (received, overflow) = total.addingReportingOverflow(network.rx_bytes)
            let (sent, exceeded) = received.addingReportingOverflow(network.tx_bytes)
            guard !overflow, !exceeded else { return nil }
            total = sent
        }
        return total
    }

    static func collect(ids: [String], socket: String, curl: String = "/usr/bin/curl") async -> [String: UInt64] {
        guard socket.hasPrefix("/") else { return [:] }
        // A mesma fila do Shell limita a oito as leituras simultâneas.
        let shell = Shell()
        return await withTaskGroup(of: (String, UInt64)?.self) { group in
            for id in Set(ids) where (1...64).contains(id.utf8.count) && id.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let args = [
                        "--disable", "--silent", "--fail", "--noproxy", "*", "--max-time", "3",
                        "--max-filesize", "1048576", "--unix-socket", socket,
                        "http://localhost/containers/\(id)/stats?stream=false&one-shot=true",
                    ]
                    guard let result = try? await shell.run(path: curl, args, timeout: 3), result.ok,
                          let count = bytes(result.stdout) else { return nil }
                    return (id, count)
                }
            }
            var totals: [String: UInt64] = [:]
            for await case let (id, count)? in group { totals[id] = count }
            return totals
        }
    }
}
