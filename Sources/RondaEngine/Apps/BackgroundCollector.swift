import Foundation

public struct BackgroundItem: Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable { case program, simulator(udid: String) }
    public struct Member: Codable, Sendable, Equatable {
        public var pid: Int32
        public var startedAt: Date
    }
    public var key: String {
        switch kind {
        case .program: Self.programKey(path, name, folder)
        case .simulator(let udid): udid
        }
    }

    fileprivate static func programKey(_ path: String, _ name: String, _ folder: String?) -> String {
        "\(path.utf8.count):\(path)|\(name)|\(folder ?? "")"
    }

    public var kind: Kind
    public var name: String
    public var path: String
    public var roots: [Member]
    public var processCount: Int
    public var memoryBytes: UInt64
    public var cpuPercent: Double?
    public var startedAt: Date
    /// Onde ele roda. O mesmo programa aberto em duas pastas atende a dois projetos, e cada um tem a própria linha.
    public var folder: String?
    public var growth: Growth?
}

enum BackgroundCollector {
    private static let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/", "/Library/Apple/", "/Library/Developer/PrivateFrameworks/"]

    static func device(_ process: ProcessSample) -> String? {
        guard (process.path as NSString).lastPathComponent == "launchd_sim" else { return nil }
        for argument in process.arguments {
            guard let marker = argument.range(of: "CoreSimulator/Devices/") else { continue }
            let id = String(argument[marker.upperBound...].prefix { $0 != "/" })
            if let uuid = UUID(uuidString: id) { return uuid.uuidString }
        }
        return nil
    }

    static func deviceName(_ id: String) -> String {
        let path = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Devices/" + id + "/device.plist"
        struct Device: Decodable { let name: String }
        guard let data = FileManager.default.contents(atPath: path),
              let device = try? PropertyListDecoder().decode(Device.self, from: data) else { return "Simulador" }
        return device.name
    }

    static func isTerminal(_ p: ProcessSample) -> Bool {
        let executable = (p.path as NSString).lastPathComponent
        return ProcessNames.shells.contains(p.invokedName) || ProcessNames.shells.contains(executable)
            || executable.hasPrefix("inshellisense") || p.invokedName.hasPrefix("inshellisense")
            || (p.invokedName == "node" && p.words.dropFirst().first?.hasSuffix("/bin/is") == true)
    }

    static func path(_ p: ProcessSample) -> String {
        if !p.path.contains(where: \.isWhitespace) || FileManager.default.fileExists(atPath: p.path) { return p.path }
        return ""
    }

    static func title(_ p: ProcessSample) -> String {
        let executable = (p.path as NSString).lastPathComponent
        guard ProcessNames.isInterpreter(executable), p.invokedName == executable else { return executable }
        let script = SessionCollector.displayName(of: p)
        return script.contains(where: \.isWhitespace) ? executable : script
    }

    static func key(_ p: ProcessSample) -> String {
        BackgroundItem.programKey(path(p), title(p), p.cwd)
    }

    static func isProgram(_ p: ProcessSample) -> Bool {
        !isTerminal(p) && !system.contains(where: p.path.hasPrefix) && !p.path.contains(".appex/") && !p.path.contains(".xpc/") && !path(p).isEmpty && (p.path as NSString).lastPathComponent != "launchd_sim"
    }

    static func collect(_ rest: [ProcessSample], tree: ProcessTree, own: Int32, shares: [Int32: Double],
                        anchors: Set<Int32> = [], parent: (Int32) -> Int32? = ProcessCollector.parent, name: (String) -> String = deviceName) -> Background {
        let available = Set(rest.map(\.pid))
        // O login pertence ao root e pode faltar na amostra. Cada trecho da árvore só precisa ser percorrido uma vez.
        var protected = Set<Int32>(), visited = Set<Int32>()
        for p in tree.byPid.values where !available.contains(p.pid) || anchors.contains(p.pid) || p.pid == own || isTerminal(p) || p.path.hasSuffix("/launchd_sim") {
            var pid = p.parent
            while pid > 1, visited.insert(pid).inserted {
                protected.insert(pid)
                guard let next = tree.byPid[pid]?.parent ?? parent(pid) else { break }
                pid = next
            }
        }
        protected.formUnion(tree.subtree(of: own).map(\.pid))
        var result = Background(), counted = Set<Int32>()
        func append(_ kind: BackgroundItem.Kind, _ title: String, roots: [ProcessSample], members: [ProcessSample]) {
            guard let first = roots.first, let oldest = members.map(\.startedAt).min() else { return }
            let cpu = members.compactMap { shares[$0.pid] }
            let item = BackgroundItem(kind: kind, name: title, path: path(first),
                roots: roots.map { .init(pid: $0.pid, startedAt: $0.startedAt) }, processCount: members.count,
                memoryBytes: members.reduce(0) { $0 + $1.memoryBytes }, cpuPercent: cpu.isEmpty ? nil : cpu.reduce(0, +), startedAt: oldest, folder: kind == .program ? first.cwd : nil)
            result.items.append(item)
            result.processCount += item.processCount
            result.memoryBytes += item.memoryBytes
            if let cpu = item.cpuPercent { result.cpuPercent = (result.cpuPercent ?? 0) + cpu }
        }

        for root in rest where (root.path as NSString).lastPathComponent == "launchd_sim" {
            let members = tree.subtree(of: root.pid).filter { available.contains($0.pid) && counted.insert($0.pid).inserted }
            guard let id = device(root), !protected.contains(root.pid) else {
                result.asideBytes += members.reduce(0) { $0 + $1.memoryBytes }
                continue
            }
            append(.simulator(udid: id), name(id), roots: [root], members: members)
        }
        var candidates = Set<Int32>()
        for p in rest where !counted.contains(p.pid) {
            // O que está aberto num terminal, como um editor, ou foi aberto por um app ou por uma sessão, tem dono à vista.
            let isSheltered = tree.ancestors(of: p.pid).contains { !available.contains($0.pid) || ProcessTree.isPrompt($0) }
            if !protected.contains(p.pid), !isSheltered, isProgram(p) {
                candidates.insert(p.pid)
                continue
            }
            result.asideBytes += p.memoryBytes
        }
        let excluded = Set(tree.byPid.keys).subtracting(candidates)
        let roots = rest.filter { candidates.contains($0.pid) && ($0.pid == $0.parent || !candidates.contains($0.parent)) }
        for group in Dictionary(grouping: roots, by: key).values {
            let sorted = group.sorted { $0.pid < $1.pid }
            guard let first = sorted.first else { continue }
            let members = sorted.flatMap { tree.subtree(of: $0.pid, excluding: excluded) }
            append(.program, title(first), roots: sorted, members: members)
        }
        result.items.sort { ($0.memoryBytes, $1.name, $1.key) > ($1.memoryBytes, $0.name, $0.key) }
        return result
    }
}
