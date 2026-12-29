import Foundation

public enum DockerCollector {
    struct ContainerRow: Decodable, Equatable {
        var id: String
        var name: String
        var project: String
        var workingDir: String
        var supabaseDir: String
    }

    struct Usage: Equatable, Sendable {
        var memoryBytes: UInt64
        var cpuPercent: Double
    }

    // Rótulos pedidos um a um: a lista do `docker ps` vem separada por vírgula, e valor de rótulo pode ter vírgula.
    private static let rowTemplate = """
        {"id":{{json .ID}},"name":{{json .Names}},"project":{{json (.Label "com.docker.compose.project")}},\
        "workingDir":{{json (.Label "com.docker.compose.project.working_dir")}},\
        "supabaseDir":{{json (.Label "com.supabase.cli.workdir")}}}
        """

    /// `nil` quando o Docker não está instalado ou não está rodando.
    public static func collect(shell: Shell) async -> [DockerStack]? {
        guard let ps = try? await shell.run(.docker, ["ps", "--format", rowTemplate], timeout: 8), ps.ok else { return nil }
        let rows = parseRows(ps.text)
        guard !rows.isEmpty else { return [] }
        let ids = rows.map(\.id)
        async let stats = shell.run(.docker, ["stats", "--no-stream", "--format", "{{json .}}"] + ids, timeout: 15)
        async let inspect = shell.run(.docker, ["inspect", "--format", "{{.Id}} {{.State.StartedAt}}"] + ids, timeout: 8)
        // Container que some no meio faz os comandos falharem, mas a saída dos demais continua válida.
        let usage = parseStats((try? await stats)?.text ?? "")
        let starts = parseStarts((try? await inspect)?.text ?? "")
        return group(rows: rows, usage: usage, starts: starts)
    }

    static func parseRows(_ text: String) -> [ContainerRow] {
        text.split(whereSeparator: \.isNewline).compactMap { try? JSONDecoder().decode(ContainerRow.self, from: Data($0.utf8)) }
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
            guard parts.count == 2 else { continue }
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

    static func group(rows: [ContainerRow], usage: [String: Usage], starts: [String: Date]) -> [DockerStack] {
        // Container avulso, sem compose, vira uma stack com o próprio nome.
        Dictionary(grouping: rows) { $0.project.isEmpty ? $0.name : $0.project }.map { name, rows in
            DockerStack(
                name: name,
                path: rows.lazy.map { $0.workingDir.isEmpty ? $0.supabaseDir : $0.workingDir }.first { !$0.isEmpty },
                containers: rows.map { row in
                    let use = usage[row.id]
                    return DockerContainer(
                        id: row.id, name: row.name, startedAt: starts[row.id],
                        memoryBytes: use?.memoryBytes ?? 0, cpuPercent: use?.cpuPercent ?? 0
                    )
                }.sorted { $0.memoryBytes > $1.memoryBytes }
            )
        }.sorted { $0.memoryBytes > $1.memoryBytes }
    }
}
