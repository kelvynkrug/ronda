import Foundation
import RondaEngine

/// Monta o retrato do que o celular tem à vista e anota as linhas que foram nele: só elas podem receber comando.
@MainActor struct PanelPainter {
    let monitor: RondaMonitor
    let conversation: Conversation?
    let place: Place
    let home: PhoneBoard?
    let list: Board?
    var metric: Baseline.Summary?
    /// Regras aplicadas pela conversa que ainda dá para desfazer, pelo turno.
    var undoableRules: Set<Int> = []
    /// Pastas escolhidas à mão e tiradas pelo celular. O Mac as esquece, e sem elas não daria para voltar atrás daqui.
    var removedFolders: [ProjectFolder] = []
    private(set) var shown: Set<String> = []
    private let now = Date()

    private static let maxFiles = 200, maxCommits = 60

    init(_ monitor: RondaMonitor, _ conversation: Conversation?, _ place: Place, home: PhoneBoard?, list: Board?) {
        (self.monitor, self.conversation, self.place, self.home, self.list) = (monitor, conversation, place, home, list)
    }

    mutating func paint(version: String) -> PanelState {
        var state = PanelState(version: version, place: place, freshness: monitor.freshness, isScanning: monitor.isScanning, warnings: list?.warnings ?? [], isThinking: conversation?.isThinking == true)
        guard let list else { return state }
        switch place.tab {
        case .home: state.home = home.map { paint($0, list) }
        case .all: state.all = all(list)
        case .disk: state.disk = disk()
        case .talk: state.talk = conversation.map { talk($0, list) }
        case .more: state.more = more()
        }
        if let id = place.open.last { state.open = detail(id, list) }
        return state
    }

    // MARK: linhas

    private mutating func row(_ source: Board.Row, value: String?, project: String? = nil, keep: String? = nil) -> PanelState.Row {
        let row = monitor.onPhone(source)
        shown.insert(row.id)
        let isSheet = row.kind == .worktree
        var action: PanelState.Row.Action?
        if let found = row.action {
            let kind: PanelState.Row.Action.Kind = switch found.effect { case .end: .end; case .explain: .see; case .reveal, .launch: .mac; case .review, .open: .open }
            action = .init(title: found.title, kind: kind, isFull: found.isRecommended)
        }
        return PanelState.Row(
            id: row.id, title: row.title, detail: row.detail + (project.flatMap { $0 == row.title ? nil : " · \($0)" } ?? ""), size: value,
            presence: presence(row.presence), isGrowing: row.isGrowing, opens: isSheet || row.opens || !row.parts.isEmpty,
            action: action, trash: row.removal?.title, keep: keep, activity: activity(row.id, confirm: row.action?.title)
        )
    }

    private mutating func rows(_ rows: [Board.Row]) -> [PanelState.Row] { rows.map { row($0, value: $0.value(place.order)) } }
    /// Fora da lista por projeto vale sempre o peso.
    private mutating func weighed(_ rows: [Board.Row], keep: String? = nil) -> [PanelState.Row] { rows.map { row($0, value: $0.bytes.map(Format.size), keep: keep) } }

    private func presence(_ presence: Board.Row.Presence?) -> String? {
        switch presence { case .online: "online"; case .paused: "paused"; case .offline: "offline"; case nil: nil }
    }

    private func activity(_ id: String, confirm: String? = nil) -> PanelState.Activity? {
        switch monitor.activity(id, on: .phone) {
        case .confirming(let text): .init(kind: "question", text: text, question: monitor.phoneQuestion(on: id), confirm: monitor.confirmTitle(id) ?? confirm ?? "Seguir")
        case .running(let text): .init(kind: "running", text: text + "…")
        case .done(let text, let entry): .init(kind: "done", text: text, undo: entry.flatMap(undo))
        case .failed(let text): .init(kind: "failed", text: text.prefix(1).uppercased() + text.dropFirst())
        case .note(let text): .init(kind: "note", text: text)
        case nil: nil
        }
    }

