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
    /// O macOS o trata como aplicativo aberto e aceita o pedido de sair, esteja ele no Dock ou na barra de menu.
    public var canQuit = false
    /// Só tem ícone na barra de menu ou roda escondido.
    public var isAccessory = false
    /// Maiores processos dele, quando não dá para fechá-lo.
    public var largest: [String] = []
    /// Sessões de agente abertas dentro dele, que cairiam junto.
    public var hostedSessions = 0

    public var growth: Growth?

    /// Containers que param junto, quando ele é o Docker.
    public var containers = 0
    /// Criados com `--rm`: somem ao parar.
    public var temporaryContainers = 0
    /// Os outros, na ordem em que subiram.
    var lastingContainers: [String] = []

    var isDocker: Bool { (path as NSString).lastPathComponent == "Docker.app" }

    var quittingRisk: String? {
        if isDocker {
            let lost = temporaryContainers == 0 ? "Nada é apagado" : Format.count(temporaryContainers, "container temporário será apagado", "containers temporários serão apagados")
            return containers == 0 ? "Encerra o Docker inteiro" : "Para " + Format.count(containers, "container", "containers") + ". \(lost), e para voltar é preciso abrir o Docker e subir as stacks"
        }
        let risks = [
            isAccessory ? "Ele roda em segundo plano, e o que depende dele para de funcionar" : nil,
            hostedSessions == 0 ? nil : "Pode encerrar junto " + Format.count(hostedSessions, "sessão de agente aberta", "sessões de agente abertas") + " nele",
        ].compactMap(\.self)
        return risks.isEmpty ? nil : risks.joined(separator: ". ")
    }

    /// Só para o Docker.
    var restartingWarning: String {
        let lost = temporaryContainers == 0 ? "" : ", menos " + Format.count(temporaryContainers, "temporário, que será apagado", "temporários, que serão apagados")
        return containers == 0 ? "O Docker fecha e abre de novo. Reiniciar?" : "\(Format.count(containers, "container para e sobe", "containers param e sobem")) de novo\(lost). Quem depende deles espera enquanto isso. Reiniciar mesmo assim?"
    }

    var quittingWarning: String? { quittingRisk.map { $0 + (isDocker ? ". Encerrar mesmo assim?" : ". Sair mesmo assim?") } }

    /// Por que não tem "Sair".
    var explanation: String {
        if path.hasPrefix("/System/") { return "Faz parte do macOS, que o abre e fecha sozinho" }
        if bundleId == Bundle.main.bundleIdentifier, bundleId != nil { return "É a própria Ronda. Para fechar, use o botão de sair no topo" }
        return "É um serviço que outro programa mantém aberto" + Self.list(largest) + ". Fechar por aqui derrubaria o que roda nele: encerre pelo programa que o abriu"
    }

    /// `nil` sem os detalhes de todos, porque não dá para saber quais somem ao parar.
    func holding(_ containers: [DockerContainer]) -> MachineApp? {
        guard containers.allSatisfy({ $0.startedAt != nil }) else { return nil }
        var app = self
        (app.containers, app.temporaryContainers) = (containers.count, containers.filter(\.isTemporary).count)
        app.lastingContainers = containers.filter { !$0.isTemporary }.sorted { ($0.startedAt ?? .distantPast, $0.name) < ($1.startedAt ?? .distantPast, $1.name) }.map(\.id)
        return app
    }

    static func list(_ items: [String]) -> String { items.isEmpty ? "" : ". Os maiores: " + items.joined(separator: ", ") }
}

/// Soma do que roda por trás, sem um aplicativo para mostrar.
public struct Background: Codable, Sendable, Equatable {
    public var memoryBytes: UInt64 = 0
    public var cpuPercent: Double?
    public var processCount = 0
    public var items: [BackgroundItem] = []
    public var asideBytes: UInt64 = 0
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
        /// O aplicativo do Docker, para encerrar. `nil` no OrbStack, que tem outro jeito de sair.
        var dockerApp: MachineApp?
        var background = Background()
        /// Processos de cada app, pelo caminho dele.
        var members: [String: [Int32]] = [:]
        var dockerPids: Set<Int32> = []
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
        shares: [Int32: Double] = [:], own: Int32 = getpid(), responsible: (Int32) -> Int32 = Self.responsible,
        parent: (Int32) -> Int32? = ProcessCollector.parent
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
        // Antes dos pacotes: até os apps dentro do aparelho pertencem ao simulador.
        let simulated = Set(processes.filter { ($0.path as NSString).lastPathComponent == "launchd_sim" }.flatMap { tree.subtree(of: $0.pid).map(\.pid) })
        for process in processes where !excluded.contains(process.pid) {
            if simulated.contains(process.pid) { rest.append(process); continue }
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
            // Do macOS só entra o que o usuário abriu, como Notas ou Mail. O Siri e afins o sistema reabre sozinho.
            let canQuit = app.map { $0.pid == root.pid && $0.pid != own && ($0.isRegular || !path.hasPrefix("/System/")) } == true
            result.members[path] = items.map(\.pid)
            result.apps.append(MachineApp(
                pid: root.pid, name: title, path: path, bundleId: app?.bundleId, startedAt: root.startedAt, memoryBytes: weight.memoryBytes,
                cpuPercent: weight.cpuPercent, processCount: weight.processCount, canQuit: canQuit, isAccessory: app?.isRegular != true,
                largest: canQuit ? [] : largest(items), hostedSessions: sessions.filter { $0.host == host }.count
            ))
        }
        result.apps.sort { ($0.memoryBytes, $1.name) > ($1.memoryBytes, $0.name) }
        if !docker.isEmpty {
            let weight = weigh(docker)
            result.docker = weight
            result.dockerPids = Set(docker.map(\.pid))
            result.dockerApp = running.first { ($0.path as NSString).lastPathComponent == "Docker.app" }.flatMap { app in
                tree.byPid[app.pid].map {
                    MachineApp(pid: app.pid, name: "Docker", path: app.path, bundleId: app.bundleId, startedAt: $0.startedAt, memoryBytes: weight.memoryBytes, processCount: weight.processCount, canQuit: true)
                }
            }
        }
        let anchors = Set(running.map(\.pid)).subtracting(simulated).union(sessions.map(\.pid))
        result.background = BackgroundCollector.collect(rest, tree: tree, own: own, shares: shares, anchors: anchors, parent: parent)
        return result
    }

    /// Os três maiores, somando os de mesmo nome. Só o nome do programa: os argumentos podem ter senha.
    private static func largest(_ items: [ProcessSample]) -> [String] {
        let named = Dictionary(grouping: items) { ($0.path as NSString).lastPathComponent }
        let weights = named.map { name, group in (name: name, path: group[0].path, count: group.count, bytes: group.reduce(UInt64(0)) { $0 + $1.memoryBytes }) }
        return weights.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }.prefix(3).map { item in
            let copies = item.count > 1 ? " (\(item.count))" : ""
            // Sem o arquivo no disco, o caminho veio do título que o processo escreveu, e pode trazer argumentos.
            let isReal = FileManager.default.fileExists(atPath: item.path)
            return (isReal ? item.name : String(item.name.prefix { $0 != " " })) + copies + " " + Format.size(item.bytes)
        }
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
