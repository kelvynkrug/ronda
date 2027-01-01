import Foundation
import RondaEngine

/// Onde o celular está. Ele manda o lugar inteiro a cada troca, então nada se perde quando o Mac o esquece.
struct Place: Codable, Equatable {
    enum Tab: String, Codable { case home, all, disk, talk, more }

    var tab = Tab.home
    /// Detalhes abertos, de fora para dentro.
    var open: [String] = []
    var grouping = Arrangement.Grouping.project
    var order = Arrangement.Order.memory

    static let rules = "regras", folders = "pastas"
}

/// O que vai para o celular: a aba e o detalhe que ele tem à vista. Tudo já em texto, com o que está à vista ou a um toque na mesma aba. Os ids levam caminho e pid, e não aparecem.
struct PanelState: Encodable {
    struct Row: Encodable {
        struct Action: Encodable {
            /// `end` age, `see` explica, `mac` abre algo lá, `open` mostra o detalhe.
            enum Kind: String, Encodable { case end, see, mac, open }
            var title: String
            var kind: Kind
            var isFull: Bool
        }
        var id: String
        var title: String
        var detail: String
        var size: String?
        var presence: String?
        var isGrowing: Bool
        var opens: Bool
        var action: Action?
        /// Rótulo da lixeira ao lado do botão.
        var trash: String?
        /// "Manter" ou "Listar", nos órfãos.
        var keep: String?
        var activity: Activity?
    }

    struct Undo: Encodable { var id: UUID; var title: String }
    struct Activity: Encodable {
        var kind: String
        var text: String
        var question: UUID?
        var confirm: String?
        var undo: Undo?
    }

    /// Lote numa linha.
    struct Offer: Encodable {
        var id: String
        var title: String
        var text: String
        var phase: String
        var button: String
        var isFull: Bool
    }

    struct Home: Encodable {
        struct Memory: Encodable {
            var used: String
            /// "41,3 de 48 GB".
            var usage: String
            /// De 0 a 1.
            var share: Double
            var level: String
            var text: String
        }
        struct Section: Encodable {
            var id: String
            var size: String?
            /// Fatia da memória do Mac, de 0 a 1.
            var share: Double
            var rows: [Row]
        }
        var memory: Memory
        var cpu: String?
        var sweep: Offer?
        var sections: [Section]
    }

    struct Choice: Encodable { var id: String; var title: String }

    struct All: Encodable {
        struct Gauge: Encodable {
            var id: String
            var title: String
            var percent: Double?
            var value: String
            var caption: String
            var status: String
            var info: String
            var detail: String?
            var severity: Double
            var trend: [Double]
            var since: String?
        }
        struct Group: Encodable {
            var id: String
            var title: String
            var weight: String
            var notice: String?
            var isSafe: Bool
            var presence: String?
            var hasPending: Bool
            var tasks: [Offer]
            var closing: Offer?
            var rows: [Row]
            var quiet: [Row]
            var quietTitle: String
        }
        struct List: Encodable {
            var id: String
            var title: String
            var weight: String
            var note: String?
            var rows: [Row]
            var kept: [Row] = []
        }
        var gauges: [Gauge]
        var groupings: [Choice]
        var orders: [Choice]
        var sweep: Offer?
        var cards: [Offer]
        var groups: [Group]
        var lists: [List]
    }

    struct Disk: Encodable {
        struct Section: Encodable {
            var id: String
            var title: String
            var size: String
            var notice: String?
            var note: String
            var rows: [Row]
            var aside: [Row]
            var asideTitle: String
        }
        var isReading: Bool
        var note: String
        var warning: String?
        var single: [Row]
        var sections: [Section]
    }

    struct Talk: Encodable {
        struct Rule: Encodable { var title: String; var text: String; var isApplied: Bool; var canUndo: Bool }
        struct Card: Encodable { var row: Row?; var batch: Offer?; var reason: String? }
        struct Turn: Encodable {
            var id: Int
            var question: String
            var state: String
            var text: String
            var rule: Rule?
            var cards: [Card] = []
            /// O que as respostas antigas sugeriram, já sem botão.
            var past: String?
            /// "Respondido há 12 min", quando o motivo já pode não valer.
            var old: String?
            var provider: String?
        }
        var isThinking: Bool
        var starters: [String]
        var privacy: String
        var turns: [Turn]
    }