    private func undo(_ entry: HistoryEntry) -> PanelState.Undo? {
        entry.canUndo ? entry.undo.label.map { .init(id: entry.id, title: $0 + (entry.undo.opensOnMac ? " no Mac" : "")) } : nil
    }

    private func phase(_ phase: Batch.Phase) -> String {
        switch phase { case .ready: "ready"; case .confirming: "question"; case .running: "running"; case .done: "done"; case .failed: "failed" }
    }

    private mutating func offer(_ batch: Batch) -> PanelState.Offer {
        shown.insert(batch.id)
        let isSweep = batch.kind == .sweep && !batch.isActive
        let button = switch batch.kind { case .sweep: "Rever"; case .task: "Fechar tarefa"; case .project: "Encerrar projeto" }
        return .init(id: batch.id, title: isSweep ? batch.offer : batch.title, text: isSweep ? batch.offerNote : batch.status, phase: phase(batch.phase), button: button, isFull: batch.kind == .sweep)
    }

    private func total(_ rows: [Board.Row]) -> UInt64 { rows.reduce(0) { $0 + ($1.bytes ?? 0) } }

    // MARK: início

    private mutating func paint(_ board: PhoneBoard, _ list: Board) -> PanelState.Home {
        let total = Double(max(board.memory.totalBytes, 1))
        let (level, text) = switch board.memory.pressure {
        case .normal: ("normal", "Memória com folga")
        case .warning: ("warning", "Memória sob pressão")
        case .critical: ("critical", "Memória no limite")
        case .unknown: ("unknown", "Memória")
        }
        return PanelState.Home(
            memory: .init(used: Format.size(board.memory.usedBytes), usage: "\(Format.gigabytes(board.memory.usedBytes)) de \(Int((total / 1_073_741_824).rounded())) GB", share: min(1, Double(board.memory.usedBytes) / total), level: level, text: text),
            cpu: board.cpuPercent.map(Format.percent), sweep: list.sweep.map { offer($0) },
            sections: PhoneBoard.Section.allCases.map { section in
                let bytes = board.bytes(in: section)
                return .init(id: section.rawValue, size: bytes > 0 ? Format.size(bytes) : nil, share: min(1, Double(bytes) / total), rows: board.items(in: section).map { row($0.row, value: $0.row.value(.memory), project: $0.project) })
            }
        )
    }

    // MARK: tudo

