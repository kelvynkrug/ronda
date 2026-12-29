import Darwin
import Foundation

public enum SystemMemoryReader {
    public static func read() -> SystemMemory {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        // Mesma conta do Monitor de Atividade: memória de apps + residente + comprimida.
        let internalPages = UInt64(stats.internal_page_count), purgeable = UInt64(stats.purgeable_count)
        let pages = (internalPages > purgeable ? internalPages - purgeable : 0)
            + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0

        return SystemMemory(
            totalBytes: ProcessInfo.processInfo.physicalMemory,
            usedBytes: ok == KERN_SUCCESS ? pages * UInt64(getpagesize()) : 0,
            swapUsedBytes: swapOK ? swap.xsu_used : 0,
            pressure: pressure()
        )
    }

    private static func pressure() -> SystemMemory.Pressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .unknown }
        return switch level { case 1: .normal; case 2: .warning; case 4: .critical; default: .unknown }
    }
}
