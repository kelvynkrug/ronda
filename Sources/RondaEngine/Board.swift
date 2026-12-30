import Foundation

/// O que o popover mostra, já decidido e em texto. A interface só desenha.
public struct Board: Sendable, Equatable {
    public struct Row: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable { case session, stack, worktree, repeated, orphan }
        /// `safe`: pode sair sem perda. `attention`: pede uma olhada. `live`: em uso agora. `quiet`: sem pendência.
        /// `unsure`: o app não conseguiu julgar.
        public enum Tone: Sendable { case safe, attention, live, quiet, unsure }

        public var id: String
        public var kind: Kind
        public var title: String
        public var detail: String
        public var tone: Tone
        public var bytes: UInt64?
        /// Caminho ou contexto completo, para a dica ao passar o mouse.
        public var help: String?
        public var action: Action?

        public var isDisk: Bool { kind == .worktree }
        public var needsAttention: Bool { tone == .safe || tone == .attention }
    }

    public struct Action: Sendable, Equatable {
        public var title: String
        /// Só o que pode sair sem perda ganha o botão cheio.
        public var isRecommended: Bool
        /// Pergunta feita antes de agir. `nil` quando não há o que confirmar.
        public var confirmation: String?
        public var help: String
    }

    public struct Group: Identifiable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var memoryBytes: UInt64
        public var diskBytes: UInt64
        public var rows: [Row]
        /// Itens sem pendência ou sem veredito, recolhidos numa linha só.
        public var quiet: [Row]

        public var quietSummary: String {
            let unsure = quiet.filter { $0.tone == .unsure }.count
            let sessions = quiet.filter { $0.kind == .session }.count, worktrees = quiet.filter { $0.kind == .worktree }.count - unsure
            let parts = [
                sessions > 0 ? Format.count(sessions, "sessão", "sessões") : nil,
                worktrees > 0 ? Format.count(worktrees, "worktree", "worktrees") : nil,
            ].compactMap(\.self)
            return [
                parts.isEmpty ? nil : parts.joined(separator: " e ") + " sem pendência",
                unsure > 0 ? Format.count(unsure, "worktree", "worktrees") + " sem veredito" : nil,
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

    public var memory: SystemMemory
    public var reclaimableBytes: UInt64
    public var needsAttention: Bool
    public var groups: [Group]
    public var repeated: [Row]
    public var orphans: [Row]
    /// Órfãos que o usuário mandou manter.
    public var kept: [Row]
    public var remote: Remote
    public var warnings: [String]

    /// Com `previous`, quem já estava na tela fica no lugar: reordenar a cada amostra faria as linhas pularem.
    /// Linhas em `holding` ficam como estavam mesmo que o item já tenha sumido, para mostrar o retorno da ação no lugar.
    public init(_ snapshot: Snapshot, keeping: Set<String> = [], holding: Set<String> = [], previous: Board? = nil) {
        let now = snapshot.generatedAt
        memory = snapshot.memory
        reclaimableBytes = snapshot.reclaimableBytes
        needsAttention = snapshot.needsAttention
        warnings = snapshot.warnings.filter { !$0.hasPrefix("Docker") }
        let worktrees = snapshot.projects.flatMap(\.worktrees)
        remote = worktrees.compactMap(\.lastFetch).min().map(Remote.read) ?? (worktrees.isEmpty ? .none : .unconfirmed)

        let old = Dictionary((previous?.groups ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh = snapshot.projects.map { project in
            let rows = project.stacks.map { Self.row($0, now) } + project.sessions.map { Self.row($0, now) }
                + project.worktrees.map(Self.row)
            let id = project.path ?? ProjectGrouper.noProject, before = old[id]
            // Stack fica sempre à vista: costuma ser o item mais pesado do projeto.
            let shown = rows.filter { $0.needsAttention || $0.kind == .stack }
            return Group(
                id: id, title: project.name, memoryBytes: project.memoryBytes, diskBytes: project.diskBytes,
                rows: Self.stable(shown, before?.rows), quiet: Self.stable(rows.filter { !shown.contains($0) }, before?.quiet)
            )
        }
        for before in previous?.groups ?? [] where (before.rows + before.quiet).contains(where: { holding.contains($0.id) }) {
            let index = fresh.firstIndex { $0.id == before.id } ?? fresh.count
            if index == fresh.count { fresh.append(Group(id: before.id, title: before.title, memoryBytes: 0, diskBytes: 0, rows: [], quiet: [])) }
            func hold(_ rows: [Row], _ old: [Row]) -> [Row] {
                Self.stable(rows.filter { !holding.contains($0.id) } + old.filter { holding.contains($0.id) }, old)
            }
            fresh[index].rows = hold(fresh[index].rows, before.rows)
            fresh[index].quiet = hold(fresh[index].quiet, before.quiet)
        }
        groups = Self.stable(fresh, previous?.groups)

        repeated = Self.stable(snapshot.repeatedCommands.enumerated().map { index, command in
            // Comandos diferentes podem ter o mesmo nome curto.
            let twin = snapshot.repeatedCommands[..<index].filter { $0.name == command.name }.count
            return Row(
                id: "\(command.name)#\(twin)", kind: .repeated, title: command.name,
                detail: "\(command.copies) cópias em \(command.sessionPids.count) sessões", tone: .quiet, bytes: command.memoryBytes,
                help: "Este peso já está somado nas sessões que abriram as cópias."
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

    private static func row(_ stack: DockerStack, _ now: Date) -> Row {
        let containers = Format.count(stack.containers.count, "container", "containers")
        let age = stack.startedAt.map { "no ar há \(Format.elapsed(from: $0, to: now))" }
        return Row(
            id: rowId(stack), kind: .stack, title: stack.name, detail: [containers, age].compactMap(\.self).joined(separator: " · "),
            tone: stack.isStale(at: now) ? .attention : .live, bytes: stack.hasUsage ? stack.memoryBytes : nil, help: [stack.hasUsage ? "CPU \(Int(stack.cpuPercent.rounded()))%" : nil, stack.path.map(short)].compactMap(\.self).joined(separator: "\n"),
            action: Action(
                title: "Parar", isRecommended: stack.isStale(at: now) && stack.stoppingWarning == nil, confirmation: stack.stoppingWarning,
                help: "Para \(containers)." + (stack.stoppingWarning == nil ? " Nada é apagado e dá para subir de novo." : "")
            )
        )
    }

    private static func row(_ session: AgentSession, _ now: Date) -> Row {
        let agent = session.agent == .claude ? "Claude" : "Codex"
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
            title: session.name ?? "Sessão \(agent)",
            detail: ([state] + (session.name == nil ? [] : [agent]) + (session.kind == "bg" ? ["segundo plano"] : [])).joined(separator: " · "),
            tone: tone, bytes: session.memoryBytes,
            help: [session.cwd.map(short), session.host.map { "aberta em \($0)" }, "pid \(session.pid)"].compactMap(\.self).joined(separator: ", ")
                + (session.backgroundSession.map { "\nNão dá para encerrar agora: mantém aberta a sessão em segundo plano \($0)." } ?? ""),
            action: session.backgroundSession != nil ? nil : Action(
                title: session.isResumable ? "Hibernar" : "Encerrar", isRecommended: session.isStale(at: now) && session.closingWarning == nil,
                confirmation: session.closingWarning,
                help: session.isResumable ? "Encerra a sessão e o que ela abriu. A conversa fica salva para retomar." : "Encerra a sessão e o que ela abriu."
            )
        )
    }

    private static func row(_ worktree: Worktree) -> Row {
        let loose = Format.count(worktree.looseFiles, "arquivo solto", "arquivos soltos")
        let inside = Format.count(worktree.processesInside, "processo aberto", "processos abertos")
        let inUse = worktree.processesInside > 0
        let clean = worktree.ignoredFiles.isEmpty ? "limpa" : Format.count(worktree.ignoredFiles.count, "ignorado", "ignorados")
        let (detail, tone): (String, Row.Tone) = switch worktree.state {
        case .dead: ("já na main · \(clean)", .safe)
        case .empty: ("nunca recebeu commit · \(clean)", .safe)
        case .doneInUse: ("já na main · \(inside)", .attention)
        case .uncommitted: inUse ? ("em uso agora · \(loose)", .live) : ("sem commit · \(loose)", .attention)
        case .alive: inUse ? ("em uso agora" + (worktree.reason == nil ? " · fora da main" : ""), .live) : ("tem commits fora da main", .quiet)
        case .unknown: (worktree.reason ?? "estado desconhecido", .unsure)
        }
        return Row(
            id: rowId(worktree), kind: .worktree, title: worktree.branch ?? (worktree.path as NSString).lastPathComponent,
            detail: detail, tone: tone, bytes: worktree.diskBytes, help: short(worktree.path),
            action: worktree.state.isDisposable ? Action(
                title: "Apagar", isRecommended: worktree.ignoredFiles.isEmpty, confirmation: ignoredWarning(worktree),
                help: "Move a pasta para a Lixeira. A branch continua e dá para restaurar."
            ) : nil
        )
    }

    /// Arquivos ignorados não estão no git: depois de esvaziar a Lixeira, não há outra cópia.
    private static func ignoredWarning(_ worktree: Worktree) -> String? {
        guard !worktree.ignoredFiles.isEmpty else { return nil }
        let names = worktree.ignoredFiles.prefix(3).joined(separator: ", "), rest = worktree.ignoredFiles.count - 3
        return "Vão junto arquivos fora do git: \(names)\(rest > 0 ? " e mais \(rest)" : ""). Apagar?"
    }

    static func rowId(_ stack: DockerStack) -> String { "stack|\(stack.name)" }
    static func rowId(_ session: AgentSession) -> String { "sessao|\(session.pid)|\(session.startedAt.timeIntervalSince1970)" }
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