    private mutating func all(_ list: Board) -> PanelState.All {
        let gauges = list.gauges.map { gauge in
            let readings = monitor.trends[gauge.kind] ?? [], span = (readings.last?.at ?? now).timeIntervalSince(readings.first?.at ?? now)
            return PanelState.All.Gauge(
                id: gauge.kind.rawValue, title: gauge.title, percent: gauge.percent.map { $0.rounded() }, value: gauge.percent.map(Format.percent) ?? "", caption: gauge.caption, status: gauge.status, info: gauge.info,
                detail: gauge.detail.flatMap { $0 == Meter.diskHint ? nil : $0.replacingOccurrences(of: " " + Meter.diskHint, with: "") }, severity: gauge.severity.rounded(), trend: span >= 20 ? thinned(readings.map { $0.percent.rounded() }) : [],
                since: span >= 20 ? readings.first.map { "há " + Format.elapsed(from: $0.at, to: now) } : nil
            )
        }
        var lists: [PanelState.All.List] = []
        if !list.forgotten.isEmpty {
            lists.append(.init(id: "esquecido", title: "Trabalho esquecido", weight: Format.count(list.forgotten.count, "worktree", "worktrees"), note: Board.forgottenNote, rows: list.forgotten.map { row($0, value: $0.age) }))
        }
        if !list.repeated.isEmpty {
            lists.append(.init(id: "repetidos", title: "MCPs repetidos", weight: Format.size(total(list.repeated)), note: "Cada sessão abre a própria cópia, e o peso já está somado nela. Encerre todas pelo botão, ou toque na linha para escolher.", rows: weighed(list.repeated)))
        }
        if !list.ports.isEmpty { lists.append(.init(id: "portas", title: "Portas em uso", weight: "\(list.ports.count)", note: Board.portsNote, rows: weighed(list.ports))) }
        if !list.orphans.isEmpty || !list.kept.isEmpty {
            lists.append(.init(id: "orfaos", title: "Órfãos", weight: Format.size(total(list.orphans)), note: "Processos antigos que ficaram sem dono. Toque na linha para encerrar, ou mantenha os que você conhece.", rows: weighed(list.orphans, keep: "Manter"), kept: weighed(list.kept, keep: "Listar")))
        }
        return PanelState.All(
            gauges: gauges, groupings: Arrangement.Grouping.allCases.map { .init(id: $0.rawValue, title: $0.title) }, orders: Arrangement.Order.allCases.map { .init(id: $0.rawValue, title: $0.title) },
            sweep: list.sweep.map { offer($0) }, cards: list.cards.map { offer($0) },
            groups: list.groups.map { group in
                .init(
                    id: group.id, title: group.title, weight: group.weight(place.order), notice: group.notice?.text, isSafe: group.notice?.isSafe == true, presence: presence(group.presence), hasPending: group.hasPending,
                    tasks: group.tasks.map { offer($0) }, closing: group.closing.map { offer($0) }, rows: rows(group.rows), quiet: rows(group.quiet), quietTitle: group.quietSummary
                )
            },
            lists: lists
        )
    }

    /// Quinze minutos dão centenas de leituras, e a linha tem a largura de um telefone.
    private func thinned(_ values: [Double]) -> [Double] {
        let step = max(1, values.count / 60)
        return values.enumerated().filter { $0.offset % step == 0 || $0.offset == values.count - 1 }.map(\.element)
    }

    // MARK: disco

    private mutating func disk() -> PanelState.Disk {
        let found = monitor.disk
        return PanelState.Disk(
            isReading: monitor.isReadingDisk, note: DiskInventory.note, warning: found.failed.contains(.npm) ? found.note(.npm) : nil, single: weighed(monitor.diskRows(.npm) + monitor.diskRows(.trash)),
            sections: [DiskInventory.Source.simulators, .images, .runtimes].map { source in
                let all = monitor.diskRows(source), aside = all.filter { DiskInventory.isAside($0, source) }, main = all.filter { !DiskInventory.isAside($0, source) }, size = total(source == .images ? main : all)
                return .init(
                    id: "\(source)", title: DiskInventory.title(source), size: size > 0 ? Format.size(size) : "", notice: source == .simulators ? DiskInventory.idleNotice(all, at: now) : nil, note: found.note(source, isEmpty: all.isEmpty),
                    rows: weighed(main), aside: weighed(aside), asideTitle: aside.isEmpty ? "" : DiskInventory.aside(aside.count, source) + ", " + Format.size(total(aside))
                )
            }
        )
    }

    // MARK: conversa

