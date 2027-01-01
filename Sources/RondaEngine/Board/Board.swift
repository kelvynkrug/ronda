import Foundation

/// O que o popover mostra, já decidido e em texto. A interface só desenha.
public struct Board: Sendable, Equatable {
    public struct Row: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable { case session, stack, worktree, app, repeated, orphan, background, program, simulator, process, container, port, image, cache, runtime, trash }
        /// `safe`: pode sair sem perda. `attention`: pede uma olhada. `live`: em uso agora. `quiet`: sem pendência.
        /// `unsure`: o app não conseguiu julgar.
        public enum Tone: Sendable { case safe, attention, live, quiet, unsure }
        /// Se há algo rodando agora. `online`: trabalhando. `paused`: aberta, sem nada rodando. `offline`: sem uso além do prazo das regras.
        public enum Presence: Sendable { case online, paused, offline }

        public var id: String
        public var kind: Kind
        public var title: String
        public var detail: String
        public var tone: Tone
        /// `nil` no que não tem como estar em uso ou parado, ou quando não dá para saber.
        public var presence: Presence?
        public var bytes: UInt64?
        /// Fatia da CPU inteira, de 0 a 100. `nil` quando o item não usa CPU ou ainda não foi medido.
        public var cpu: Double?
        /// Desde quando está sem uso, ou no ar no caso do Docker.
        public var since: Date?
        public var provider = Provider.machine
        /// Caminho ou contexto completo, para a dica ao passar o mouse.
        public var help: String?
        public var action: Action?
        /// Segunda ação, a lixeira da worktree que ainda tem trabalho.
        public var removal: Action?
        /// Do que a linha é feita. Vem preenchido só com ela aberta.
        public var parts: [Row] = []
        /// Há o que mostrar dentro dela.
        public var opens = false
        /// Há quantos dias ninguém mexe, na fila do trabalho esquecido.
        public var age: String?
        /// Explicação no fim dos itens abertos.
        public var footnote: String?
        /// A memória subiu e não voltou. O texto já vem no começo de `detail`.
        public var isGrowing = false

        public var isDisk: Bool { id.hasPrefix("disk|") || kind == .worktree }

        /// Valor da coluna conforme a ordem escolhida. `nil` quando a medida não se aplica ao item.
        public func value(_ order: Arrangement.Order) -> String? {
            switch order {
            case .memory, .idle: bytes.map(Format.size) ?? "…"
            case .cpu: isDisk ? nil : cpu.map(Format.percent) ?? "…"
            case .disk: isDisk ? bytes.map(Format.size) ?? "…" : nil
            }
        }

