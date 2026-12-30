import Darwin
import Foundation

public struct ProcessSample: Sendable, Equatable {
    public var pid: Int32
    public var parent: Int32
    public var path: String
    /// Só para uso interno: pode conter segredos e não entra no snapshot.
    public var arguments: [String]
    public var cwd: String?
    public var startedAt: Date
    public var memoryBytes: UInt64
    /// CPU consumida desde o início, para saber se o processo trabalhou entre duas amostras.
    public var cpuSeconds: Double

    public init(pid: Int32, parent: Int32, path: String, arguments: [String], cwd: String?, startedAt: Date, memoryBytes: UInt64, cpuSeconds: Double = 0) {
        self.pid = pid; self.parent = parent; self.path = path; self.arguments = arguments
        self.cwd = cwd; self.startedAt = startedAt; self.memoryBytes = memoryBytes; self.cpuSeconds = cpuSeconds
    }

    /// Linha de comando em palavras. Alguns programas (npm) reescrevem o título e juntam tudo em `argv[0]`.
    var words: [String] {
        guard let first = arguments.first else { return [] }
        let rest = arguments.dropFirst().filter { !$0.isEmpty }
        return rest.isEmpty && !first.hasPrefix("/") ? first.split(separator: " ").map(String.init) : [first] + rest
    }

    var invokedName: String { ((words.first ?? path) as NSString).lastPathComponent }
}

public enum ProcessCollector {
    /// Processos do usuário atual. Os que somem ou negam acesso durante a leitura ficam de fora.
    public static func collect() -> [ProcessSample] {
        let capacity = Int(proc_listallpids(nil, 0)) + 256
        var pids = [Int32](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.size)))
        guard count > 0 else { return [] }
        let uid = getuid()
        return pids.prefix(count).compactMap { sample(pid: $0, uid: uid) }
    }

    /// Início do processo, ou `nil` se ele já terminou.
    static func startDate(of pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        return startDate(info)
    }

    /// Pai de qualquer processo, inclusive os do sistema, que não entram em `collect`.
    public static func parent(of pid: Int32) -> Int32? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid], info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private static func startDate(_ info: proc_bsdinfo) -> Date {
        Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    private static func sample(pid: Int32, uid: uid_t) -> ProcessSample? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == uid else { return nil }

        var usage = rusage_info_v4()
        let usageOK = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        var pathBuffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let arguments = arguments(of: pid)

        return ProcessSample(
            pid: pid,
            parent: Int32(bitPattern: info.pbi_ppid),
            // Sem caminho quando o binário foi trocado em disco com o processo vivo (atualização do Homebrew).
            path: pathLength > 0 ? String(decoding: pathBuffer.prefix(Int(pathLength)), as: UTF8.self) : arguments.first ?? "",
            arguments: arguments,
            cwd: workingDirectory(of: pid),
            startedAt: startDate(info),
            memoryBytes: usageOK == 0 ? usage.ri_phys_footprint : 0,
            cpuSeconds: usageOK == 0 ? Double(usage.ri_user_time + usage.ri_system_time) * secondsPerTick : 0
        )
    }

    /// O kernel conta a CPU em ticks, que no Apple Silicon não são nanossegundos.
    private static let secondsPerTick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1_000_000_000
    }()

    private static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    private static func arguments(of pid: Int32) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        return parseArguments(Array(buffer.prefix(size)))
    }

    /// Layout do KERN_PROCARGS2: argc (Int32), caminho do executável, zeros, e então os argumentos separados por zero.
    static func parseArguments(_ buffer: [UInt8]) -> [String] {
        guard buffer.count > 4 else { return [] }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        while index < buffer.count, buffer[index] != 0 { index += 1 }
        while index < buffer.count, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < argc, index < buffer.count {
            let end = buffer[index...].firstIndex(of: 0) ?? buffer.count
            result.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end + 1
        }
        return result
    }
}

/// Relação de pai e filho entre os processos de uma mesma leitura.
struct ProcessTree {
    let byPid: [Int32: ProcessSample]
    private let children: [Int32: [Int32]]

    init(_ processes: [ProcessSample]) {
        byPid = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { $1 })
        children = Dictionary(grouping: processes.filter { $0.pid != $0.parent }, by: \.parent).mapValues { $0.map(\.pid) }
    }

    func children(of pid: Int32) -> [ProcessSample] { (children[pid] ?? []).compactMap { byPid[$0] } }

    func ancestors(of pid: Int32) -> [ProcessSample] {
        var result: [ProcessSample] = [], seen: Set<Int32> = [pid], current = byPid[pid]?.parent
        while let id = current, seen.insert(id).inserted, let process = byPid[id] {
            result.append(process)
            current = process.parent
        }
        return result
    }

    /// O próprio processo e todos os descendentes, sem entrar nos pids de `excluding`.
    func subtree(of pid: Int32, excluding: Set<Int32> = []) -> [ProcessSample] {
        var result: [ProcessSample] = [], pending = [pid], seen = Set<Int32>()
        while let id = pending.popLast() {
            guard seen.insert(id).inserted, id == pid || !excluding.contains(id), let process = byPid[id] else { continue }
            result.append(process)
            pending += children[id] ?? []
        }
        return result
    }
}

extension ProcessTree {
    /// Terminais parados no prompt, esperando um comando: shell interativo sem nada rodando embaixo.
    /// `closing` são processos prestes a sair, que não contam como trabalho do terminal que os abriu.
    func idleTerminals(closing: Set<Int32> = []) -> Set<Int32> {
        var known: [Int32: Bool] = [:]
        func isIdle(_ process: ProcessSample) -> Bool {
            if let answer = known[process.pid] { return answer }
            known[process.pid] = false
            let answer = Self.isPrompt(process) && children(of: process.pid).allSatisfy { closing.contains($0.pid) || isIdle($0) }
            known[process.pid] = answer
            return answer
        }
        return Set(byPid.values.filter(isIdle).map(\.pid))
    }

    /// Um por terminal: shell aberto dentro de outro é o mesmo terminal.
    func openTerminals(_ idle: Set<Int32>) -> [ProcessSample] {
        idle.compactMap { byPid[$0] }.filter { !idle.contains($0.parent) }
    }

    /// Com comando ou script na linha, o shell está trabalhando mesmo sem processo filho.
    private static func isPrompt(_ process: ProcessSample) -> Bool {
        let words = process.words, name = process.invokedName
        // O inshellisense fica entre o terminal e o shell só para sugerir comandos.
        if name.hasPrefix("inshellisense") || (name == "node" && words.dropFirst().first.map { ($0 as NSString).lastPathComponent } == "is") { return true }
        guard ["zsh", "bash", "fish", "sh"].contains(name.hasPrefix("-") ? String(name.dropFirst()) : name) else { return false }
        return words.dropFirst().allSatisfy { $0.hasPrefix("--") || ($0.hasPrefix("-") && !$0.contains("c") && !$0.contains("s")) }
    }
}

enum ProcessNames {
    static let shells: Set = ["zsh", "bash", "sh", "fish", "dash", "login", "-zsh", "-bash", "-sh", "tmux", "screen"]
    static let servers: Set = [
        "mysqld", "postgres", "redis-server", "mongod", "llama-server", "ollama", "nginx", "caddy", "adb",
    ]

    static func isInterpreter(_ name: String) -> Bool {
        ["node", "bun", "deno", "ruby", "java", "php"].contains(name) || name.lowercased().hasPrefix("python")
    }
}