    private mutating func talk(_ conversation: Conversation, _ list: Board) -> PanelState.Talk {
        var turns: [PanelState.Talk.Turn] = []
        for turn in conversation.turns {
            let isLast = turn.id == conversation.turns.last?.id
            var shown = PanelState.Talk.Turn(id: turn.id, question: turn.question, state: "", text: "")
            switch turn.state {
            case .thinking(let provider): (shown.state, shown.text) = ("thinking", Conversation.thinking(provider))
            case .failed(let text): (shown.state, shown.text) = ("failed", text)
            case .stopped: (shown.state, shown.text) = ("stopped", Conversation.stopped)
            case .answered(let text, let suggestions, let provider):
                (shown.state, shown.text) = ("answered", text)
                if provider == .codex { shown.provider = Conversation.fromCodex }
                // Só a última resposta age. O motivo das outras pode ter envelhecido.
                guard isLast else {
                    let past = [turn.rule.map { "Propôs: " + $0.title }, suggestions.isEmpty ? nil : "Sugeriu: " + suggestions.map(\.title).joined(separator: ", ")].compactMap(\.self)
                    shown.past = past.isEmpty ? nil : past.joined(separator: "\n")
                    break
                }
                let isOld = turn.isOld(at: now)
                if isOld, let date = turn.answeredAt { shown.old = "Respondido há " + Format.elapsed(from: date, to: now) }
                shown.rule = turn.rule.map { change in
                    let isApplied = change.isApplied(in: monitor.rules)
                    return .init(title: change.title, text: change.status(in: monitor.rules), isApplied: isApplied, canUndo: isApplied && undoableRules.contains(turn.id))
                }
                shown.cards = suggestions.map { card($0, list, isFresh: !isOld) }
            }
            turns.append(shown)
        }
        return .init(isThinking: conversation.isThinking, starters: Conversation.starters, privacy: Conversation.privacy, turns: turns)
    }

    /// O estado, o risco e o botão são os de agora. Da IA vem só o motivo.
    private mutating func card(_ suggestion: Conversation.Suggestion, _ list: Board, isFresh: Bool) -> PanelState.Talk.Card {
        if let batch = list.batch(suggestion.id) { return .init(batch: offer(batch)) }
        if let found = list.row(suggestion.id) ?? monitor.row(suggestion.id, on: .phone) {
            let shown = row(found, value: found.value(found.isDisk ? .disk : .memory))
            return .init(row: shown, reason: shown.activity == nil && isFresh && !suggestion.reason.isEmpty && found.action?.title.lowercased() == suggestion.action ? suggestion.reason : nil)
        }
        // Já saiu da máquina. Se foi pela Ronda, continua dizendo o que houve e como desfazer.
        shown.insert(suggestion.id)
        var gone = PanelState.Row(id: suggestion.id, title: suggestion.title, detail: Conversation.gone, isGrowing: false, opens: false)
        if let current = activity(suggestion.id), current.kind != "question" { gone.activity = current } else {
            switch monitor.ending(of: suggestion.id) {
            case .done(let text): gone.detail = text
            case .failed(let text): gone.activity = .init(kind: "failed", text: text)
            default: if let entry = monitor.outcome(of: suggestion.id) { gone.activity = .init(kind: "done", text: entry.detail, undo: undo(entry)) }
            }
        }
        return .init(row: gone)
    }

    // MARK: mais

    private mutating func more() -> PanelState.More {
        let peak = Double(max(metric?.records.map(\.total).max() ?? 0, Baseline.goal + 1))
        let entries = monitor.history?.map { entry in
            let id = RondaMonitor.historyRow(entry)
            shown.insert(id)
            return PanelState.More.Entry(id: id, title: entry.title, text: entry.line(at: now), state: entry.state.rawValue, undo: undo(entry), activity: activity(id))
        }
        let spared = monitor.rules.spared.count, folders = monitor.folders.filter { $0.state != .removed }.count
        return .init(
            metric: metric.flatMap { metric in
                metric.records.isEmpty ? nil : .init(note: metric.note, days: metric.records.map { .init(share: Double($0.total) / peak, isOver: $0.total > Baseline.goal, date: $0.date, text: $0.parts.joined(separator: ", ")) })
            },
            history: entries,
            rules: "Sessões após \(CleaningRules.title(hours: monitor.rules.sessionHours)), stacks após \(CleaningRules.title(hours: monitor.rules.stackHours))" + (spared > 0 ? ", \(Format.count(spared, "projeto fora", "projetos fora"))" : ""),
            folders: folders == 0 ? "Nenhuma pasta" : Format.count(folders, "pasta", "pastas")
        )
    }

