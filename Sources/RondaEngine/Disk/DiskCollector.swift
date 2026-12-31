import Foundation

struct DiskCollector: Sendable {
    let shell: Shell
    let usage: DiskUsage
    var xcrun = "/usr/bin/xcrun"
    var home = NSHomeDirectory()
    /// Onde ficam os projetos que podem pedir uma imagem.
    var folders = ProjectFolders(fixed: [])

    func read(_ source: DiskInventory.Source, fresh: Bool) async -> [DiskItem]? {
        switch source {
        case .simulators: await simulators()
        case .images: await images()
        case .npm: await npm(fresh: fresh)
        case .runtimes: await runtimes()
        case .trash: await trash(fresh: fresh)
        }
    }

    // MARK: simuladores

    private struct DeviceList: Decodable {
        struct Device: Decodable {
            var udid: String, name: String, state: String
            var dataPathSize: UInt64?, logPathSize: UInt64?, lastUsedAt: String?, dataPath: String?

            /// A data do sistema é a de quando ele ligou. O registro do aparelho muda de novo ao desligar.
            var lastUse: Date? {
                guard let started = lastUsedAt.flatMap({ try? Date($0, strategy: .iso8601) }) else { return nil }
                let record = dataPath.map { ($0 as NSString).deletingLastPathComponent + "/device.plist" }
                let changed = record.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
                return max(started, changed ?? started)
            }
        }
        var devices: [String: [Device]]
    }

