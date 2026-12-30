import CryptoKit
import Foundation

public enum OrphanCollector {
    static let minimumAge: TimeInterval = 24 * 3600
    private static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]

    /// Processos antigos sem dono: fora de sessão, com cara de servidor ou script, ou abertos dentro de um projeto.
    public static func collect(
        processes: [ProcessSample], ownedPids: Set<Int32>, isInsideProject: (String) -> Bool, now: Date = Date()
    ) -> [Orphan] {
        let tree = ProcessTree(processes)
        let hosts = Set(ownedPids.flatMap { tree.ancestors(of: $0).map(\.pid) })
        let candidates = processes.filter { p in
            let executable = (p.path as NSString).lastPathComponent
            guard now.timeIntervalSince(p.startedAt) > minimumAge,
                  !ownedPids.contains(p.pid), !hosts.contains(p.pid),
                  !systemPrefixes.contains(where: p.path.hasPrefix), !p.path.contains(".app/Contents/MacOS/") || ProcessNames.isInterpreter(executable),
                  !ProcessNames.shells.contains(p.invokedName), !ProcessNames.shells.contains(executable),
                  !isTerminalHelper(p) else { return false }
            return ProcessNames.isInterpreter(executable) || ProcessNames.servers.contains(executable)
                || p.cwd.map(isInsideProject) == true
        }
        let candidatePids = Set(candidates.map(\.pid))
        return candidates
            .filter { p in !tree.ancestors(of: p.pid).contains { candidatePids.contains($0.pid) } }
            .map { p in
                Orphan(
                    pid: p.pid, name: SessionCollector.displayName(of: p), cwd: p.cwd, startedAt: p.startedAt,
                    memoryBytes: tree.subtree(of: p.pid, excluding: ownedPids).reduce(0) { $0 + $1.memoryBytes },
                    fingerprint: fingerprint(of: p)
                )
            }
            .sorted { $0.memoryBytes > $1.memoryBytes }
    }

    private static func fingerprint(of process: ProcessSample) -> String {
        let digest = SHA256.hash(data: Data(([process.path] + process.arguments).joined(separator: "\0").utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// O inshellisense vive junto de cada aba de terminal aberta, então não é resto de trabalho.
    private static func isTerminalHelper(_ process: ProcessSample) -> Bool {
        process.path.contains("inshellisense")
            || process.arguments.prefix(2).contains { $0.contains("inshellisense") || $0.hasSuffix("/bin/is") }
    }
}