    struct More: Encodable {
        struct Day: Encodable { var share: Double; var isOver: Bool; var date: String; var text: String }
        struct Metric: Encodable { var note: String; var days: [Day] }
        struct Entry: Encodable { var id: String; var title: String; var text: String; var state: String; var undo: Undo?; var activity: Activity? }
        var metric: Metric?
        /// `nil` quando o arquivo não pôde ser lido.
        var history: [Entry]?
        var rules: String
        var folders: String
    }

    struct Detail: Encodable {
        struct Line: Encodable { var title: String; var text: String }
        struct Story: Encodable { var lines: [Line]; var note: String?; var folder: String?; var branch: String? }
        struct Tabs: Encodable { var title: String; var note: String?; var rows: [Row] }
        struct Pieces: Encodable { var title: String; var rows: [Row] }
        struct Batch: Encodable {
            struct Step: Encodable { var id: String; var title: String; var detail: String; var state: String; var note: String?; var isIncluded: Bool }
            var title: String
            var text: String
            var phase: String
            var number: UUID?
            var button: String
            var canChoose: Bool
            var hasRisk: Bool
            var steps: [Step]
            var left: [Line]
        }
        struct Sheet: Encodable {
            struct Past: Encodable { var when: String; var lines: [Line]; var isOpen: Bool }
            struct Place: Encodable { var kind: String; var count: Int; var text: String; var note: String? }
            struct File: Encodable { var path: String; var numbers: String?; var isInMain: Bool }
            struct Files: Encodable { var title: String; var count: Int; var files: [File] }
            struct Account: Encodable { var name: String; var names: [String]; var isKnown: Bool }
            var commit: String?
            var title: String
            var detail: String
            var path: String
            var isGone: Bool
            var isReading: Bool
            var notice: Line?
            var past: Past?
            var count: Int
            var numbers: String
            var hasBase: Bool
            var places: [Place]
            var commits: [String]
            var moreCommits: Int
            var files: [Files]
            /// Ação principal: `delete`, `trash` ou `take`. `nil` enquanto lê.
            var main: String?
            var hasWork: Bool
            var canDiscard: Bool
            var canTrash: Bool
            var trashTitle: String
            var account: Account
            /// Linha em que a pergunta e o andamento vivem: a da folha ou a da lista.
            var row: String
            var activity: Activity?
        }
        struct Rules: Encodable {
            struct Limit: Encodable { var target: String; var title: String; var detail: String; var hours: Int; var choices: [Hours] }
            struct Hours: Encodable { var hours: Int; var title: String }
            struct Project: Encodable { var id: String; var name: String; var isOn: Bool }
            var note: String
            var limits: [Limit]
            var projectsNote: String
            var projects: [Project]
        }
        struct Folder: Encodable { var id: String; var name: String; var text: String; var isRemoved: Bool }

        var id: String
        var row: Row?
        var help: String?
        var footnote: String?
        var story: Story?
        var tabs: Tabs?
        var parts: [Row] = []
        var pieces: Pieces?
        var batch: Batch?
        var sheet: Sheet?
        var rules: Rules?
        var folders: [Folder]?
    }

    /// Da página servida, para o celular se atualizar junto com a Ronda.
    var version: String
    var place: Place
    var freshness: String?
    var isScanning: Bool
    var warnings: [String]
    var isThinking: Bool
    var home: Home?
    var all: All?
    var disk: Disk?
    var talk: Talk?
    var more: More?
    var open: Detail?
}

/// Pedido do celular. A lista é fechada, e o que ele aponta é procurado no estado do Mac: nunca caminho livre, pid nem comando.
struct Command: Decodable {
    enum Kind: String, Decodable {
        case open, refresh
        case act, trash, confirm, cancel, undo, keep, closeTab, revealFolder
        case start, step, run
        case discard, trashSheet, take, account, resume, terminal, reveal
        case measure
        case ask, stop, retry, renew, reset, applyRule, undoRule
        case rule, folder
    }

    /// Repetido pela rede ruim, o pedido não roda duas vezes.
    var id: UUID
    var kind: Kind
    var place: Place?
    var row: String?
    /// Rótulo do botão que estava na tela.
    var seen: String?
    /// Pergunta ou conferência de lote que estava na tela.
    var question: UUID?
    var entry: UUID?
    var step: String?
    /// Itens marcados no lote, como o celular os mostrava.
    var steps: [String]?
    /// Commit em que a worktree estava.
    var commit: String?
    var account: String?
    var text: String?
    var turn: Int?
    var hours: Int?
    var on: Bool?
}

struct Reply: Encodable, Equatable {
    var ok = true
    var text: String?

    static let changed = Reply(ok: false, text: "Isso mudou no Mac. Confira de novo.")
}
