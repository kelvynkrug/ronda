import Darwin
import Foundation

public struct CodexConversation: Sendable {
    public let name: String?
    public let isWorking: Bool
    public let lastActivity: Date

    private static let window = 256 * 1024
    private struct Metadata: Decodable {
        struct Payload: Decodable { let id: String; let parent_thread_id: String? }
        let type: String
        let payload: Payload
    }
    private struct Title: Decodable { let id: String; let thread_name: String }
    private struct Event: Decodable {
        struct Payload: Decodable { let type: String }
        let timestamp: String?
        let type: String
        let payload: Payload
    }

    public static func read(_ process: ProcessSample) -> Self? {
        read(process, children: children, lookup: lookup)
    }

    static func read(_ process: ProcessSample, children: (Int32) -> [(pid: Int32, name: String, start: Date)],
                     lookup: (Int32, Date) -> Self?) -> Self? {
        if let own = lookup(process.pid, process.startedAt) { return own }
        // Na instalação pelo npm o Node abre o binário que escreve a conversa.
        for child in children(process.pid) where child.name == "codex" {
            if let conversation = lookup(child.pid, child.start) { return conversation }
        }
        return nil
    }

    private static func children(_ pid: Int32) -> [(pid: Int32, name: String, start: Date)] {
        let capacity = max(0, Int(proc_listchildpids(pid, nil, 0))) + 8
        var pids = [Int32](repeating: 0, count: capacity)
        let count = proc_listchildpids(pid, &pids, Int32(capacity * MemoryLayout<Int32>.stride))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).compactMap { child in
            var buffer = [UInt8](repeating: 0, count: 256)
            let length = proc_name(child, &buffer, 256)
            guard length > 0, String(decoding: buffer.prefix(Int(length)), as: UTF8.self) == "codex",
                  let start = ProcessCollector.startDate(of: child), ProcessCollector.parent(of: child) == pid else { return nil }
            return (child, "codex", start)
        }
    }

    private static let root = NSHomeDirectory() + "/.codex/"

    private static func lookup(_ pid: Int32, _ startedAt: Date) -> Self? {
        let paths = rollouts(pid)
        return paths.isEmpty ? nil : read(paths: paths, startedAt: startedAt, index: root + "session_index.jsonl")
    }

    /// Arquivo da conversa principal deste processo, ou do binário que ele abriu.
    static func transcript(of pid: Int32, startedAt: Date) -> String? {
        guard ProcessCollector.startDate(of: pid) == startedAt else { return nil }
        for paths in ([pid] + children(pid).map(\.pid)).lazy.map(rollouts) where !paths.isEmpty { return paths.first(where: isMain) }
        return nil
    }

    /// As conversas auxiliares dizem de qual outra vieram.
    static func isMain(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: window), let meta = try? JSONDecoder().decode(Metadata.self, from: header.prefix { $0 != 10 }) else { return false }
        return meta.type == "session_meta" && meta.payload.parent_thread_id == nil
    }

    private static func rollouts(_ pid: Int32) -> [String] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 32)
        let capacity = Int32(list.count * stride)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, capacity)
        guard used > 0 else { return [] }
        var paths = Set<String>()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for fd in list.prefix(Int(used) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard path.hasPrefix(root + "sessions/"), path.hasSuffix(".jsonl"), (path as NSString).lastPathComponent.hasPrefix("rollout-") else { continue }
            paths.insert(path)
        }
        return paths.sorted()
    }

    static func read(paths: [String], startedAt: Date, index: String) -> Self? {
        var latest: Date?, main: String?, working = false
        let decoder = JSONDecoder()
        for path in paths {
            guard let file = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? file.close() }
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0 else { continue }
            let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
            let offset = max(0, Int(info.st_size) - window)
            do {
                try file.seek(toOffset: UInt64(offset))
                let tail = try file.read(upToCount: window) ?? Data()
                latest = max(latest ?? startedAt, modified)
                if !working { working = isActive(tail, truncated: offset > 0, modified: modified, startedAt: startedAt) }
                // Só a primeira linha identifica a conversa principal entre as auxiliares.
                guard main == nil else { continue }
                let header: Data
                if offset == 0 { header = tail }
                else {
                    try file.seek(toOffset: 0)
                    header = try file.read(upToCount: window) ?? Data()
                }
                if let meta = try? decoder.decode(Metadata.self, from: header.prefix { $0 != 10 }),
                   meta.type == "session_meta", meta.payload.parent_thread_id == nil { main = meta.payload.id }
            } catch { continue }
        }
        guard let latest else { return nil }
        var name: String?
        if let main, !main.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: index), options: .mappedIfSafe) {
            let key = Data(main.utf8)
            var end = data.endIndex
            let newline = Data([10])
            while let hit = data.range(of: key, options: .backwards, in: 0..<end) {
                let start = data.range(of: newline, options: .backwards, in: 0..<hit.lowerBound)?.upperBound ?? 0
                let stop = data.range(of: newline, in: hit.upperBound..<end)?.lowerBound ?? end
                let line = data[start..<stop]
                end = start
                if let title = try? decoder.decode(Title.self, from: line), title.id == main {
                    name = title.thread_name
                    break
                }
            }
        }
        return Self(name: name, isWorking: working, lastActivity: latest)
    }

    private static func isActive(_ tail: Data, truncated: Bool, modified: Date, startedAt: Date) -> Bool {
        let marker = Data(#""type":"event_msg","payload":{"type":""#.utf8)
        for line in tail.split(separator: 10).reversed() {
            guard !truncated || line.startIndex != tail.startIndex,
                  let match = line.prefix(300).range(of: marker),
                  let end = line[match.upperBound...].prefix(30).firstIndex(of: 34) else { continue }
            let kind = String(decoding: line[match.upperBound..<end], as: UTF8.self)
            guard ["task_started", "task_complete", "turn_aborted"].contains(kind),
                  let event = try? JSONDecoder().decode(Event.self, from: line), event.type == "event_msg", event.payload.type == kind else { continue }
            guard kind == "task_started" else { return false }
            let time = event.timestamp.flatMap {
                (try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date($0, strategy: .iso8601))
            }
            return (time ?? modified) >= startedAt
        }
        // Um turno longo pode ter empurrado o início para fora da janela.
        return truncated && modified >= startedAt
    }
}
