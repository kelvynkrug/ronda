import Darwin

struct ListeningPort: Sendable, Equatable {
    var port: UInt16
    var pid: Int32
    var isLocalOnly: Bool
}

enum ListeningPorts {
    static func collect(pids: [Int32]) -> [ListeningPort] {
        var result: [ListeningPort] = []
        for pid in Set(pids) where pid > 0 {
            var ports: [UInt16: Bool] = [:]
            for fd in descriptors(pid) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
                var socket = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size else { continue }
                let info = socket.psi
                guard info.soi_kind == SOCKINFO_TCP, info.soi_family == AF_INET || info.soi_family == AF_INET6,
                      info.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
                let address = info.soi_proto.pri_tcp.tcpsi_ini
                let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: address.insi_lport))
                ports[port] = (ports[port] ?? true) && isLoopback(address, family: info.soi_family)
            }
            result += ports.map { ListeningPort(port: $0.key, pid: pid, isLocalOnly: $0.value) }
        }
        return result.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    private static func descriptors(_ pid: Int32) -> ArraySlice<proc_fdinfo> {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var count = Int(bytes) / stride + 16
        // O processo pode abrir mais arquivos entre a consulta do tamanho e a leitura.
        while count <= Int(Int32.max) / stride {
            var buffer = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
            let size = Int32(count * stride)
            let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &buffer, size)
            guard read > 0 else { return [] }
            if read < size { return buffer.prefix(Int(read) / stride) }
            count *= 2
        }
        return []
    }

    private static func isLoopback(_ address: in_sockinfo, family: Int32) -> Bool {
        if family == AF_INET {
            return UInt32(bigEndian: address.insi_laddr.ina_46.i46a_addr4.s_addr) >> 24 == 127
        }
        return withUnsafeBytes(of: address.insi_laddr.ina_6) { bytes in
            if bytes.prefix(15).allSatisfy({ $0 == 0 }) { return bytes[15] == 1 }
            // IPv4 mapeado em IPv6, como ::ffff:127.0.0.1.
            return bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255 && bytes[12] == 127
        }
    }
}
