import Foundation

/// Caminhos absolutos das ferramentas externas. App gráfico não herda o PATH do terminal,
/// então a busca parte de pastas conhecidas antes de olhar o PATH.
public struct Tools: Sendable {
    public enum Name: String, CaseIterable, Sendable { case git, docker, gh, claude, codex, orca }

    private let paths: [Name: String]
    public let searchPath: [String]

    public init(searchPath: [String] = Tools.defaultSearchPath()) {
        self.searchPath = searchPath
        var found: [Name: String] = [:]
        for tool in Name.allCases {
            found[tool] = searchPath.lazy
                .map { $0 + "/" + tool.rawValue }
                .first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        paths = found
    }

    public func path(_ tool: Name) -> String? { paths[tool] }

    public static func defaultSearchPath() -> [String] {
        let home = NSHomeDirectory()
        let known = [
            "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.docker/bin",
            "/Applications/Docker.app/Contents/Resources/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (known + inherited).filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath.joined(separator: ":")
        env["HOME"] = NSHomeDirectory()
        // Aberta de um terminal de outra conta, a Ronda passaria essa conta adiante.
        env["CLAUDE_CONFIG_DIR"] = nil
        return env
    }
}
