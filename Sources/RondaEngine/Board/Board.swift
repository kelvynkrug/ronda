import Foundation

/// O que o popover mostra, já decidido e em texto. A interface só desenha.
public struct Board: Sendable, Equatable {
    public struct Row: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable { case session, stack, worktree, app, repeated, orphan, background }
        /// `safe`: pode sair sem perda. `attention`: pede uma olhada. `live`: em uso agora. `quiet`: sem pendência.
        /// `unsure`: o app não conseguiu julgar.
        public enum Tone: Sendable { case safe, attention, live, quiet, unsure }

        public var id: String
        public var kind: Kind
        public var title: String
        public var detail: String
        public var tone: Tone
        public var bytes: UInt64?
        /// Fatia da CPU inteira, de 0 a 100. `nil` quando o item não usa CPU ou ainda não foi medido.
        public var cpu: Double?
        /// Desde quando está sem uso, ou no ar no caso do Docker.
        public var since: Date?
        public var provider = Provider.machine
        /// Caminho ou contexto completo, para a dica ao passar o mouse.
        public var help: String?
        public var action: Action?

        public var isDisk: Bool { kind == .worktree }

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
        public var needsAttention: Bool { tone == .safe || tone == .attention }
    }

    public struct Action: Sendable, Equatable {
        public enum Effect: Sendable, Equatable {
            /// Encerra o item, com pergunta quando há risco.
            case end
            /// Não há o que encerrar com segurança: conta o que é e o que fazer.
            case explain(String)
            /// Mostra a pasta no Finder.
            case reveal(String)
            /// Abre a folha da worktree.
            case review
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

        public var needsAttention: Bool { !tasks.isEmpty || (rows + quiet).contains(where: \.needsAttention) }

        public func weight(_ order: Arrangement.Order) -> String {
            if order == .cpu { return Format.percent(cpu) }
            let memory = memoryBytes > 0 && order != .disk ? Format.size(memoryBytes) : nil, disk = diskBytes > 0 ? Format.size(diskBytes) + " em disco" : nil
            return [memory, disk].compactMap(\.self).joined(separator: " · ")
        }

        public var quietSummary: String {
            guard isProject else { return "mais " + Format.count(quiet.count, "item", "itens") }
            let unsure = quiet.filter { $0.tone == .unsure }.count
            let sessions = quiet.filter { $0.kind == .session }.count, worktrees = quiet.filter { $0.kind == .worktree }.count - unsure
            let parts = [
                sessions > 0 ? Format.count(sessions, "sessão", "sessões") : nil,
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
    public var orphans: [Row]
    /// Órfãos que o usuário mandou manter.
    public var kept: [Row]
    public var remote: Remote
    public var warnings: [String]

    /// Quantas linhas um grupo que não é projeto mostra antes de recolher o resto.
    private static let visibleRows = 8, visibleApps = 5
    static let machine = "maquina", dockerId = "docker"

    /// Com `previous`, quem já estava na tela fica no lugar: reordenar a cada amostra faria as linhas pularem.
    /// Linhas em `holding` ficam como estavam mesmo que o item já tenha sumido, para mostrar o retorno da ação no lugar.
    /// `batches` são os lotes em confirmação, em andamento ou recém-terminados.
    public init(
        _ snapshot: Snapshot, arrangement: Arrangement = Arrangement(), keeping: Set<String> = [], holding: Set<String> = [],
        batches: [String: Batch] = [:], previous: Board? = nil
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
        for before in previous?.groups ?? [] {
            let held = batches.values.filter { $0.group == before.id }
            guard !held.isEmpty || (before.rows + before.quiet).contains(where: { holding.contains($0.id) }) else { continue }
            let index = fresh.firstIndex { $0.id == before.id } ?? fresh.count
            if index == fresh.count {
                var empty = before
                (empty.memoryBytes, empty.diskBytes, empty.cpu, empty.rows, empty.quiet) = (0, 0, 0, [], [])
                empty.tasks = held.filter { $0.kind == .task }.sorted { $0.id < $1.id }
                empty.closing = held.first { $0.kind == .project }
                fresh.append(empty)
            }
            func hold(_ rows: [Row], _ old: [Row]) -> [Row] {
                Self.stable(rows.filter { !holding.contains($0.id) } + old.filter { holding.contains($0.id) }, old)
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

        repeated = Self.stable(snapshot.repeatedCommands.enumerated().map { index, command in
            // Comandos diferentes podem ter o mesmo nome curto.
            let twin = snapshot.repeatedCommands[..<index].filter { $0.name == command.name }.count
            return Row(
                id: "\(command.name)#\(twin)", kind: .repeated, title: command.name,
                detail: "\(command.copies) cópias em \(command.sessionPids.count) sessões", tone: .quiet, bytes: command.memoryBytes,
                help: "Cada sessão abre a própria cópia. O peso já está somado nas sessões, e hibernar uma delas encerra a cópia dela."
            )
        }, previous?.repeated)

        let orphanRows = snapshot.orphans.map { orphan in
            (keeping.contains(Self.keepKey(orphan)), Row(
                id: "\(orphan.pid)|\(Self.keepKey(orphan))", kind: .orphan, title: orphan.name,
                detail: "no ar há \(Format.elapsed(from: orphan.startedAt, to: now))" + (orphan.cwd.flatMap { $0 == "/" ? nil : $0 }.map { " · \(Self.tail($0))" } ?? ""),
                tone: .attention, bytes: orphan.memoryBytes, help: "pid \(orphan.pid)" + (orphan.cwd.map { ", em \($0)" } ?? "")
            ))
        }
        orphans = Self.stable(orphanRows.filter { !$0.0 }.map(\.1), previous?.orphans)
        kept = orphanRows.filter(\.0).map(\.1)
    }

    private let peakMemory: Double, peakDisk: Double, peakCPU: Double

    /// Comprimento da barra, de 0 a 1, contra o maior item da mesma medida.
    /// Raiz quadrada: com escala linear, uma stack de 4 GB apagaria todas as outras barras.
    public func share(of row: Row) -> Double {
        let order = arrangement.order == .cpu ? Arrangement.Order.cpu : row.isDisk ? .disk : .memory
        let peak = switch order { case .cpu: peakCPU; case .disk: peakDisk; default: peakMemory }
        return row.value(arrangement.order) == nil || peak <= 0 ? 0 : min(1, row.amount(order) / peak).squareRoot()
    }

    // MARK: grupos

    private static func rows(_ project: Project, _ now: Date, named: Bool = false) -> [Row] {
        let cores = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
        let rows = project.stacks.map { row($0, now, cores, isStale: project.isStale($0, at: now)) } + project.sessions.map { row($0, now) } + project.worktrees.map { row($0, now) }
        guard named, project.path != nil else { return rows }
        // Fora do agrupamento por projeto, a linha precisa dizer de quem é. Vem no fim, para um nome comprido não esconder o estado.
        return rows.map { row in
            var row = row
            if row.title != project.name { row.detail += " · \(project.name)" }
            return row
        }
    }

    private static func projectGroups(
        _ snapshot: Snapshot, _ order: Arrangement.Order, hidden: Set<String>, holding: Set<String>, batches: [String: Batch], previous: Board?
    ) -> [Group] {
        let now = snapshot.generatedAt, old = Dictionary((previous?.groups ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return snapshot.projects.map { project in
            let id = project.path ?? ProjectGrouper.noProject, before = old[id]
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
        snapshot.projects.flatMap { project in rows(project, snapshot.generatedAt).map { (project.path == nil ? nil : project.name, $0) } } + machineRows(snapshot).map { (nil, $0) }
    }

    /// Lote que está na tela, oferecido ou em andamento.
    func batch(_ id: String) -> Batch? { ([sweep].compactMap(\.self) + cards + groups.flatMap(\.tasks)).first { $0.id == id } }

    /// O pid muda a cada vez que o processo sobe, então a escolha vale pelo nome, pela pasta e pelo comando.
    static func keepKey(_ orphan: Orphan) -> String { "\(orphan.name)|\(orphan.cwd ?? "")|\(orphan.fingerprint)" }

    /// Chave guardada quando o usuário manda manter esta linha.
    static func keepKey(of row: Row) -> String { String(row.id.drop { $0 != "|" }.dropFirst()) }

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
            Row(
                id: rowId(app), kind: .app, title: app.name,
                detail: Format.count(app.processCount, "processo", "processos") + (app.hostedSessions > 0 ? " · " + Format.count(app.hostedSessions, "sessão nele", "sessões nele") : ""),
                tone: .quiet, bytes: app.memoryBytes, cpu: app.cpuPercent, provider: Provider(app), help: short(app.path),
                action: app.canQuit ? Action(
                    title: "Sair", confirmation: app.quittingWarning,
                    help: "Pede ao app para sair, como o ⌘Q. Se houver algo sem salvar, ele mesmo pergunta."
                ) : Action(title: "Ver", effect: .explain(app.explanation), help: "O que é e por que não dá para fechar por aqui")
            )
        }
        if let docker = snapshot.docker {
            let stacks = snapshot.projects.flatMap(\.stacks), used = stacks.reduce(0) { $0 + $1.memoryBytes }
            let cores = Double(max(snapshot.load.cores, 1)), spent = stacks.reduce(0) { $0 + $1.cpuPercent } / cores
            rows.append(Row(
                id: dockerId, kind: .background, title: "Docker, além dos containers", detail: "de \(Format.size(docker.memoryBytes)) reservados", tone: .quiet,
                bytes: docker.memoryBytes - min(used, docker.memoryBytes), cpu: docker.cpuPercent.map { max(0, $0 - spent) }, provider: .docker,
                help: "A máquina virtual do Docker guarda memória mesmo quando os containers não usam. Ela só devolve tudo quando o Docker é encerrado.",
                action: snapshot.dockerApp.map {
                    Action(title: "Encerrar", confirmation: $0.quittingWarning, help: "Encerra o Docker inteiro e libera até \(Format.size(docker.memoryBytes)).")
                } ?? Action(title: "Ver", effect: .explain("É a memória que a máquina virtual guarda além do que os containers usam. Para devolver, encerre o programa que roda o Docker."), help: "O que é")
            ))
        }
        if snapshot.background.processCount > 0 {
            rows.append(Row(
                id: "segundo-plano", kind: .background, title: "Segundo plano", detail: Format.count(snapshot.background.processCount, "processo", "processos"),
                tone: .quiet, bytes: snapshot.background.memoryBytes, cpu: snapshot.background.cpuPercent,
                help: "Soma dos seus processos sem um app para mostrar. Os do próprio sistema não entram.",
                action: Action(
                    title: "Ver", effect: .explain("Processos soltos, sem um app por trás" + MachineApp.list(snapshot.background.largest) + ". A Ronda não os encerra porque não dá para saber o que depende deles"),
                    help: "Os maiores processos desta soma"
                )
            ))
        }
        return rows
    }

    private static func row(_ stack: DockerStack, _ now: Date, _ cores: Double, isStale: Bool) -> Row {
        let containers = Format.count(stack.containers.count, "container", "containers")
        let age = stack.startedAt.map { "no ar há \(Format.elapsed(from: $0, to: now))" }
        return Row(
            id: rowId(stack), kind: .stack, title: stack.name, detail: [containers, age].compactMap(\.self).joined(separator: " · "),
            tone: isStale ? .attention : .live, bytes: stack.hasUsage ? stack.memoryBytes : nil,
            cpu: stack.hasUsage ? stack.cpuPercent / cores : nil, since: stack.startedAt, provider: .docker, help: stack.path.map(short),
            action: Action(
                title: "Parar", isRecommended: isStale && stack.stoppingWarning == nil, confirmation: stack.stoppingWarning,
                help: "Para \(containers)." + (stack.stoppingWarning == nil ? " Nada é apagado e dá para subir de novo." : "")
            )
        )
    }

    private static func row(_ session: AgentSession, _ now: Date) -> Row {
        let agent = Provider(session.agent).title
        let idle = session.lastActivity.map { "parada há \(Format.elapsed(from: $0, to: now))" }
            ?? "aberta há \(Format.elapsed(from: session.startedAt, to: now))"
        let (state, tone): (String, Row.Tone) = switch session.status {
        case _ where session.isStale(at: now): (idle, .attention)
        case _ where session.isRunning && Staleness.isStale(session.lastActivity, at: now):
            // Não conta como parada, mas um comando esquecido há dias merece aparecer.
            ("rodando um comando há \(Format.elapsed(from: session.lastActivity ?? now, to: now))", .attention)
        case "busy": ("trabalhando agora", .live)
        case "shell": ("rodando um comando", .live)
        case "waiting": ("esperando você", .live)
        default: (idle, .quiet)
        }
        return Row(
            id: rowId(session), kind: .session,
            title: session.displayName,
            detail: ([state] + (session.name == nil ? [] : [agent]) + (session.kind == "bg" ? ["segundo plano"] : [])).joined(separator: " · "),
            tone: tone, bytes: session.memoryBytes, cpu: session.cpuPercent, since: session.isRunning ? nil : session.lastActivity ?? session.startedAt, provider: Provider(session.agent),
            help: [session.cwd.map(short), session.host.map { "aberta em \($0)" }, "pid \(session.pid)"].compactMap(\.self).joined(separator: ", ")
                + (session.backgroundSession.map { "\nNão dá para encerrar agora: mantém aberta a sessão em segundo plano \($0)." } ?? ""),
            action: session.backgroundSession.map {
                Action(title: "Ver", effect: .explain("Mantém aberta a sessão em segundo plano \($0). Encerre aquela primeiro, e esta passa a poder ser encerrada"), help: "Por que não dá para encerrar agora")
            } ?? Action(
                title: session.isResumable ? "Hibernar" : "Encerrar", isRecommended: session.isStale(at: now) && session.closingWarning == nil,
                confirmation: session.closingWarning,
                help: session.isResumable ? "Encerra a sessão e o que ela abriu. A conversa fica salva para retomar." : "Encerra a sessão e o que ela abriu."
            )
        )
    }

    private static func row(_ worktree: Worktree, _ now: Date) -> Row {
        let loose = Format.count(worktree.looseFiles, "arquivo solto", "arquivos soltos")
        let inside = Format.count(worktree.processesInside, "processo aberto", "processos abertos")
        let inUse = worktree.processesInside > 0
        let clean = worktree.ignoredFiles.isEmpty ? "limpa" : Format.count(worktree.ignoredFiles.count, "ignorado", "ignorados")
        let merged = worktree.pullRequest.map { "PR #\($0.number) mergeado" } ?? "já na main"
        let terminals = Format.count(worktree.idleTerminals, "terminal parado", "terminais parados")
        let (detail, tone): (String, Row.Tone) = switch worktree.state {
        case .dead: ("\(merged) · \(clean)", .safe)
        case .empty where !worktree.isLeftover(at: now): ("criada há pouco · ainda sem commit", .quiet)
        case .empty: ("nunca recebeu commit · \(clean)", .safe)
        case .doneInUse: ("\(merged) · \(inside)", .attention)
        case .uncommitted: inUse ? ("em uso agora · \(loose)", .live) : ("sem commit · \(loose)", .attention)
        case .alive: inUse ? ("em uso agora" + (worktree.reason == nil ? " · fora da main" : ""), .live) : ("tem commits fora da main", .quiet)
        case .unknown: (worktree.reason ?? "estado desconhecido", .unsure)
        }
        return Row(
            id: rowId(worktree), kind: .worktree, title: worktree.branch ?? (worktree.path as NSString).lastPathComponent,
            detail: detail, tone: tone, bytes: worktree.diskBytes, provider: .git, help: short(worktree.path) + (worktree.idleTerminals > 0 ? "\n\(terminals) nela" : ""),
            action: worktree.state.isDisposable ? Action(
                title: "Apagar", isRecommended: worktree.ignoredFiles.isEmpty && worktree.isLeftover(at: now), confirmation: ignoredWarning(worktree),
                help: "Move a pasta para a Lixeira. A branch continua e dá para restaurar." + (worktree.idleTerminals > 0 ? " Fica aberto: \(terminals)." : "")
            ) : worktree.state == .doneInUse ? Action(title: "Abrir", effect: .reveal(worktree.path), help: "Mostra a pasta no Finder. " + staying(worktree))
                : Action(title: "Revisar", effect: .review, help: "Mostra o que está nela e ajuda a levar para a main. " + staying(worktree))
        )
    }

    /// Por que a Ronda não oferece apagar.
    private static func staying(_ worktree: Worktree) -> String {
        switch worktree.state {
        case .doneInUse: "O trabalho já está na main, mas há processo aberto nela."
        case .unknown: "A Ronda não conseguiu confirmar se há trabalho só nela, então não a apaga."
        case .uncommitted, .alive, .dead, .empty: "Há trabalho nela que não está na main, então a Ronda não a apaga."
        }
    }

    private static func ignoredWarning(_ worktree: Worktree) -> String? {
        worktree.ignoredSummary.map { "Vão junto arquivos fora do git: \($0). Apagar?" }
    }

    static func rowId(_ stack: DockerStack) -> String { "stack|\(stack.name)" }
    static func rowId(_ session: AgentSession) -> String { "sessao|\(session.pid)|\(session.startedAt.timeIntervalSince1970)" }
    static func rowId(_ app: MachineApp) -> String { "app|\(app.pid)|\(app.startedAt.timeIntervalSince1970)" }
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
