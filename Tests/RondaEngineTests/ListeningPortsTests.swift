import Darwin
import Testing
@testable import RondaEngine

@Suite(.serialized)
struct ListeningPortsTests {
    private struct PortTaken: Error {}

    private func bindSocket<T>(_ fd: Int32, _ address: inout T) throws {
        var size = socklen_t(MemoryLayout<T>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                let status = bind(fd, $0, size)
                if status != 0, errno == EADDRINUSE { throw PortTaken() }
                try #require(status == 0)
                try #require(getsockname(fd, $0, &size) == 0)
            }
        }
    }

    private func ipv4(_ ip: UInt32, _ body: (UInt16) throws -> Void) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = ip.bigEndian
        try bindSocket(fd, &address)
        try #require(listen(fd, 1) == 0)
        try body(UInt16(bigEndian: address.sin_port))
    }

    private func ipv6(_ ip: in6_addr, port: UInt16 = 0, _ body: (UInt16) throws -> Void) throws {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var only: Int32 = 1
        try #require(setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, 4) == 0)
        var address = sockaddr_in6()
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_addr = ip
        address.sin6_port = port.bigEndian
        try bindSocket(fd, &address)
        try #require(listen(fd, 1) == 0)
        try body(UInt16(bigEndian: address.sin6_port))
    }

    private func check(_ port: UInt16, local: Bool) {
        let pid = getpid()
        let rows = ListeningPorts.collect(pids: [pid, pid, -1]).filter { $0.port == port }
        #expect(rows == [ListeningPort(port: port, pid: pid, isLocalOnly: local)])
    }

    @Test func loopbackAndWildcard() throws {
        try ipv4(INADDR_LOOPBACK) { check($0, local: true) }
        try ipv4(INADDR_ANY) { check($0, local: false) }
        try ipv6(in6addr_loopback) { check($0, local: true) }
    }

    @Test func combinesFamiliesAndRequiresEveryAddressToBeLocal() throws {
        // A porta livre em IPv4 pode estar com outro app em IPv6: aí vale sortear outra.
        for _ in 0..<20 {
            do {
                return try ipv4(INADDR_LOOPBACK) { port in
                    try ipv6(in6addr_loopback, port: port) { check($0, local: true) }
                    try ipv6(in6addr_any, port: port) { check($0, local: false) }
                }
            } catch is PortTaken {}
        }
        Issue.record("nenhuma porta livre nas duas famílias")
    }

    @Test func connectedClientDoesNotListen() throws {
        try ipv4(INADDR_LOOPBACK) { port in
            let client = socket(AF_INET, SOCK_STREAM, 0)
            try #require(client >= 0)
            defer { close(client) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
            try bindSocket(client, &address)
            let local = UInt16(bigEndian: address.sin_port)
            address.sin_port = port.bigEndian
            let status = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            try #require(status == 0)
            #expect(!ListeningPorts.collect(pids: [getpid()]).contains { $0.port == local })
        }
    }

    @Test func measuresCollection() {
        let pids = ProcessCollector.collect().map(\.pid)
        let elapsed = ContinuousClock().measure { _ = ListeningPorts.collect(pids: pids) }
        print("Leitura de portas em \(pids.count) processos: \(elapsed)")
    }
}