        /// Para ordenar e para a barra. Memória e disco não se comparam entre si.
        fileprivate func amount(_ order: Arrangement.Order) -> Double {
            switch order {
            case .memory, .idle: isDisk ? 0 : Double(bytes ?? 0)
            case .cpu: cpu ?? 0
            case .disk: isDisk ? Double(bytes ?? 0) : 0
            }
        }
        /// Item de dentro que só se explica: sozinho, não dá para encerrar.
        public var isPiece: Bool { if kind == .process, case .explain = action?.effect { true } else { false } }
        public var needsAttention: Bool { tone == .safe || tone == .attention || isGrowing }
    }

    public struct Action: Sendable, Equatable {
        public enum Effect: Sendable, Equatable {
            /// Encerra o item, com pergunta quando há risco.
            case end
            /// Não há o que encerrar com segurança: conta o que é e o que fazer.
            case explain(String)
            /// Mostra a pasta no Finder.
            case reveal(String)
            /// Abre a pasta ou o app em que o item é cuidado.
            case launch(String)
            /// Abre a folha da worktree.
            case review
            /// Mostra os itens de que a linha é feita.
            case open
        }

        public var title: String
        public var effect = Effect.end
        /// Só o que pode sair sem perda ganha o botão cheio.
        public var isRecommended = false
        /// Pergunta feita antes de agir. `nil` quando não há o que confirmar.
        public var confirmation: String?
        public var help: String
    }

    public struct Group: Identifiable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var memoryBytes: UInt64
        public var diskBytes: UInt64
        public var cpu: Double = 0
        public var rows: [Row]
        /// Itens que não precisam de atenção agora, recolhidos numa linha só.
        public var quiet: [Row]
        /// Tarefas concluídas com algo ainda aberto. Mostram os próprios itens, que saem das linhas.
        public var tasks: [Batch] = []
        /// Encerrar o projeto: oferecido, em confirmação ou em andamento.
        public var closing: Batch?

        /// Tem algo a mostrar mesmo sem o usuário abrir.
        public var hasPending: Bool { !rows.isEmpty || !tasks.isEmpty || closing?.isActive == true }
        /// Tudo o que há no projeto, para quando ele está recolhido.
        public var summary: String {
            (tasks.map { "\($0.title): tarefa concluída" } + rows.map { "\($0.title): \($0.detail)" } + (quiet.isEmpty ? [] : [quietSummary])).joined(separator: "\n")
        }
        /// Só o projeto separa o que tem pendência do que não tem. Os outros grupos mostram os maiores.
        var isProject = false

        /// A mais viva entre as sessões do projeto, para quando ele está recolhido.
        public var presence: Row.Presence? {
            let all = (rows + quiet).filter { $0.kind == .session }.map(\.presence)
            return isProject ? [.online, .paused].first { all.contains($0) } : nil
        }

        /// O que pede uma olhada, por extenso, para quando o grupo está recolhido. `isSafe`: tudo pode sair sem perda.
        public var notice: (text: String, isSafe: Bool)? {
            let items = rows + quiet, pending = items.filter { $0.tone == .attention || $0.isGrowing }.count, safe = items.filter { $0.tone == .safe && !$0.isGrowing }.count + tasks.count
            if pending > 0 { return ("\(pending + safe) para olhar", false) }
            return safe > 0 ? (Format.count(safe, "pode sair", "podem sair"), true) : nil
        }

        public func weight(_ order: Arrangement.Order) -> String {
            if order == .cpu { return Format.percent(cpu) }
            let memory = memoryBytes > 0 && order != .disk ? Format.size(memoryBytes) : nil, disk = diskBytes > 0 ? Format.size(diskBytes) + " em disco" : nil
            return [memory, disk].compactMap(\.self).joined(separator: " · ")
        }

        public var quietSummary: String {
            guard isProject else { return "mais " + Format.count(quiet.count, "item", "itens") }
            let unsure = quiet.filter { $0.tone == .unsure }.count
            let sessions = quiet.filter { $0.kind == .session }.count, worktrees = quiet.filter { $0.kind == .worktree }.count - unsure
            // Recolhida, a sessão ativa não mostraria a bolinha dela.
            let active = quiet.filter { $0.kind == .session && $0.presence == .online }.count
            let parts = [
                sessions > 0 ? Format.count(sessions, "sessão", "sessões") + (active > 0 ? " (\(Format.count(active, "ativa", "ativas")))" : "") : nil,
                worktrees > 0 ? Format.count(worktrees, "worktree", "worktrees") : nil,
            ].compactMap(\.self)
            return [
                parts.isEmpty ? nil : parts.joined(separator: " e ") + " sem pendência",
                unsure > 0 ? (worktrees > 0 ? "\(unsure)" : Format.count(unsure, "worktree", "worktrees")) + " sem veredito" : nil,
            ].compactMap(\.self).joined(separator: ", ")
        }
    }

    /// Quando a branch padrão remota foi lida. O estado das worktrees depende disso.
    public enum Remote: Sendable, Equatable {
        case none
        /// Nenhum repositório com worktree tem leitura bem-sucedida.
        case unconfirmed
        /// A mais antiga entre os repositórios.
        case read(Date)
    }

    public var arrangement: Arrangement
    public var gauges: [Meter]
    /// O que dá para liberar agora: oferecido, em conferência ou em andamento.
    public var sweep: Batch?
    /// Lotes sem grupo de projeto onde aparecer: fora da vista por projeto, ou quando o projeto já sumiu da lista.
    public var cards: [Batch] = []
    public var memory: SystemMemory
    public var needsAttention: Bool
    public var groups: [Group]
    public var repeated: [Row]
    /// Trabalho fora da main em que ninguém mexe há dias, do mais antigo para o mais novo. As linhas são as mesmas dos projetos.
    public var forgotten: [Row]
    /// Quem ocupa cada porta, na ordem delas.
    public var ports: [Row]
    public var orphans: [Row]
    /// Órfãos que o usuário mandou manter.
    public var kept: [Row]
    public var remote: Remote
    public var warnings: [String]

    /// Quantas linhas um grupo que não é projeto mostra antes de recolher o resto.
    private static let visibleRows = 8, visibleApps = 5
    static let machine = "maquina", dockerId = "docker", dockerMemoryId = "docker|memoria"

    /// Com `previous`, quem já estava na tela fica no lugar: reordenar a cada amostra faria as linhas pularem.
    /// Linhas em `holding` ficam como estavam mesmo que o item já tenha sumido, para mostrar o retorno da ação no lugar.
    /// `batches` são os lotes em confirmação, em andamento ou recém-terminados.
    public init(
        _ snapshot: Snapshot, arrangement: Arrangement = Arrangement(), keeping: Set<String> = [], holding: Set<String> = [],
        batches: [String: Batch] = [:], open: Set<String> = [], previous: Board? = nil
    ) {
        let now = snapshot.generatedAt, previous = previous?.arrangement == arrangement ? previous : nil
        self.arrangement = arrangement
        gauges = snapshot.gauges
        memory = snapshot.memory
        needsAttention = snapshot.needsAttention
        warnings = snapshot.warnings.filter { !$0.hasPrefix("Docker") }
        let worktrees = snapshot.projects.flatMap(\.worktrees)
        remote = worktrees.compactMap(\.lastFetch).min().map(Remote.read) ?? (worktrees.isEmpty ? .none : .unconfirmed)

        sweep = batches[Batch.sweepId] ?? snapshot.sweep
        let swept = Set(sweep?.isActive == true ? sweep?.covered ?? [] : [])
        let own = Self.machineRows(snapshot)
        var fresh: [Group], offered: [Batch] = []
        if arrangement.grouping == .project {
            fresh = Self.projectGroups(snapshot, arrangement.order, hidden: swept, holding: holding, batches: batches, previous: previous)
            if !own.isEmpty { fresh.append(Self.group(Self.machine, Provider.machine.title, own, arrangement.order, visible: Self.visibleApps, previous)) }
        } else {
            let closed = swept.union(batches.values.filter { $0.kind != .sweep }.flatMap(\.covered))
            offered = snapshot.projects.flatMap { Self.tasks($0, now, batches: batches, taken: closed.union(holding)) }
            let hidden = closed.union(offered.flatMap(\.covered))
            let rows = snapshot.projects.flatMap { Self.rows($0, now, named: true) }.filter { !hidden.contains($0.id) } + own
            fresh = Self.looseGroups(rows, arrangement, previous)
        }
        func isHeld(_ row: Row) -> Bool { holding.contains(row.id) || row.parts.contains(where: isHeld) }
        /// Os itens de dentro ficam no lugar, e o que tem pergunta ou retorno na tela continua nela mesmo que já tenha sumido.
        func settled(_ row: Row, _ before: Row?) -> Row {
            guard let before, !before.parts.isEmpty else { return row }
            var row = row
            let old = Dictionary(before.parts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let current = row.parts.filter { !holding.contains($0.id) }.map { settled($0, old[$0.id]) }, present = Set(current.map(\.id))
            row.parts = Self.stable(current + before.parts.filter { !present.contains($0.id) && isHeld($0) }, before.parts)
            return row
        }
        let shownBefore = Dictionary((previous?.groups ?? []).flatMap { $0.rows + $0.quiet }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func opened(_ row: Row) -> Row { settled(Self.opened(row, snapshot, open), shownBefore[row.id]) }
        for index in fresh.indices {
            fresh[index].rows = fresh[index].rows.map(opened)
            fresh[index].quiet = fresh[index].quiet.map(opened)
        }
        for before in previous?.groups ?? [] {
            let held = batches.values.filter { $0.group == before.id }
            guard !held.isEmpty || (before.rows + before.quiet).contains(where: isHeld) else { continue }
            let index = fresh.firstIndex { $0.id == before.id } ?? fresh.count
            if index == fresh.count {
                var empty = before
                (empty.memoryBytes, empty.diskBytes, empty.cpu, empty.rows, empty.quiet) = (0, 0, 0, [], [])
                empty.tasks = held.filter { $0.kind == .task }.sorted { $0.id < $1.id }
                empty.closing = held.first { $0.kind == .project }
                fresh.append(empty)
            }
            let present = Set((fresh[index].rows + fresh[index].quiet).map(\.id))
            func hold(_ rows: [Row], _ old: [Row]) -> [Row] {
                return Self.stable(rows.filter { !holding.contains($0.id) } + old.filter { holding.contains($0.id) || (isHeld($0) && !present.contains($0.id)) }, old)
            }
            fresh[index].rows = hold(fresh[index].rows, before.rows)
            fresh[index].quiet = hold(fresh[index].quiet, before.quiet)
        }
        // Na vista por projeto o lote aparece no grupo dele, a menos que o projeto já tenha sumido.
        let shown = Set(arrangement.grouping == .project ? fresh.map(\.id) : [])
        cards = batches.values.filter { $0.kind != .sweep && !shown.contains($0.group) }.sorted { $0.id < $1.id } + offered
        groups = Self.stable(Self.sorted(fresh, arrangement.order), previous?.groups)
        // As somas do sistema não são itens: fora da régua, para não achatar as barras do resto.
        let all = groups.flatMap { $0.rows + $0.quiet }.filter { $0.kind != .background }
        peakMemory = all.map { $0.amount(.memory) }.max() ?? 0
        peakDisk = all.map { $0.amount(.disk) }.max() ?? 0
        peakCPU = all.map { $0.amount(.cpu) }.max() ?? 0

        let repeatedBefore = Dictionary((previous?.repeated ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        repeated = Self.stable(snapshot.repeatedCommands.map { command in
            let id = Self.rowId(command), copies = snapshot.copies(of: command)
            var row = Row(
                id: id, kind: .repeated, title: command.name,
                detail: "\(command.copies) cópias em \(command.sessionPids.count) sessões", tone: .quiet, bytes: command.memoryBytes,
                help: "Cada sessão abre a própria cópia. O peso já está somado nas sessões, e fechar uma delas encerra a cópia dela.",
                action: Self.ending(command, copies)
            )
            row.opens = !copies.isEmpty
            if open.contains(id) {
                // Aqui o que importa é de quem é cada cópia.
                row.parts = copies.map { session, item in
                    var copy = Self.row(item, now)
                    (copy.title, copy.provider) = (session.displayName, Provider(session.agent))
                    return copy
                }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
            }
            return settled(row, repeatedBefore[id])
        }, previous?.repeated)

        // Encerrada a penúltima cópia, o comando deixa de ser repetido, e o retorno ainda precisa de onde aparecer.
        let listed = Set(repeated.map(\.id))
        repeated = Self.stable(repeated + (previous?.repeated ?? []).filter { !listed.contains($0.id) && isHeld($0) }, previous?.repeated)

        let forgottenRows = snapshot.projects.filter { !$0.isSpared }.flatMap { project in
            project.worktrees.filter { $0.isForgotten(at: now) }.map { worktree in
                var row = Self.row(worktree, now, showsAge: false)
                row.age = worktree.lastTouched.map { Self.days(since: $0, now) }
                row.detail += " · \(project.name)"
                return row
            }
        }
        let listedForgotten = Set(forgottenRows.map(\.id))
        forgotten = Self.sorted(forgottenRows + (previous?.forgotten ?? []).filter { !listedForgotten.contains($0.id) && isHeld($0) }, .idle)

        let portRows = Self.portRows(snapshot), listedPorts = Set(portRows.map(\.id))
        ports = (portRows + (previous?.ports ?? []).filter { !listedPorts.contains($0.id) && isHeld($0) }).sorted { $0.id < $1.id }

        let orphansBefore = (previous?.orphans ?? []) + (previous?.kept ?? [])
        var orphanRows = snapshot.orphans.map { orphan in
            (keeping.contains(Self.keepKey(orphan)), Row(
                id: Self.rowId(orphan), kind: .orphan, title: orphan.name,
                detail: "no ar há \(Format.elapsed(from: orphan.startedAt, to: now))" + (orphan.cwd.flatMap { $0 == "/" ? nil : $0 }.map { " · \(Self.tail($0))" } ?? ""),
                tone: .attention, bytes: orphan.memoryBytes, help: "pid \(orphan.pid)" + (orphan.cwd.map { ", em \($0)" } ?? "")
            ))
        }
        for index in orphanRows.indices {
            let row = orphanRows[index].1
            orphanRows[index].1 = settled(Self.opened(row, snapshot, open), orphansBefore.first { $0.id == row.id })
        }
        // Encerrado, o órfão some da leitura na hora, e o retorno ainda precisa de onde aparecer.
        let ids = Set(orphanRows.map(\.1.id))
        orphanRows += orphansBefore.filter { !ids.contains($0.id) && isHeld($0) }.map { (keeping.contains(Self.keepKey(of: $0)), $0) }
        orphans = Self.stable(orphanRows.filter { !$0.0 }.map(\.1), previous?.orphans)
        // Mantido é decisão já tomada: não pede mais uma olhada.
        kept = orphanRows.filter(\.0).map { orphan in
            var row = orphan.1
            row.tone = .quiet
            return row
        }
    }

    private let peakMemory: Double, peakDisk: Double, peakCPU: Double

    /// Comprimento da barra, de 0 a 1, contra o maior item da mesma medida.
    /// Raiz quadrada: com escala linear, uma stack de 4 GB apagaria todas as outras barras.
    public func share(of row: Row) -> Double {
        let order = arrangement.order == .cpu ? Arrangement.Order.cpu : row.isDisk ? .disk : .memory
        let peak = switch order { case .cpu: peakCPU; case .disk: peakDisk; default: peakMemory }
        return row.value(arrangement.order) == nil || peak <= 0 ? 0 : min(1, row.amount(order) / peak).squareRoot()
    }

    /// Dentro de uma linha aberta a comparação é entre os itens dela.
    public func share(of part: Row, in row: Row) -> Double {
        let order = arrangement.order == .cpu ? Arrangement.Order.cpu : .memory, peak = row.parts.map { $0.amount(order) }.max() ?? 0
        return peak <= 0 ? 0 : (part.amount(order) / peak).squareRoot()
    }

    // MARK: grupos

    private static func rows(_ project: Project, _ now: Date, named: Bool = false) -> [Row] {
        let cores = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
        var rows = project.stacks.map { row($0, now, cores, isStale: project.isStale($0, at: now)) } + project.sessions.map { grown(row($0, now, isStale: project.isStale($0, at: now)), $0.growth, now) } + project.worktrees.map { row($0, now) }
        if project.isSpared { rows = rows.map(spared) }
        guard named, project.path != nil else { return rows }
        // Fora do agrupamento por projeto, a linha precisa dizer de quem é. Vem no fim, para um nome comprido não esconder o estado.
        return rows.map { row in
            var row = row
            if row.title != project.name { row.detail += " · \(project.name)" }
            return row
        }
    }

    /// O usuário pediu para não sugerir: o item continua com o botão, sem destaque nem conta no que pede uma olhada.
    private static func spared(_ row: Row) -> Row {
        var row = row
        if row.tone == .safe || row.tone == .attention { row.tone = .quiet }
        row.action?.isRecommended = false
        return row
    }

    static func days(since date: Date, _ now: Date) -> String { "\(Int(now.timeIntervalSince(date) / 86_400)) d" }

    private static func projectGroups(
        _ snapshot: Snapshot, _ order: Arrangement.Order, hidden: Set<String>, holding: Set<String>, batches: [String: Batch], previous: Board?
    ) -> [Group] {
        let now = snapshot.generatedAt, old = Dictionary((previous?.groups ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return snapshot.projects.map { project in
            let id = project.id, before = old[id]
            let closing = batches[Batch.projectId(id)] ?? project.closing(at: now)
            let running = batches.values.filter { $0.kind == .task && $0.group == id }.sorted { $0.id < $1.id }
            let closed = hidden.union(closing?.isActive == true ? closing?.covered ?? [] : [])
            let tasks = running + Self.tasks(project, now, batches: batches, taken: closed.union(holding)), covered = closed.union(tasks.flatMap(\.covered)), all = rows(project, now)
            let rows = sorted(all.filter { !covered.contains($0.id) }, order)
            // Stack fica sempre à vista: costuma ser o item mais pesado do projeto.
            let shown = rows.filter { $0.needsAttention || $0.kind == .stack }
            return Group(
                id: id, title: project.name, memoryBytes: project.memoryBytes, diskBytes: project.diskBytes, cpu: all.reduce(0) { $0 + ($1.cpu ?? 0) },
                rows: stable(shown, before?.rows), quiet: stable(rows.filter { !shown.contains($0) }, before?.quiet),
                tasks: stable(tasks, before?.tasks), closing: closing, isProject: true
            )
        }
    }

    /// Tarefas concluídas a oferecer. Item em `taken` fica onde está: tem ação em curso, e o retorno aparece onde foi pedido.
    private static func tasks(_ project: Project, _ now: Date, batches: [String: Batch], taken: Set<String>) -> [Batch] {
        project.worktrees.compactMap { project.task($0, now: now) }.filter { batches[$0.id] == nil && taken.isDisjoint(with: $0.steps.map(\.id)) }
    }

    private static func looseGroups(_ rows: [Row], _ arrangement: Arrangement, _ previous: Board?) -> [Group] {
        switch arrangement.grouping {
        case .project: []
        case .none: rows.isEmpty ? [] : [group("tudo", "", rows, arrangement.order, visible: 40, previous)]
        case .provider: Provider.allCases.compactMap { provider in
            let own = rows.filter { $0.provider == provider }
            return own.isEmpty ? nil : group("provider|\(provider.rawValue)", provider.title, own, arrangement.order, visible: visibleRows, previous)
        }
        case .kind:
            [("Sessões de agente", [Row.Kind.session]), ("Docker", [.stack]), ("Worktrees", [.worktree]), ("Apps do Mac", [.app, .background])].compactMap { title, kinds in
                let own = rows.filter { kinds.contains($0.kind) }
                return own.isEmpty ? nil : group("tipo|\(title)", title, own, arrangement.order, visible: visibleRows, previous)
            }
        }
    }

    /// Grupo que mostra os maiores e recolhe o resto. Quem já está à vista não some só porque outro cresceu.
    private static func group(_ id: String, _ title: String, _ rows: [Row], _ order: Arrangement.Order, visible: Int, _ previous: Board?) -> Group {
        let before = previous?.groups.first { $0.id == id }, ordered = stable(sorted(rows, order), before.map { $0.rows + $0.quiet })
        // Recolher um item só gastaria a mesma linha.
        let visible = ordered.count == visible + 1 ? visible + 1 : visible
        return Group(
            id: id, title: title, memoryBytes: rows.filter { !$0.isDisk }.reduce(0) { $0 + ($1.bytes ?? 0) }, diskBytes: rows.filter(\.isDisk).reduce(0) { $0 + ($1.bytes ?? 0) },
            cpu: rows.reduce(0) { $0 + ($1.cpu ?? 0) }, rows: Array(ordered.prefix(visible)), quiet: Array(ordered.dropFirst(visible))
        )
    }

    private static func sorted(_ rows: [Row], _ order: Arrangement.Order) -> [Row] {
        // Em empate vale a ordem de chegada, que já vem por peso dentro de cada tipo.
        rows.enumerated().sorted { a, b in
            if order == .idle {
                let (x, y) = (a.element.since ?? .distantFuture, b.element.since ?? .distantFuture)
                return x == y ? a.offset < b.offset : x < y
            }
            let (x, y) = (a.element.amount(order), b.element.amount(order))
            if x != y { return x > y }
            let (m, n) = (a.element.amount(.disk), b.element.amount(.disk))
            return m == n ? a.offset < b.offset : m > n
        }.map(\.element)
    }

    private static func sorted(_ groups: [Group], _ order: Arrangement.Order) -> [Group] {
        func amount(_ group: Group) -> (Double, Double) {
            let memory = Double(group.memoryBytes), disk = Double(group.diskBytes)
            return switch order {
            case .memory: (memory, disk)
            case .cpu: (group.cpu, memory)
            case .disk: (disk, memory)
            case .idle: (-((group.rows + group.quiet).compactMap(\.since).min() ?? .distantFuture).timeIntervalSince1970, memory)
            }
        }
        // Os projetos vêm primeiro, porque é neles que está o que dá para encerrar.
        func last(_ group: Group) -> Int { group.id == ProjectGrouper.noProject ? 1 : group.id == machine ? 2 : 0 }
        return groups.enumerated().sorted { a, b in
            let (x, y) = (last(a.element), last(b.element))
            if x != y { return x < y }
            let (m, n) = (amount(a.element), amount(b.element))
            return m == n ? a.offset < b.offset : m > n
        }.map(\.element)
    }

    // MARK: linhas

    /// Todos os itens do retrato, um por linha, sem depender do agrupamento, do que está recolhido nem dos lotes.
    static func catalog(_ snapshot: Snapshot) -> [(project: String?, row: Row)] {
        snapshot.projects.flatMap { project in rows(project, snapshot.generatedAt).map { (project.path == nil ? nil : project.name, $0) } } 
            // Quem age é o item de dentro. As stacks já vieram com os projetos.
            + machineRows(snapshot).flatMap { row in row.parts.isEmpty ? [row] : row.parts.filter { $0.kind != .stack } }.map { (nil, $0) }
    }

    /// Lote que está na tela, oferecido ou em andamento.
    public func batch(_ id: String) -> Batch? { ([sweep].compactMap(\.self) + cards + groups.flatMap { $0.tasks + [$0.closing].compactMap(\.self) }).first { $0.id == id } }

    /// A linha onde quer que ela esteja na tela, inclusive dentro de outra.
    public func row(_ id: String) -> Row? {
        func find(_ rows: [Row]) -> Row? {
            for row in rows { if row.id == id { return row } else if let inner = find(row.parts) { return inner } }
            return nil
        }
        return find(groups.flatMap { $0.rows + $0.quiet }) ?? find(forgotten + repeated + ports + orphans + kept)
    }

    /// O pid muda a cada vez que o processo sobe, então a escolha vale pelo nome, pela pasta e pelo comando.
    static func keepKey(_ orphan: Orphan) -> String { "\(orphan.name)|\(orphan.cwd ?? "")|\(orphan.fingerprint)" }

    /// Chave guardada quando o usuário manda manter esta linha.
    static func keepKey(of row: Row) -> String { String(row.id.dropFirst(orphanPrefix.count).drop { $0 != "|" }.dropFirst()) }

    static func stable<T: Identifiable>(_ items: [T], _ previous: [T]?) -> [T] {
        guard let previous else { return items }
        let place = Dictionary(previous.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        return items.enumerated().sorted { a, b in
            (place[a.element.id] ?? .max, a.offset) < (place[b.element.id] ?? .max, b.offset)
        }.map(\.element)
    }

    /// Apps do Mac, o que o Docker ocupa além dos containers e a soma do segundo plano.
    private static func machineRows(_ snapshot: Snapshot) -> [Row] {
        var rows = snapshot.apps.map { app in
            grown(Row(
                id: rowId(app), kind: .app, title: app.name,
                detail: Format.count(app.processCount, "processo", "processos") + (app.hostedSessions > 0 ? " · " + Format.count(app.hostedSessions, "sessão nele", "sessões nele") : ""),
                tone: .quiet, bytes: app.memoryBytes, cpu: app.cpuPercent, provider: Provider(app), help: short(app.path),
                action: app.canQuit ? Action(
                    title: "Sair", confirmation: app.quittingWarning,
                    help: "Pede ao app para sair, como o ⌘Q. Se houver algo sem salvar, ele mesmo pergunta."
                ) : Action(title: "Ver", effect: .explain(app.explanation), help: "O que é e por que não dá para fechar por aqui")
            ), app.growth, snapshot.generatedAt)
        }
        if let docker = snapshot.docker { rows.append(row(docker, snapshot)) }
        if !snapshot.background.items.isEmpty { rows.append(row(snapshot.background, snapshot.generatedAt)) }
        return rows
    }

    /// O Docker por dentro: o que os containers usam, o que a máquina virtual guarda e ele inteiro.
    private static func row(_ docker: Background, _ snapshot: Snapshot) -> Row {
        let now = snapshot.generatedAt, cores = Double(max(snapshot.load.cores, 1))
        let stacks = snapshot.projects.flatMap { project in project.stacks.map { (stack: $0, isStale: project.isStale($0, at: now), isSpared: project.isSpared) } }
        let used = stacks.reduce(0) { $0 + $1.stack.memoryBytes }, spent = stacks.reduce(0) { $0 + $1.stack.cpuPercent } / cores
        let left = docker.memoryBytes - min(used, docker.memoryBytes), cpu = docker.cpuPercent.map { max(0, $0 - spent) }
        // Sem o consumo de todos, o que os containers usam apareceria como memória guardada.
        let isRead = stacks.allSatisfy(\.stack.hasUsage), isSilent = snapshot.warnings.contains { $0.hasPrefix("Docker") }
        var parts = stacks.map { item in
            var row = row(item.stack, now, cores, isStale: item.isStale)
            if item.stack.hasUsage { row.detail = weights(of: item.stack) }
            return item.isSpared ? spared(row) : row
        }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        if let app = snapshot.dockerApp {
            parts.append(Row(
                id: dockerMemoryId, kind: .background, title: "Memória guardada", detail: isRead ? "nenhum container está usando" : "medindo os containers", tone: .quiet, bytes: isRead ? left : nil, cpu: cpu, provider: .docker,
                help: "A máquina virtual do Docker pega memória quando precisa e demora a devolver. Reiniciar o Docker esvazia tudo.",
                action: Action(title: "Reiniciar", confirmation: app.restartingWarning, help: "Fecha e abre o Docker. Os containers que estão no ar sobem de novo.")
            ))
            parts.append(Row(
                id: dockerId, kind: .background, title: "Docker inteiro", detail: "os containers e a memória guardada", tone: .quiet, bytes: docker.memoryBytes, cpu: docker.cpuPercent, provider: .docker,
                action: Action(title: "Encerrar", confirmation: app.quittingWarning, help: "Encerra o Docker inteiro e libera até \(Format.size(docker.memoryBytes)).")
            ))
        }
        return Row(
            id: "docker|aberto", kind: .background, title: "Docker, além dos containers", detail: isSilent ? "o Docker não respondeu" : stacks.isEmpty ? "nenhum container no ar" : isRead ? "containers usam só \(Format.size(used))" : "medindo os containers", tone: .quiet,
            bytes: left, cpu: cpu, provider: .docker, help: "A máquina virtual do Docker guarda memória mesmo quando os containers não usam.",
            action: Action(title: "Abrir", effect: .open, help: "Mostra o que está ocupando e o que dá para parar"), parts: parts,
            footnote: snapshot.dockerApp == nil ? "Para devolver a memória guardada, encerre o programa que roda o Docker."
                : "Para ele guardar menos, baixe o limite de memória em Settings › Resources, no Docker."
        )
    }

    /// Quanto cada container usa, dos maiores para os menores.
    private static func weights(of stack: DockerStack) -> String {
        let sorted = stack.containers.sorted { ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0) }
        return sorted.prefix(3).map { container in
            shortName(container, in: stack) + (container.memoryBytes.map { " " + Format.size($0) } ?? "")
        }.joined(separator: " · ") + (sorted.count > 3 ? " · mais \(sorted.count - 3)" : "")
    }

    private static func shortName(_ container: DockerContainer, in stack: DockerStack) -> String {
        // O Compose monta o nome com o do projeto na frente e o número no fim.
        var name = container.name
        if name.hasPrefix(stack.name + "-") { name.removeFirst(stack.name.count + 1) }
        if name.hasSuffix("-1") { name.removeLast(2) }
        // O Supabase põe o serviço no meio: supabase_db_projeto.
        let words = name.split(separator: "_", maxSplits: 2)
        return words.count == 3 && words[0] == "supabase" ? String(words[1]) : name
    }

    private static let smallestProgram: UInt64 = 5 * 1_048_576

    private static func row(_ background: Background, _ now: Date) -> Row {
        let shown = background.items.enumerated().filter { $0.offset == 0 || $0.element.kind != .program || $0.element.memoryBytes >= smallestProgram }.map(\.element)
        let small = background.items.filter { !shown.contains($0) }, programs = background.items.filter { $0.kind == .program }.count, simulators = background.items.count - programs
        let growing = background.items.filter { $0.growth != nil }.count
        return Row(
            id: "segundo-plano", kind: .background, title: "Segundo plano",
            detail: [
                growing > 0 ? "\(growing) crescendo" : nil,
                simulators > 0 ? Format.count(simulators, "simulador ligado", "simuladores ligados") : nil, programs > 0 ? Format.count(programs, "programa", "programas") : nil,
            ].compactMap(\.self).joined(separator: " · "),
            tone: .quiet, bytes: background.memoryBytes, cpu: background.cpuPercent, help: "O que está rodando sem uma janela para mostrar. O que é do macOS não entra.",
            action: Action(title: "Abrir", effect: .open, help: "Mostra o que está rodando e o que dá para encerrar"), parts: shown.map { grown(row($0, now), $0.growth, now) },
            footnote: [
                small.isEmpty ? nil : "Mais \(Format.count(small.count, "programa pequeno", "programas pequenos")), \(Format.size(small.reduce(0) { $0 + $1.memoryBytes })).",
                background.asideBytes == 0 ? nil : "Fora desta conta: \(Format.size(background.asideBytes)) do macOS, de terminais abertos e do que sustenta suas sessões.",
            ].compactMap(\.self).joined(separator: " "),
            isGrowing: growing > 0
        )
    }

    /// Encerra as cópias de uma vez, dizendo quem fica sem a ferramenta.
    private static func ending(_ command: RepeatedCommand, _ copies: [(session: AgentSession, item: ProcessItem)]) -> Action {
        var reason = "Para liberar, feche as sessões que o abriram"
        if case .stays(let text)? = copies.first?.item.fate { reason = text }
        let copies = copies.filter { $0.item.question != nil }
        guard !copies.isEmpty else {
            return Action(title: "Ver", effect: .explain(reason), help: "Por que não dá para encerrar por aqui")
        }
        func names(_ sessions: [AgentSession]) -> String {
            var seen = Set<Int32>()
            let all = sessions.filter { seen.insert($0.pid).inserted }.map(\.displayName), hidden = all.count - 3
            return (all.prefix(3) + (hidden > 0 ? ["mais \(hidden)"] : [])).formatted(.list(type: .and).locale(Locale(identifier: "pt_BR")))
        }
        let sessions = copies.map(\.session), working = sessions.filter(\.isRunning)
        return Action(
            title: "Encerrar",
            confirmation: "\(names(sessions)) \(Set(sessions.map(\.pid)).count == 1 ? "pode" : "podem") ficar sem \(command.name) até reabrir a sessão. "
                + (working.isEmpty ? "" : "Trabalhando agora: \(names(working)). ") + "Encerrar \(Format.count(copies.count, "cópia", "cópias"))?",
            help: "Encerra as cópias de uma vez, com pergunta antes. As sessões continuam abertas."
        )
    }

    private static func grown(_ row: Row, _ growth: Growth?, _ now: Date) -> Row {
        guard let growth else { return row }
        var row = row
        row.isGrowing = true
        row.detail = "cresceu \(Format.size(growth.bytes)) em \(Format.elapsed(from: growth.since, to: now)) · " + row.detail
        row.help = [row.help, "A memória subiu e não voltou. Abra a linha para ver o que pesa."].compactMap(\.self).joined(separator: "\n")
        return row
    }

    private static func row(_ item: BackgroundItem, _ now: Date) -> Row {
        let isSimulator = item.kind != .program, processes = Format.count(item.processCount, "processo", "processos"), age = Format.elapsed(from: item.startedAt, to: now)
        return Row(
            id: rowId(item), kind: isSimulator ? .simulator : .program, title: item.name, detail: [item.folderName, isSimulator ? "simulador ligado há \(age)" : "no ar há \(age)", processes].compactMap(\.self).joined(separator: " · "),
            tone: .quiet, bytes: item.memoryBytes, cpu: item.cpuPercent, since: item.startedAt, help: isSimulator ? nil : short(item.path) + (item.folderName == nil ? "" : "\nem " + short(item.folder ?? "")),
            action: Action(
                title: isSimulator ? "Desligar" : "Encerrar", confirmation: item.endingWarning,
                help: isSimulator ? "Desliga o aparelho simulado, como no menu do Simulator. Dá para ligar de novo." : "Pede para ele sair. A Ronda não força."
            )
        )
    }

    private static func row(_ stack: DockerStack, _ now: Date, _ cores: Double, isStale: Bool) -> Row {
        let containers = Format.count(stack.containers.count, "container", "containers")
        let age = stack.startedAt.map { "no ar há \(Format.elapsed(from: $0, to: now))" }
        return Row(
            id: rowId(stack), kind: .stack, title: stack.name, detail: [containers, age].compactMap(\.self).joined(separator: " · "),
            tone: isStale ? .attention : .live, presence: !isStale ? .online : stack.hasUsage ? .offline : nil, bytes: stack.hasUsage ? stack.memoryBytes : nil,
            cpu: stack.hasUsage ? stack.cpuPercent / cores : nil, since: stack.startedAt, provider: .docker, help: stack.path.map(short),
            action: Action(
                title: "Parar", isRecommended: isStale && stack.stoppingWarning == nil, confirmation: stack.stoppingWarning,
                help: "Para \(containers)." + (stack.stoppingWarning == nil ? " Nada é apagado e dá para subir de novo." : "")
            )
        )
    }

    private static func row(_ session: AgentSession, _ now: Date, isStale: Bool) -> Row {
        let agent = Provider(session.agent).title
        let idle = session.lastActivity.map { "parada há \(Format.elapsed(from: $0, to: now))" }
            ?? "aberta há \(Format.elapsed(from: session.startedAt, to: now))"
        let (state, tone, presence): (String, Row.Tone, Row.Presence?) = switch session.status {
        // Quem espera resposta não é sobra, mesmo há dias.
        case "waiting": ("esperando você" + (isStale ? " há \(Format.elapsed(from: session.lastActivity ?? now, to: now))" : ""), isStale ? .attention : .live, .paused)
        case _ where isStale: (idle, .attention, .offline)
        case _ where session.isRunning && Staleness.isStale(session.lastActivity, at: now):
            // Não conta como parada, mas um comando esquecido há dias merece aparecer.
            ("rodando um comando há \(Format.elapsed(from: session.lastActivity ?? now, to: now))", .attention, .online)
        case "busy": ("trabalhando agora", .live, .online)
        case "shell": ("rodando um comando", .live, .online)
        // Sem estado nem atividade conhecida, não dá para dizer se está em pausa.
        default: (idle, .quiet, session.status == nil && session.lastActivity == nil ? nil : .paused)
        }
        return Row(
            id: rowId(session), kind: .session,
            title: session.displayName,
            detail: ([state] + (session.name == nil ? [] : [agent]) + (session.kind == "bg" ? ["segundo plano"] : [])).joined(separator: " · "),
            tone: tone, presence: presence, bytes: session.memoryBytes, cpu: session.cpuPercent, since: session.isRunning ? nil : session.lastActivity ?? session.startedAt, provider: Provider(session.agent),
            help: [session.cwd.map(short), session.host.map { "aberta em \($0)" }, "pid \(session.pid)"].compactMap(\.self).joined(separator: ", ")
                + (session.backgroundSession.map { "\nNão dá para fechar agora: mantém aberta a sessão em segundo plano \($0)." } ?? ""),
            action: session.backgroundSession.map {
                Action(title: "Ver", effect: .explain("Mantém aberta a sessão em segundo plano \($0). Feche aquela primeiro, e esta passa a poder ser fechada"), help: "Por que não dá para fechar agora")
            } ?? Action(
                title: session.isResumable ? "Fechar" : "Encerrar", isRecommended: isStale && session.closingWarning == nil,
                confirmation: session.closingWarning,
                help: session.isResumable ? "Fecha a sessão e o que ela abriu. A conversa fica salva para retomar pelo Histórico." : "Encerra a sessão e o que ela abriu. A Ronda não tem como retomar a conversa."
            )
        )
    }

    /// `showsAge`: a fila do trabalho esquecido já mostra a idade na coluna da direita.
    private static func row(_ worktree: Worktree, _ now: Date, showsAge: Bool = true) -> Row {
        let loose = Format.count(worktree.looseFiles, "arquivo solto", "arquivos soltos")
        let inside = Format.count(worktree.processesInside, "processo aberto", "processos abertos")
        let inUse = worktree.processesInside > 0
        let clean = worktree.ignoredFiles.isEmpty ? "limpa" : Format.count(worktree.ignoredFiles.count, "ignorado", "ignorados")
        let merged = worktree.pullRequest.map { "PR #\($0.number) mergeado" } ?? "já na main"
        let terminals = Format.count(worktree.idleTerminals, "terminal parado", "terminais parados")
        let idle = showsAge && worktree.isForgotten(at: now) ? worktree.lastTouched.map { "há \(Self.days(since: $0, now)) · " } ?? "" : ""
        let (detail, tone): (String, Row.Tone) = switch worktree.state {
        case .dead where !worktree.isLeftover(at: now): ("criada há pouco · na main", .quiet)
        case .dead: ("\(merged) · \(clean)", .safe)
        case .empty where !worktree.isLeftover(at: now): ("criada há pouco · ainda sem commit", .quiet)
        case .empty: ("nunca recebeu commit · \(clean)", .safe)
        case .doneInUse: ("\(merged) · \(inside)", .attention)
        case .uncommitted: inUse ? ("em uso agora · \(loose)", .live) : (idle + Format.count(worktree.looseFiles, "arquivo sem commit", "arquivos sem commit"), .attention)
        case .alive: inUse ? ("em uso agora" + (worktree.reason == nil ? " · fora da main" : ""), .live) : (idle + "tem commits fora da main", .quiet)
        case .unknown: (worktree.reason ?? "estado desconhecido", .unsure)
        }
        return Row(
            id: rowId(worktree), kind: .worktree, title: worktree.title,
            detail: detail, tone: tone, presence: tone == .live ? .online : nil, bytes: worktree.diskBytes, since: inUse ? nil : worktree.lastTouched, provider: .git, help: short(worktree.path) + (worktree.idleTerminals > 0 ? "\n\(terminals) nela" : ""),
            action: worktree.state.isDisposable ? Action(
                title: "Apagar", isRecommended: worktree.ignoredFiles.isEmpty && worktree.isLeftover(at: now), confirmation: ignoredWarning(worktree),
                help: "Move a pasta para a Lixeira. " + (worktree.branch == nil ? "Os commits já estão na main" : "A branch continua") + " e dá para restaurar." + (worktree.idleTerminals > 0 ? " Fica aberto: \(terminals)." : "")
            ) : worktree.state == .doneInUse ? Action(title: "Abrir", effect: .reveal(worktree.path), help: "Mostra a pasta no Finder. O trabalho já está na main, mas há processo aberto nela.")
                : Action(title: "Revisar", effect: .review, help: "Mostra o que está nela e ajuda a levar para a main."),
            removal: worktree.state.isDisposable || worktree.state == .doneInUse || inUse ? nil : Action(
                title: "Apagar a pasta", effect: worktree.folderRefusal.map { .explain("Não dá para apagar por aqui: \($0)") } ?? .end,
                help: "Apagar a pasta. Ela vai para a Lixeira, com pergunta antes, e dá para restaurar."
            )
        )
    }

    // MARK: linhas abertas

    /// A linha com o que há dentro dela, se estiver aberta.
    static func opened(_ row: Row, _ snapshot: Snapshot, _ open: Set<String>) -> Row {
        var row = row
        // O Docker e o segundo plano já vêm com os itens, e cada um deles também abre.
        guard row.parts.isEmpty else {
            row.opens = true
            row.parts = row.parts.map { opened($0, snapshot, open) }
            return row
        }
        let now = snapshot.generatedAt, isOpen = open.contains(row.id)
        if row.kind == .stack, let stack = snapshot.projects.lazy.flatMap(\.stacks).first(where: { rowId($0) == row.id }) {
            row.opens = !stack.containers.isEmpty
            if isOpen { row.parts = stack.containers.map { Self.row($0, in: stack, now, snapshot.load.cores) }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) } }
            return row
        }
        let items = snapshot.inside[row.id] ?? []
        // A sessão abre mesmo sem outros processos, para dizer do que se tratava.
        row.opens = !items.isEmpty || row.kind == .session
        if isOpen {
            row.parts = items.map { Self.row($0, now) }
            if row.kind == .app, items.contains(where: \.isPage) { row.footnote = "Só o navegador sabe qual processo é de qual aba. No Chrome, veja em Janela › Gerenciador de Tarefas." }
        }
        return row
    }

    static func row(_ item: ProcessItem, _ now: Date) -> Row {
        let others = item.pids.count - 1
        var row = Row(
            id: item.id, kind: .process, title: item.name,
            detail: [item.note, "há \(Format.elapsed(from: item.startedAt, to: now))", others > 0 ? Format.count(item.pids.count, "processo", "processos") : nil].compactMap(\.self).joined(separator: " · "),
            tone: .quiet, bytes: item.memoryBytes, cpu: item.cpuPercent, since: item.startedAt, help: [item.path.isEmpty ? nil : short(item.path), "pid \(item.pid)"].compactMap(\.self).joined(separator: "\n")
        )
        row.action = switch item.fate {
        case .ends(let question): Action(title: "Encerrar", confirmation: question, help: "Pede para ele sair, com pergunta antes. A Ronda não força.")
        case .stays(let reason): Action(title: "Ver", effect: .explain(reason), help: "Por que não dá para encerrar por aqui")
        }
        return row
    }

    /// Processo ou container de dentro de uma linha.
    static func inner(_ id: String, _ snapshot: Snapshot) -> Row? {
        if let item = snapshot.process(id) { return row(item, snapshot.generatedAt) }
        return snapshot.container(id).map { row($0.container, in: $0.stack, snapshot.generatedAt, snapshot.load.cores) }
    }

    /// A linha de quem ocupa uma porta, onde quer que ele apareça.
    static func owner(_ id: String, _ snapshot: Snapshot) -> Row? { owner(id, snapshot, catalog(snapshot)) }

    private static func owner(_ id: String, _ snapshot: Snapshot, _ catalog: [(project: String?, row: Row)]) -> Row? {
        // O programa pequeno só aparece somado no segundo plano.
        inner(id, snapshot) ?? snapshot.background.items.first { rowId($0) == id }.map { row($0, snapshot.generatedAt) } ?? catalog.first { $0.row.id == id }?.row
    }

    private static func portRows(_ snapshot: Snapshot) -> [Row] {
        guard !snapshot.ports.isEmpty else { return [] }
        let catalog = catalog(snapshot)
        return snapshot.ports.map { row($0, snapshot, catalog) }
    }

    /// A porta com o botão e a pergunta de quem a ocupa.
    private static func row(_ use: PortUse, _ snapshot: Snapshot, _ catalog: [(project: String?, row: Row)]) -> Row {
        let owner = use.owner.flatMap { Self.owner($0, snapshot, catalog) }, container = use.owner.flatMap(snapshot.container)
        // De dentro de uma sessão ou de um app, o nome do programa sozinho não diz de onde ele veio.
        let home = use.owner.flatMap { snapshot.process($0)?.owner }.flatMap { id in catalog.first { $0.row.id == id }?.row.title }
        let folder = snapshot.background.items.first { rowId($0) == use.owner }?.folderName
        let place = [container?.stack.name, home, folder, owner?.title].compactMap(\.self).first { $0 != use.name }
        var row = Row(
            id: rowId(use), kind: .port, title: "Porta \(use.port)", detail: [container.map { shortName($0.container, in: $0.stack) } ?? use.name, place, use.isLocalOnly ? nil : "aberta na rede"].compactMap(\.self).joined(separator: " · "),
            tone: .quiet, bytes: owner?.bytes, cpu: owner?.cpu, provider: owner?.provider ?? .machine,
            help: use.isLocalOnly ? "Só responde a este Mac." : "Outros aparelhos na mesma rede podem tentar se conectar."
        )
        if let action = owner?.action, action.effect == .end { row.action = action } else {
            var reason = use.explanation
            if case .explain(let text)? = owner?.action?.effect { reason = text }
            row.action = Action(title: "Ver", effect: .explain(reason), help: "Quem é e como liberar a porta")
        }
        return row
    }

    static func row(_ container: DockerContainer, in stack: DockerStack, _ now: Date, _ cores: Int) -> Row {
        Row(
            id: rowId(container), kind: .container, title: shortName(container, in: stack),
            detail: [container.startedAt.map { "no ar há \(Format.elapsed(from: $0, to: now))" }, container.isTemporary ? "temporário" : nil].compactMap(\.self).joined(separator: " · "),
            tone: .quiet, bytes: container.memoryBytes, cpu: container.cpuPercent.map { $0 / Double(max(cores, 1)) }, since: container.startedAt, provider: .docker, help: container.name,
            action: Action(title: "Parar", confirmation: stack.stoppingWarning(for: container), help: container.isTemporary ? "Para só este container, que some por ser temporário." : "Para só este container. Nada é apagado e dá para subir de novo.")
        )
    }

    private static func ignoredWarning(_ worktree: Worktree) -> String? {
        worktree.ignoredSummary.map { "Vão junto arquivos fora do git: \($0). Apagar?" }
    }

    static func rowId(_ use: PortUse) -> String { "porta|\(String(format: "%05d", use.port))|\(use.owner ?? "\(use.pid)")" }
    static func rowId(_ command: RepeatedCommand) -> String { "\(command.name)#\(command.fingerprint)" }
    static func rowId(_ stack: DockerStack) -> String { "stack|\(stack.name)" }
    static func rowId(_ session: AgentSession) -> String { "sessao|\(session.pid)|\(session.startedAt.timeIntervalSince1970)" }
    static func rowId(_ app: MachineApp) -> String { "app|\(app.pid)|\(app.startedAt.timeIntervalSince1970)" }
    static func rowId(_ item: BackgroundItem) -> String {
        backgroundPrefix + item.key
    }
    static let backgroundPrefix = "segundo-plano|"
    static let orphanPrefix = "orfao|"
    static func rowId(_ orphan: Orphan) -> String { "\(orphanPrefix)\(orphan.pid)|\(keepKey(orphan))" }
    static func rowId(_ container: DockerContainer) -> String { "container|\(container.id)" }
    static func rowId(_ worktree: Worktree) -> String { "worktree|\(worktree.path)" }

    /// Fim do caminho, que é a parte que identifica a pasta.
    private static func tail(_ path: String) -> String {
        path.split(separator: "/").suffix(2).joined(separator: "/")
    }

    private static func short(_ path: String) -> String {
        let home = NSHomeDirectory()
        return PathMatch.contains(home, path) ? "~" + path.dropFirst(home.count) : path
    }
}
