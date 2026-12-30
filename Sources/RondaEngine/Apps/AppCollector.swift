import AppKit
import Darwin

/// Aplicativo aberto no Mac, com o peso dele e dos processos que ele mantém.
public struct MachineApp: Codable, Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var path: String
    public var bundleId: String?
    public var startedAt: Date
    public var memoryBytes: UInt64
    public var cpuPercent: Double?
    public var processCount: Int
    /// Aparece no Dock e aceita ⌘Q. Os outros são serviços ou ícones de barra de menu.
    public var canQuit = false
    /// Sessões de agente abertas dentro dele, que cairiam junto.
    public var hostedSessions = 0

    var quittingRisk: String? {
        hostedSessions == 0 ? nil : "Pode encerrar junto " + Format.count(hostedSessions, "sessão de agente aberta", "sessões de agente abertas") + " nele"
    }

    var quittingWarning: String? { quittingRisk.map { $0 + ". Sair mesmo assim?" } }
}

/// Soma do que roda por trás, sem um aplicativo para mostrar.
public struct Background: Codable, Sendable, Equatable {
    public var memoryBytes: UInt64 = 0
    public var cpuPercent: Double?
    public var processCount = 0
}

/// O que o macOS diz sobre um aplicativo aberto.
struct RunningApp: Sendable {
    var pid: Int32
    var name: String
    var path: String
    var bundleId: String?
    var isRegular: Bool
}

enum AppCollector {
    struct Result: Sendable, Equatable {
        var apps: [MachineApp] = []
        /// A máquina virtual do Docker e os serviços dela, com os containers dentro.
        var docker: Background?
        var background = Background()
    }

    /// Abaixo disto, o que não está no Dock entra na soma do segundo plano.
    private static let minimumBytes: UInt64 = 100 * 1_048_576
    private static let dockerBundles: Set = ["Docker.app", "OrbStack.app"]

    static func running() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let path = app.bundleURL?.path, app.processIdentifier > 0 else { return nil }
            return RunningApp(
                pid: app.processIdentifier, name: app.localizedName ?? name(of: path), path: path, bundleId: app.bundleIdentifier,
                isRegular: app.activationPolicy == .regular
            )
        }
    }

    /// Cada processo conta para um dono só. `excluded` são os que já pesam em sessões e órfãos.
    static func collect(
        processes: [ProcessSample], excluded: Set<Int32>, sessions: [AgentSession], running: [RunningApp],
        shares: [Int32: Double] = [:], own: Int32 = getpid(), responsible: (Int32) -> Int32 = Self.responsible
    ) -> Result {
        let tree = ProcessTree(processes), byPath = Dictionary(running.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.isRegular ? a : b })
        /// App do Dock que mora dentro de outro, como o Simulator no Xcode, responde por si.
        /// O Docker fica de fora: a janela dele também mora dentro do pacote, e fechá-la derrubaria os containers.
        func inner(_ path: String) -> String? {
            if let outer = bundlePath(path), dockerBundles.contains((outer as NSString).lastPathComponent) { return nil }
            var rest = path[...]
            while let end = rest.range(of: ".app/", options: .backwards) {
                let bundle = rest[..<end.lowerBound] + ".app"
                if byPath[String(bundle)]?.isRegular == true { return String(bundle) }
                rest = rest[..<end.lowerBound]
            }
            return nil
        }
        var members: [String: [ProcessSample]] = [:], rest: [ProcessSample] = []
        for process in processes where !excluded.contains(process.pid) {
            // O responsável liga ao app o que o launchd abriu por ele, como abas do navegador e a VM do Docker.
            let owner = tree.byPid[responsible(process.pid)] ?? process
            if let bundle = ([owner, process] + tree.ancestors(of: process.pid)).lazy.compactMap({ item in inner(item.path) ?? bundlePath(item.path) }).first {
                members[bundle, default: []].append(process)
            } else { rest.append(process) }
        }
        func weigh(_ items: [ProcessSample]) -> Background {
            let known = items.compactMap { shares[$0.pid] }
            return Background(memoryBytes: items.reduce(0) { $0 + $1.memoryBytes }, cpuPercent: known.isEmpty ? nil : known.reduce(0, +), processCount: items.count)
        }
        var result = Result(), docker: [ProcessSample] = []
        for (path, items) in members {
            if dockerBundles.contains((path as NSString).lastPathComponent) { docker += items; continue }
            let app = byPath[path], weight = weigh(items)
            let isSystem = path.hasPrefix("/System/Library/") || path.hasPrefix("/Library/Apple/") || app?.pid == own
            guard !isSystem, app?.isRegular == true || weight.memoryBytes >= minimumBytes, let root = app.flatMap({ tree.byPid[$0.pid] }) ?? items.min(by: { $0.startedAt < $1.startedAt }) else {
                rest += items
                continue
            }
            let title = app?.name ?? name(of: path), host = name(of: path)
            result.apps.append(MachineApp(
                pid: root.pid, name: title, path: path, bundleId: app?.bundleId, startedAt: root.startedAt, memoryBytes: weight.memoryBytes,
                cpuPercent: weight.cpuPercent, processCount: weight.processCount, canQuit: app?.isRegular == true && app?.pid == root.pid,
                hostedSessions: sessions.filter { $0.host == host }.count
            ))
        }
        result.apps.sort { ($0.memoryBytes, $1.name) > ($1.memoryBytes, $0.name) }
        if !docker.isEmpty { result.docker = weigh(docker) }
        result.background = weigh(rest)
        return result
    }

    /// Pacote mais externo do caminho: os auxiliares moram dentro do app principal.
    static func bundlePath(_ path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    static func name(of path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// A mesma informação que o Monitor de Atividade usa para juntar processos. Não é API pública, então pode sumir:
    /// sem ela, vale a relação de pai e filho.
    static func responsible(_ pid: Int32) -> Int32 {
        guard let lookup = responsibilityLookup else { return pid }
        let owner = lookup(pid)
        return owner > 0 ? owner : pid
    }

    private typealias Lookup = @convention(c) (pid_t) -> pid_t
    private static let responsibilityLookup: Lookup? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Lookup.self) }
}