    func simulators() async -> [DiskItem]? {
        guard let list: DeviceList = await simctl(["list", "devices", "-j"]) else { return nil }
        return list.devices.flatMap { runtime, devices in
            devices.map { device in
                DiskItem(
                    kind: .simulator(udid: device.udid), name: device.name, version: "\(Self.version(runtime)), \(device.udid.prefix(4))",
                    bytes: device.dataPathSize.map { $0 + (device.logPathSize ?? 0) },
                    date: device.lastUse, isRunning: device.state != "Shutdown"
                )
            }
        }.sorted { a, b in a.date == b.date ? Self.heavier(a, b) : (a.date ?? .distantFuture) < (b.date ?? .distantFuture) }
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4` vira `iOS 27.2`.
    static func version(_ runtime: String) -> String {
        let parts = (runtime.split(separator: ".").last ?? "").split(separator: "-")
        return ([parts.first.map(String.init) ?? "", parts.dropFirst().prefix { Int($0) != nil }.joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private struct Runtime: Decodable { var identifier: String, version: String, build: String, sizeBytes: UInt64?, lastUsedAt: String?, platformIdentifier: String? }

    func runtimes() async -> [DiskItem]? {
        guard let list: [String: Runtime] = await simctl(["runtime", "list", "-j"]) else { return nil }
        return list.values.map {
            DiskItem(
                kind: .runtime(id: $0.identifier), name: "\($0.platformIdentifier == "com.apple.platform.iphonesimulator" ? "iOS" : "Sistema") \($0.version)", version: $0.build,
                bytes: $0.sizeBytes, date: $0.lastUsedAt.flatMap { try? Date($0, strategy: .iso8601) }
            )
        }.sorted(by: Self.heavier)
    }

    private func simctl<T: Decodable>(_ arguments: [String]) async -> T? {
        guard let result = try? await shell.run(path: xcrun, ["simctl"] + arguments, timeout: 30), result.ok else { return nil }
        return try? JSONDecoder().decode(T.self, from: result.stdout)
    }

    // MARK: Docker

    struct ImageLine: Decodable {
        var id: String, repository: String, tag: String, containers: String, size: String, uniqueSize: String, createdAt: String
        enum CodingKeys: String, CodingKey {
            case id = "ID", repository = "Repository", tag = "Tag", containers = "Containers", size = "Size", uniqueSize = "UniqueSize", createdAt = "CreatedAt"
        }
    }

    private func images() async -> [DiskItem]? {
        guard let result = try? await shell.run(.docker, ["system", "df", "-v", "--format", "{{json .Images}}"], timeout: 60), result.ok,
              let lines = try? JSONDecoder().decode([ImageLine].self, from: result.stdout) else { return nil }
        var found = Self.leftovers(lines)
        async let projects = folders.imageDemand()
        let pulled = await pullDates(found)
        let asked = await projects
        for index in found.indices {
            guard case .image(let id, let references) = found[index].kind else { continue }
            found[index].date = pulled[id]
            found[index].demand = asked.demand(for: references)
        }
        return found
    }

    /// O Docker não guarda o último uso. O mais perto disso é quando a imagem chegou aqui.
    private func pullDates(_ items: [DiskItem]) async -> [String: Date] {
        let ids = items.compactMap { if case .image(let id, _) = $0.kind { id } else { nil } }
        guard !ids.isEmpty, let result = try? await shell.run(.docker, ["image", "inspect", "--format", "{{.Id}} {{json .Metadata.LastTagTime}}"] + ids) else { return [:] }
        return result.text.split(whereSeparator: \.isNewline).reduce(into: [:]) { dates, line in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let date = try? Date(parts[1].filter { $0 != "\"" }.replacing(/\.\d+/, with: ""), strategy: .iso8601), date.timeIntervalSince1970 > 0 else { return }
            dates[String(parts[0])] = date
        }
    }

    /// Imagens que nenhum container usa, nem parado. A criada por último de cada nome fica de fora:
    /// quem derruba a stack removendo os containers, como o Supabase, volta a precisar dela.
    static func leftovers(_ lines: [ImageLine]) -> [DiskItem] {
        let named = Dictionary(grouping: lines.filter { $0.repository != "<none>" }, by: \.repository)
        let newest = Set(named.values.compactMap { $0.max { (created($0) ?? .distantPast) < (created($1) ?? .distantPast) }?.id })
        let unused = Dictionary(grouping: lines, by: \.id).filter { $0.value.allSatisfy { $0.containers == "0" } }
        return unused.filter { !newest.contains($0.key) && created($0.value[0]) != nil }.map { id, lines in
            let lines = lines.sorted { ($0.repository, $0.tag) < ($1.repository, $1.tag) }
            let references = lines.filter { $0.repository != "<none>" && $0.tag != "<none>" }.map { "\($0.repository):\($0.tag)" }.sorted(), line = lines[0]
            return DiskItem(
                kind: .image(id: id, references: references),
                name: line.repository == "<none>" ? "Imagem sem nome" : (line.repository as NSString).lastPathComponent, version: line.tag == "<none>" ? nil : line.tag,
                bytes: bytes(line.uniqueSize) ?? bytes(line.size)
            )
        }.sorted(by: heavier)
    }

    private static func created(_ line: ImageLine) -> Date? {
        // "2026-12-22 16:48:46 -0300 -03"
        let text = line.createdAt.split(separator: " ").prefix(3).joined(separator: " "), format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        // Há ferramentas que carimbam 1970 ou 1980 em tudo, e aí a data não diz qual é a mais nova.
        return format.date(from: text).flatMap { $0.timeIntervalSince1970 > 946_684_800 ? $0 : nil }
    }

    /// "227.7MB", na conta do Docker, em que 1 MB é um milhão de bytes.
    static func bytes(_ text: String) -> UInt64? {
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("B", 1)]
        guard let (unit, scale) = units.first(where: { text.hasSuffix($0.0) }), let value = Double(text.dropLast(unit.count).trimmingCharacters(in: .whitespaces)), value >= 0 else { return nil }
        return UInt64(value * scale)
    }

    // MARK: pastas

    private func npm(fresh: Bool) async -> [DiskItem]? {
        let folder = home + "/.npm"
        guard FileManager.default.fileExists(atPath: folder + "/_cacache") else { return [] }
        guard let bytes = await usage.size(of: folder + "/_cacache", fresh: fresh) else { return nil }
        return [DiskItem(kind: .npmCache(path: folder), name: "Cache do npm", bytes: bytes)]
    }

    private func trash(fresh: Bool) async -> [DiskItem] {
        let folder = home + "/.Trash"
        // Sem permissão o `du` responde zero, que pareceria uma Lixeira vazia.
        let canRead = (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil
        return [DiskItem(kind: .trash(path: folder), name: "Lixeira", bytes: canRead ? await usage.size(of: folder, fresh: fresh) : nil)]
    }

    private static func heavier(_ a: DiskItem, _ b: DiskItem) -> Bool { (a.bytes ?? 0, b.id) > (b.bytes ?? 0, a.id) }
}