    private func rules() -> PanelState.Detail.Rules {
        let rules = monitor.rules, choices = CleaningRules.choices.map { PanelState.Detail.Rules.Hours(hours: $0, title: CleaningRules.title(hours: $0)) }
        return .init(
            note: CleaningRules.note,
            limits: [
                .init(target: "sessions", title: "Sessões", detail: CleaningRules.sessionNote, hours: rules.sessionHours, choices: choices),
                .init(target: "stacks", title: "Stacks do Docker", detail: rules.stackNote, hours: rules.stackHours, choices: choices),
            ],
            projectsNote: CleaningRules.projectsNote, projects: monitor.ruleProjects.map { .init(id: $0.id, name: $0.name, isOn: rules.spared[$0.id] == nil) }
        )
    }

    private func folders() -> [PanelState.Detail.Folder] {
        let known = Set(monitor.folders.map(\.path)), all = monitor.folders + removedFolders.filter { !known.contains($0.path) }
        return all.sorted { $0.path < $1.path }.map { .init(id: $0.path, name: $0.name, text: $0.state.text, isRemoved: $0.state == .removed) }
    }

    // MARK: detalhe

    private mutating func detail(_ id: String, _ list: Board) -> PanelState.Detail? {
        switch id {
        case Place.rules: return .init(id: id, rules: rules())
        case Place.folders: return .init(id: id, folders: folders())
        default: break
        }
        if let batch = list.batch(id) { return .init(id: id, batch: paint(batch)) }
        if let review = monitor.review(on: .phone), review.row == id { return .init(id: id, sheet: sheet(review)) }
        guard let found = list.row(id) ?? monitor.row(id, on: .phone) else {
            // No início, quem acabou de sair fica no lugar com o retorno.
            return home?.items.first { $0.id == id }.map { .init(id: id, row: row($0.row, value: $0.row.value(.memory), project: $0.project)) }
        }
        let pieces = found.parts.filter(\.isPiece), items = pieces.count > 1 ? found.parts.filter { !$0.isPiece } : found.parts
        let isOrphan = list.orphans.contains { $0.id == id }, isKept = list.kept.contains { $0.id == id }
        return .init(
            id: id, row: row(found, value: found.bytes.map(Format.size) ?? found.value(.memory), project: home?.items.first { $0.id == id }?.project, keep: isOrphan ? "Manter" : isKept ? "Listar" : nil), help: found.help, footnote: found.footnote,
            story: monitor.stories(on: .phone)[id].map(story), tabs: monitor.tabs(on: .phone)[id].map { tabs($0, id) }, parts: weighed(items),
            pieces: pieces.count > 1 ? .init(title: "\(items.isEmpty ? "" : "mais ")\(pieces.count) que fazem parte dele · \(Format.size(total(pieces)))", rows: weighed(pieces)) : nil
        )
    }

    private func lines(_ story: SessionStory) -> [PanelState.Detail.Line] {
        story.lines.map { .init(title: $0.title, text: $0.text) }
    }

    private func story(_ story: RondaMonitor.Story) -> PanelState.Detail.Story {
        .init(
            lines: story.story.map(lines) ?? [], note: story.note,
            folder: story.folder.map { ($0 as NSString).abbreviatingWithTildeInPath }, branch: story.story?.branch
        )
    }

    private mutating func tabs(_ tabs: RondaMonitor.Tabs, _ app: String) -> PanelState.Detail.Tabs {
        switch tabs.state {
        case .locked: return .init(title: "Abas", note: "Para ver as abas, o macOS pede uma permissão que só dá para conceder no Mac: abra esta linha na Ronda de lá.", rows: [])
        case .reading: return .init(title: "Abas", note: "Lendo as abas…", rows: [])
        case .failed(let text): return .init(title: "Abas", note: text, rows: [])
        case .ready(let listing):
            let rows = listing.tabs.map { tab in
                let id = RondaMonitor.tabRow(tab, app)
                shown.insert(id)
                return PanelState.Row(id: id, title: tab.title, detail: tab.site, isGrowing: false, opens: false, action: .init(title: "Fechar", kind: .end, isFull: false), activity: activity(id, confirm: "Fechar"))
            }
            return .init(title: Format.count(listing.tabs.count, "aba aberta", "abas abertas") + (listing.hidden > 0 ? " e " + Format.count(listing.hidden, "anônima", "anônimas") : ""), rows: rows)
        }
    }

