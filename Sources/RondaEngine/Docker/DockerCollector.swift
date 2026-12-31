import Foundation

public enum DockerCollector {
    struct ContainerRow: Decodable, Equatable, Sendable {
        var id: String
        var name: String
        var project: String
        var workingDir: String
        var supabaseDir: String
        var ports: String?
    }

    struct Usage: Equatable, Sendable {
        var memoryBytes: UInt64
        var cpuPercent: Double
    }

    // Rótulos pedidos um a um: a lista do `docker ps` vem separada por vírgula, e valor de rótulo pode ter vírgula.
    private static let rowTemplate = """
        {"id":{{json .ID}},"ports":{{json .Ports}},"name":{{json .Names}},"project":{{json (.Label "com.docker.compose.project")}},\
        "workingDir":{{json (.Label "com.docker.compose.project.working_dir")}},\
        "supabaseDir":{{json (.Label "com.supabase.cli.workdir")}}}
        """

    /// Containers no ar, sem o consumo, que é a parte lenta de ler.
    struct Inventory: Sendable, Equatable {
        var rows: [ContainerRow]
        var starts: [String: Date]
        /// Criados com `--rm`: somem ao parar.
        var temporary: Set<String> = []

        func stacks(usage: [String: Usage]) -> [DockerStack] {
            DockerCollector.group(rows: rows, usage: usage, starts: starts, temporary: temporary)
        }
    }

    /// `nil` quando o Docker não está instalado ou não está rodando.
    static func inventory(shell: Shell) async -> Inventory? {
        guard let ps = try? await shell.run(.docker, ["ps", "--format", rowTemplate], timeout: 8), ps.ok else { return nil }
        let rows = parseRows(ps.text)
        guard !rows.isEmpty else { return Inventory(rows: [], starts: [:]) }
        // Container que some no meio faz o comando falhar, mas a saída dos demais continua válida.
        let inspect = try? await shell.run(.docker, ["inspect", "--format", "{{.Id}} {{.State.StartedAt}} {{.HostConfig.AutoRemove}}"] + rows.map(\.id), timeout: 8)
        let text = inspect?.text ?? ""
        return Inventory(rows: rows, starts: parseStarts(text), temporary: Set(text.split(whereSeparator: \.isNewline).filter { $0.hasSuffix(" true") }.map { String($0.prefix { $0 != " " }.prefix(12)) }))
    }

    static func usage(of inventory: Inventory, shell: Shell) async -> [String: Usage] {
        guard !inventory.rows.isEmpty else { return [:] }
        let stats = try? await shell.run(.docker, ["stats", "--no-stream", "--format", "{{json .}}"] + inventory.rows.map(\.id), timeout: 15)
        return parseStats(stats?.text ?? "")
    }

    /// Consumo contínuo. Uma leitura avulsa leva cerca de 2 s, lenta demais para repetir com o popover aberto.
    static func liveUsage(shell: Shell) -> AsyncStream<String> { shell.lines(.docker, ["stats", "--format", "{{json .}}"]) }

    public static func collect(shell: Shell) async -> [DockerStack]? {
        guard let inventory = await inventory(shell: shell) else { return nil }
        return inventory.stacks(usage: await usage(of: inventory, shell: shell))
    }

    static func parseRows(_ text: String) -> [ContainerRow] {
        text.split(whereSeparator: \.isNewline).compactMap { try? JSONDecoder().decode(ContainerRow.self, from: Data($0.utf8)) }
    }

    private static func publishedPorts(_ text: String) -> [UInt16] {
        var result = Set<UInt16>()
        for entry in text.split(separator: ",") {
            guard let match = entry.wholeMatch(of: #/\s*.+:([0-9]+)(?:-([0-9]+))?->[0-9]+(?:-[0-9]+)?\/tcp\s*/#),
                  let first = UInt16(match.1), first > 0, let last = UInt16(match.2 ?? match.1), last >= first else { continue }
            result.formUnion(first...last)
        }
        return result.sorted()
    }

    /// Aceita a saída única e a contínua, que intercala códigos ANSI de limpar a tela.
    static func parseStats(_ text: String) -> [String: Usage] {
        struct Row: Decodable { var ID: String; var MemUsage: String; var CPUPerc: String }
        var result: [String: Usage] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let start = line.firstIndex(of: "{"), let end = line.lastIndex(of: "}"), start < end,
                  let row = try? JSONDecoder().decode(Row.self, from: Data(line[start...end].utf8)),
                  let used = row.MemUsage.split(separator: "/").first.flatMap({ parseBytes(String($0)) }) else { continue }
            result[row.ID] = Usage(memoryBytes: used, cpuPercent: Double(row.CPUPerc.dropLast()) ?? 0)
        }
        return result
    }

    static func parseStarts(_ text: String) -> [String: Date] {
        let formatter = ISO8601DateFormatter()
        var result: [String: Date] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            guard parts.count >= 2 else { continue }
            // O Docker devolve nanossegundos, que o formatador não lê.
            let seconds = parts[1].split(separator: ".").first.map(String.init) ?? ""
            result[String(parts[0].prefix(12))] = formatter.date(from: seconds.hasSuffix("Z") ? seconds : seconds + "Z")
        }
        return result
    }

    static func parseBytes(_ text: String) -> UInt64? {
        let value = text.trimmingCharacters(in: .whitespaces)
        let digits = value.prefix { $0.isNumber || $0 == "." }
        let units: [String: Double] = [
            "B": 1, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12,
            "KiB": 1024, "MiB": 1_048_576, "GiB": 1_073_741_824, "TiB": 1_099_511_627_776,
        ]
        guard let number = Double(digits), let unit = units[String(value.dropFirst(digits.count))] else { return nil }
        return UInt64(number * unit)
    }

    static func group(rows: [ContainerRow], usage: [String: Usage], starts: [String: Date], temporary: Set<String> = []) -> [DockerStack] {
        // Container avulso, sem compose, vira uma stack com o próprio nome.
        Dictionary(grouping: rows) { $0.project.isEmpty ? $0.name : $0.project }.map { name, rows in
            DockerStack(
                name: name,
                path: rows.lazy.map { $0.workingDir.isEmpty ? $0.supabaseDir : $0.workingDir }.first { !$0.isEmpty },
                containers: rows.map { row in
                    let use = usage[row.id]
                    return DockerContainer(
                        id: row.id, name: row.name, startedAt: starts[row.id],
                        memoryBytes: use?.memoryBytes, cpuPercent: use?.cpuPercent, isTemporary: temporary.contains(row.id),
                        ports: publishedPorts(row.ports ?? "")
                    )
                }.sorted { ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0) }
            )
        }.sorted { $0.memoryBytes > $1.memoryBytes }
    }
}
