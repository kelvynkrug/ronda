import Darwin
import Foundation
import IOKit

/// Ocupação da máquina além da memória. O que não pôde ser lido fica `nil`, nunca zero.
public struct MachineLoad: Codable, Sendable, Equatable {
    /// Média dos núcleos desde a leitura anterior, de 0 a 100. A primeira leitura não tem com o que comparar.
    public var cpuPercent: Double?
    public var cores = 1
    public var gpuPercent: Double?
    public var chip: String?
    public var diskTotalBytes: UInt64?
    /// O que o Finder mostra como livre: inclui o que o macOS apaga sozinho quando precisa.
    public var diskFreeBytes: UInt64?

    public init() {}
}

/// Compara cada leitura com a anterior para saber quanto a máquina e cada processo usaram de CPU no intervalo.
actor LoadMeter {
    private struct Usage { var startedAt: Date; var seconds: Double; var share: Double? }

    private var ticks: (busy: Double, total: Double)?
    private var usage: [Int32: Usage] = [:]
    private var measuredAt: Date?
    private var cpuPercent: Double?
    private var disk: (total: UInt64, free: UInt64, at: Date)?

    /// Devolve a carga e a fatia de cada processo na CPU inteira da máquina, de 0 a 100.
    func read(_ processes: [ProcessSample], now: Date = Date()) -> (load: MachineLoad, shares: [Int32: Double]) {
        var load = MachineLoad()
        load.cores = ProcessInfo.processInfo.activeProcessorCount
        load.chip = Self.chip
        load.gpuPercent = Self.gpu()
        // Em leituras quase juntas o contador do sistema pode não ter andado. Vale a medida anterior.
        if let current = Self.cpuTicks(), current.total > ticks?.total ?? 0 {
            if let ticks { cpuPercent = min(100, max(0, (current.busy - ticks.busy) / (current.total - ticks.total) * 100)) }
            ticks = current
        }
        load.cpuPercent = cpuPercent
        // A conta do espaço livre é lenta para fazer a cada 2 s.
        if disk.map({ now.timeIntervalSince($0.at) > 30 }) ?? true, let fresh = Self.readDisk() { disk = (fresh.total, fresh.free, now) }
        load.diskTotalBytes = disk?.total
        load.diskFreeBytes = disk?.free
        return (load, shares(processes, cores: load.cores, now: now))
    }

    func shares(_ processes: [ProcessSample], cores: Int, now: Date) -> [Int32: Double] {
        let interval = measuredAt.map { now.timeIntervalSince($0) } ?? 0
        // Duas leituras quase juntas dariam números sem sentido.
        if measuredAt != nil, interval < 0.5 { return usage.compactMapValues(\.share) }
        usage = Dictionary(processes.map { process in
            let last = usage[process.pid].flatMap { $0.startedAt == process.startedAt ? $0 : nil }
            let share = last.map { last in
                let current = min(100, max(0, process.cpuSeconds - last.seconds) / interval / Double(max(cores, 1)) * 100)
                // Com o popover aberto as leituras são curtas; a média segura o número que ficaria pulando.
                return interval < 10 ? last.share.map { ($0 + current) / 2 } ?? current : current
            }
            return (process.pid, Usage(startedAt: process.startedAt, seconds: process.cpuSeconds, share: share))
        }, uniquingKeysWith: { $1 })
        measuredAt = now
        return usage.compactMapValues(\.share)
    }

    private static func cpuTicks() -> (busy: Double, total: Double)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks, busy = Double(user) + Double(system) + Double(nice)
        return (busy, busy + Double(idle))
    }

    /// Ocupação informada pelo driver de vídeo. O macOS não a separa por programa.
    private static func gpu() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let percent = (statistics["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            busiest = max(busiest ?? 0, min(100, percent))
        }
        return busiest
    }

    private static func readDisk() -> (total: UInt64, free: UInt64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage, total > 0, free >= 0 else { return nil }
        return (UInt64(total), UInt64(free))
    }

    private static let chip: String? = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self).replacingOccurrences(of: "Apple ", with: "")
    }()
}
