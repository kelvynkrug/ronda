import Foundation

/// Um dos mostradores do topo, já com os textos.
public struct Meter: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable { case memory, cpu, gpu, disk }

    public var kind: Kind
    /// De 0 a 100. `nil` enquanto não há leitura.
    public var percent: Double?
    public var title: String
    public var caption: String
    /// Como está agora, em poucas palavras.
    public var status: String
    /// O que a medida quer dizer e no que ela afeta.
    public var info: String
    public var detail: String?
    /// Grau usado na cor. Só passa da porcentagem quando o macOS já acusa falta de memória.
    public var severity: Double

    public var id: Kind { kind }
}

extension Snapshot {
    var gauges: [Meter] {
        let apps = apps.map { (name: $0.name, memory: $0.memoryBytes, cpu: $0.cpuPercent ?? 0) }
        let items = projects.flatMap { project in
            project.sessions.map { (name: $0.displayName, memory: $0.memoryBytes, cpu: $0.cpuPercent ?? 0) }
                + project.stacks.map { (name: $0.name, memory: $0.memoryBytes, cpu: $0.cpuPercent / Double(max(load.cores, 1))) }
        } + apps
        func top(_ prefix: String, _ names: [String]) -> String? { names.isEmpty ? nil : prefix + names.joined(separator: ", ") }
        let heavy = items.sorted { $0.memory > $1.memory }.prefix(3).map { "\($0.name) (\(Format.size($0.memory)))" }
        let busy = items.filter { $0.cpu >= 1 }.sorted { $0.cpu > $1.cpu }.prefix(3).map { "\($0.name) (\(Format.percent($0.cpu)))" }
        return [memoryGauge(top("Quem mais pesa: ", heavy)), cpuGauge(top("Quem mais usa: ", busy)), gpuGauge, diskGauge]
    }

    private func memoryGauge(_ culprits: String?) -> Meter {
        let percent = memory.totalBytes > 0 && memory.usedBytes > 0 ? min(100, Double(memory.usedBytes) / Double(memory.totalBytes) * 100) : nil
        let (status, floor): (String, Double) = switch memory.pressure {
        case .normal: ("Pressão normal", 0)
        case .warning: ("Pressão alta", 82)
        case .critical: ("Pressão crítica", 100)
        case .unknown: ("Pressão desconhecida", 0)
        }
        let swap = memory.swapUsedBytes > 0 ? "\(Format.size(memory.swapUsedBytes)) já foram para o disco. " : ""
        return Meter(
            kind: .memory, percent: percent, title: "Memória", caption: Format.size(memory.usedBytes), status: status,
            info: "O que os programas ocupam agora, de \(Format.size(memory.totalBytes)). Quando falta, o Mac usa o disco no lugar e tudo fica mais lento. A soma dos itens passa deste número, porque inclui o que está comprimido ou foi para o disco.",
            detail: swap + (culprits ?? ""), severity: max(percent ?? 0, floor)
        )
    }

    private func cpuGauge(_ culprits: String?) -> Meter {
        Meter(
            kind: .cpu, percent: load.cpuPercent, title: "CPU", caption: Format.count(load.cores, "núcleo", "núcleos"),
            status: Self.effort(load.cpuPercent),
            info: "Quanto os \(load.cores) núcleos trabalham juntos. Pico curto é normal. Alta por vários minutos esquenta, liga a ventoinha e gasta bateria.",
            detail: culprits, severity: load.cpuPercent ?? 0
        )
    }

    private var gpuGauge: Meter {
        Meter(
            kind: .gpu, percent: load.gpuPercent, title: "GPU", caption: load.chip ?? "vídeo", status: Self.effort(load.gpuPercent),
            info: "O processador de vídeo. Sobe com vídeo, animação e modelo de IA local. Alta constante deixa a tela menos fluida e gasta bateria.",
            detail: "O macOS não informa o uso por programa.", severity: load.gpuPercent ?? 0
        )
    }

    private var diskGauge: Meter {
        let percent: Double? = if let total = load.diskTotalBytes, let free = load.diskFreeBytes, total > 0 {
            Double(total - min(free, total)) / Double(total) * 100
        } else { nil }
        let trees = projects.reduce(0) { $0 + $1.diskBytes }
        let status = switch percent { case nil: "Sem leitura"; case let used? where used >= 90: "Quase cheio"; case let used? where used >= 80: "Enchendo"; default: "Espaço de sobra" }
        return Meter(
            kind: .disk, percent: percent, title: "Disco", caption: load.diskFreeBytes.map { Format.diskSize($0) + " livres" } ?? "sem leitura", status: status,
            info: "Espaço ocupado" + (load.diskTotalBytes.map { ", de " + Format.diskSize($0) } ?? "") + ". Com menos de 10% livre o Mac perde desempenho e as atualizações falham.",
            detail: trees > 0 ? "Worktrees ocupam \(Format.size(trees))." : nil, severity: percent ?? 0
        )
    }

    private static func effort(_ percent: Double?) -> String {
        switch percent { case nil: "Medindo"; case let value? where value >= 85: "No limite"; case let value? where value >= 50: "Trabalhando bastante"; default: "Folgada" }
    }
}
