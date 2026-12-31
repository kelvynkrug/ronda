import Foundation
import RondaEngine

/// O que vai para o celular. Tudo já em texto, e nada além do que a tela mostra.
struct PanelState: Encodable, Equatable {
    struct Memory: Encodable, Equatable {
        var used: String
        /// "41,3 de 48 GB".
        var usage: String
        /// De 0 a 1.
        var share: Double
        var level: String
        var text: String
    }

    struct Section: Encodable, Equatable {
        var id: String
        var size: String?
        /// Fatia da memória do Mac, de 0 a 1.
        var share: Double
        var rows: [Row]
    }

    struct Row: Encodable, Equatable {
        struct Action: Encodable, Equatable { var title: String; var isFull: Bool }
        struct Undo: Encodable, Equatable { var id: UUID; var title: String }
        struct Activity: Encodable, Equatable {
            var kind: String
            var text: String
            var question: UUID?
            var undo: Undo?
        }

        var id: String
        var title: String
        var detail: String
        var size: String?
        var presence: String?
        var isGrowing: Bool
        var action: Action?
        var activity: Activity?
    }

    struct Part: Encodable, Equatable { var id: String; var title: String; var detail: String; var size: String? }
    struct Open: Encodable, Equatable { var row: Row; var help: String?; var parts: [Part] }

    var memory: Memory?
    var cpu: String?
    var sections: [Section] = []
    var open: Open?
}

@MainActor extension PanelState {
    init(_ board: PhoneBoard?, _ monitor: RondaMonitor, opened: String?) {
        guard let board else { return }
        let total = Double(max(board.memory.totalBytes, 1))
        let (level, text) = switch board.memory.pressure {
        case .normal: ("normal", "Memória com folga")
        case .warning: ("warning", "Memória sob pressão")
        case .critical: ("critical", "Memória no limite")
        case .unknown: ("unknown", "Memória")
        }
        memory = Memory(used: Format.size(board.memory.usedBytes), usage: "\(Format.gigabytes(board.memory.usedBytes)) de \(Int((total / 1_073_741_824).rounded())) GB", share: min(1, Double(board.memory.usedBytes) / total), level: level, text: text)
        cpu = board.cpuPercent.map(Format.percent)
        sections = PhoneBoard.Section.allCases.map { section in
            let bytes = board.bytes(in: section)
            return Section(id: section.rawValue, size: bytes > 0 ? Format.size(bytes) : nil, share: min(1, Double(bytes) / total), rows: board.items(in: section).map { Row($0, monitor) })
        }
        if let item = board.items.first(where: { $0.id == opened }) {
            open = Open(row: Row(item, monitor), help: item.row.help, parts: monitor.parts(of: item.id).map { Part(id: $0.id, title: $0.title, detail: $0.detail, size: $0.value(.memory)) })
        }
    }
}

@MainActor private extension PanelState.Row {
    init(_ item: PhoneBoard.Item, _ monitor: RondaMonitor) {
        let row = item.row
        id = row.id
        title = row.title
        detail = row.detail + (item.project.flatMap { $0 == row.title ? nil : " · \($0)" } ?? "")
        size = row.value(.memory)
        presence = switch row.presence { case .online: "online"; case .paused: "paused"; case .offline: "offline"; case nil: nil }
        isGrowing = row.isGrowing
        action = row.action.map { Action(title: $0.title, isFull: $0.isRecommended) }
        activity = switch monitor.activities[row.id] {
        // A pergunta aberta no popover é de quem está no Mac.
        case .confirming(let text): monitor.phoneQuestion(on: row.id).map { Activity(kind: "question", text: text, question: $0) }
        case .running(let text): Activity(kind: "running", text: text)
        case .done(let text, let entry): Activity(kind: "done", text: text, undo: entry.flatMap { entry in entry.undo.label.map { Undo(id: entry.id, title: $0 + (entry.undo.opensOnMac ? " no Mac" : "")) } })
        case .failed(let text): Activity(kind: "failed", text: text.prefix(1).uppercased() + text.dropFirst())
        case .note(let text): Activity(kind: "note", text: text)
        case nil: nil
        }
    }
}

/// Pedido do celular. A lista é fechada, e a linha vem pelo id: nunca caminho, pid nem comando.
struct Command: Decodable {
    enum Kind: String, Decodable { case act, confirm, cancel, undo, open }

    /// Repetido pela rede ruim, o pedido não roda duas vezes.
    var id: UUID
    var kind: Kind
    var row: String?
    /// Rótulo do botão que estava na tela.
    var seen: String?
    var question: UUID?
    var entry: UUID?
}

struct Reply: Encodable, Equatable {
    var ok = true
    var text: String?

    static let changed = Reply(ok: false, text: "Isso mudou no Mac. Confira de novo.")
}
