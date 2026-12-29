import Foundation
import RondaEngine

enum Table {
    static func render(_ s: Snapshot) -> String {
        var lines = ["\(size(s.memory.usedBytes)) em uso de \(size(s.memory.totalBytes)), swap \(size(s.memory.swapUsedBytes)), pressão \(pressure(s.memory.pressure))"]
        for project in s.projects {
            let disk = project.diskBytes > 0 ? ", \(size(project.diskBytes)) em disco" : ""
            lines += ["", "\(project.name)  \(size(project.memoryBytes))\(disk)"]
            for k in project.stacks {
                lines.append(row("stack", k.name, k.memoryBytes, "\(k.containers.count) containers, CPU \(Int(k.cpuPercent))%, \(age(k.startedAt, s))"))
            }
            for a in project.sessions {
                let activity = a.lastActivity.map { ", atividade há \(elapsed($0, s))" } ?? ""
                lines.append(row(a.agent.rawValue, a.name ?? "pid \(a.pid)", a.memoryBytes, "\(a.status ?? "sem detalhes"), aberta há \(elapsed(a.startedAt, s))\(activity)"))
            }
            for w in project.worktrees {
                var detail = state(w.state)
                if let reason = w.reason { detail += ": \(reason)" }
                if w.looseFiles > 0 { detail += ", \(w.looseFiles) arquivos soltos" }
                if w.processesInside > 0 { detail += ", \(w.processesInside) processos dentro" }
                if !w.ignoredFiles.isEmpty { detail += ", \(w.ignoredFiles.count) ignorados" }
                lines.append(row("worktree", w.branch ?? (w.path as NSString).lastPathComponent, w.diskBytes, detail))
            }
        }
        if !s.repeatedCommands.isEmpty {
            lines += ["", "Repetidos entre sessões"]
            lines += s.repeatedCommands.map { row("mcp", $0.name, $0.memoryBytes, "\($0.copies) cópias em \($0.sessionPids.count) sessões") }
        }
        if !s.orphans.isEmpty {
            lines += ["", "Órfãos"]
            lines += s.orphans.map { row("processo", $0.name, $0.memoryBytes, "pid \($0.pid), há \(elapsed($0.startedAt, s)), em \($0.cwd ?? "?")") }
        }
        if !s.warnings.isEmpty { lines += ["", "Avisos"] + s.warnings.map { "  " + $0 } }
        return lines.joined(separator: "\n")
    }

    private static func row(_ kind: String, _ name: String, _ bytes: UInt64?, _ detail: String) -> String {
        "  " + pad(kind, 9) + pad(name, 38) + pad(bytes.map(size) ?? "?", 9) + detail
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        let cut = text.count >= width ? String(text.prefix(width - 2)) + "…" : text
        return cut + String(repeating: " ", count: width - cut.count)
    }

    private static func size(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1000 ? String(format: "%.1f GB", locale: Locale(identifier: "pt_BR"), mb / 1024) : "\(Int(mb.rounded())) MB"
    }

    private static func elapsed(_ date: Date, _ s: Snapshot) -> String {
        let minutes = max(0, Int(s.generatedAt.timeIntervalSince(date) / 60))
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 1440 ? "\(minutes / 60) h" : "\(minutes / 1440) d \(minutes % 1440 / 60) h"
    }

    private static func age(_ date: Date?, _ s: Snapshot) -> String { date.map { "no ar há \(elapsed($0, s))" } ?? "sem horário de início" }

    private static func pressure(_ p: SystemMemory.Pressure) -> String {
        switch p { case .normal: "normal"; case .warning: "alta"; case .critical: "crítica"; case .unknown: "desconhecida" }
    }

    private static func state(_ state: WorktreeState) -> String {
        switch state {
        case .dead: "morta"
        case .doneInUse: "concluída, em uso"
        case .empty: "vazia"
        case .uncommitted: "trabalho sem commit"
        case .alive: "viva"
        case .unknown: "desconhecida"
        }
    }
}