    private mutating func paint(_ batch: Batch) -> PanelState.Detail.Batch {
        shown.insert(batch.id)
        return .init(
            title: batch.kind == .sweep && !batch.isActive ? batch.offer : batch.title, text: batch.status, phase: phase(batch.phase), number: batch.phase == .confirming ? batch.number : nil,
            button: batch.phase == .ready ? "Conferir" : batch.confirmTitle, canChoose: batch.canChoose, hasRisk: batch.hasRisk,
            steps: batch.steps.map { step in
                let (state, failure): (String, String?) = switch step.state { case .waiting: ("waiting", nil); case .running: ("running", nil); case .done: ("done", nil); case .failed(let text): ("failed", text.prefix(1).uppercased() + text.dropFirst()); case .notRun: ("notRun", nil) }
                return .init(id: step.id, title: step.title, detail: step.status, state: state, note: failure ?? (step.state == .waiting ? step.risk : nil), isIncluded: step.isIncluded)
            },
            left: batch.phase == .confirming || batch.phase == .ready ? batch.left.map { .init(title: $0.title, text: $0.reason) } : []
        )
    }

    private mutating func sheet(_ review: Review) -> PanelState.Detail.Sheet {
        // Apagada pela lista, o andamento fica na linha dela.
        let id = monitor.activity(review.activity, on: .phone) == nil && monitor.activity(review.row, on: .phone) != nil ? review.row : review.activity
        shown.formUnion([review.activity, review.row])
        let activity = activity(id, confirm: "Apagar"), work = review.work
        let kinds: [(LooseFile.Kind, String)] = [(.changed, "Alterados"), (.new, "Novos"), (.deleted, "Apagados")]
        return .init(
            commit: review.worktree.head, title: review.title, detail: monitor.reviewDetail(review), path: (review.worktree.path as NSString).abbreviatingWithTildeInPath, isGone: review.isGone, isReading: review.reading == .loading,
            notice: review.notice(wasTrashedHere: activity?.kind == "done").map { .init(title: $0.title, text: $0.text) },
            past: review.isGone ? nil : review.past.map { .init(when: "há " + Format.elapsed(from: $0.date, to: now), lines: lines($0.story), isOpen: monitor.isPastOpen(on: .phone)) },
            count: work?.files.count ?? 0, numbers: work.map { "+\($0.added)  −\($0.removed)" } ?? "", hasBase: work?.base != nil,
            places: work?.places.map { .init(kind: $0.kind.rawValue, count: $0.count, text: $0.text, note: $0.note) } ?? [],
            commits: Array((work?.commits ?? []).prefix(Self.maxCommits)), moreCommits: max(0, (work?.commits.count ?? 0) - Self.maxCommits),
            files: kinds.compactMap { kind, title in
                let files = (work?.files ?? []).filter { $0.kind == kind }
                return files.isEmpty ? nil : .init(title: title, count: files.count, files: files.prefix(Self.maxFiles).map { .init(path: $0.path, numbers: $0.numbers, isInMain: $0.isInMain) })
            },
            main: work.map { _ in "\(review.main(canDelete: monitor.canDelete(review)))" }, hasWork: review.hasWork, canDiscard: work?.files.isEmpty == false, canTrash: review.canTrashFolder, trashTitle: review.folderTitle,
            account: .init(name: review.account.name, names: review.accounts.map(\.name), isKnown: review.isAccountKnown), row: id, activity: activity
        )
    }
}
