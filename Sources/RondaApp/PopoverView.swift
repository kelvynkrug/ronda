import RondaEngine
import RondaPanel
import SwiftUI

struct PopoverView: View {
    enum Screen { case list, history, rules, disk, conversation, worktree }

    let monitor: RondaMonitor
    let conversation: Conversation
    let panel: Panel
    /// Fixa nas capturas. No app, acompanha a tela.
    var height: CGFloat?
    @State private var available = Self.availableHeight
    var showsWarnings = false
    var startsExpanded = false
    @State var screen = Screen.list
    var shownGauge: Meter.Kind?
    var sampleMetric: Baseline.Summary?
    @State private var hasMoreBelow = false

    /// A mesma em todas as telas: a janela da barra de menu não encolhe junto com o conteúdo, e o que sobra dela fica transparente.
    private static var availableHeight: CGFloat { max(440, min(760, (NSScreen.main?.visibleFrame.height ?? 800) - 24)) }

    /// A folha cobre a lista ou a conversa de onde foi aberta, e ao fechar volta para lá.
    private var shown: Screen { monitor.review == nil ? screen : .worktree }

    var body: some View {
        VStack(spacing: 0) {
            if let board = monitor.board {
                switch shown {
                case .worktree: if let review = monitor.review { WorktreeHeader(monitor: monitor, review: review) }
                case .history: HistoryHeader { screen = .list }
                case .rules: RulesHeader { screen = .list }
                case .disk: DiskHeader(monitor: monitor) { screen = .list }
                case .conversation: ConversationHeader(conversation: conversation) { screen = .list }
                case .list:
                    HeaderView(monitor: monitor, board: board, openHistory: { screen = .history }, openRules: { screen = .rules }, isPinned: showsWarnings).zIndex(2)
                    GaugesView(gauges: board.gauges, trends: monitor.trends, openDisk: { screen = .disk }, shown: shownGauge).padding(.bottom, 6).zIndex(1)
                }
                ScrollViewReader { scroll in
                    ScrollView {
                        switch shown {
                        case .worktree: if let review = monitor.review { WorktreeSheet(monitor: monitor, review: review) }
                        case .list: content(board)
                        case .history: HistoryView(monitor: monitor, sampleMetric: sampleMetric)
                        case .rules: RulesView(monitor: monitor, panel: panel)
                        case .disk: DiskView(monitor: monitor, revealed: startsExpanded ? [.images] : [])
                        case .conversation: ConversationView(monitor: monitor, conversation: conversation)
                        }
                    }
                    .onChange(of: conversation.turns.last, initial: true) { show(conversation.turns.last, scroll) }
                }
                // Cada tela começa na sua posição.
                .id(shown)
                .frame(maxHeight: .infinity)
                .scrollBounceBehavior(.basedOnSize)
                // A barra fixa do sistema tiraria os pesos do alinhamento; o esmaecido avisa que há mais.
                .scrollIndicators(.never)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(hasMoreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 30)
                    }
                }
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 4 } action: { hasMoreBelow = $1 }
                switch shown {
                case .worktree: if let review = monitor.review { WorktreeActionBar(monitor: monitor, review: review) }
                case .list: AskBar(conversation: conversation) { screen = .conversation }
                case .conversation: AskField(conversation: conversation)
                case .history, .rules, .disk: EmptyView()
                }
            } else {
                loading.frame(maxHeight: .infinity)
            }
        }
        .frame(width: Theme.largura, height: height ?? available)
        // Ao abrir, a tela principal passa a ser a do popover, que pode estar em outro monitor.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in available = Self.availableHeight }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in available = Self.availableHeight }
        .foregroundStyle(Theme.texto)
        .background(LinearGradient(colors: [Theme.topo, Theme.fundo], startPoint: .top, endPoint: .init(x: 0.5, y: 0.45)))
        .hintLayer()
        .preferredColorScheme(.dark)
    }

    /// Traz a última pergunta para o topo, com a resposta logo abaixo: uma resposta longa se lê do começo.
    private func show(_ turn: Conversation.Turn?, _ scroll: ScrollViewProxy) {
        guard shown == .conversation, let turn else { return }
        DispatchQueue.main.async { scroll.scrollTo(turn.id, anchor: .top) }
    }

    private func content(_ board: Board) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let sweep = board.sweep {
                Group { if sweep.isActive { BatchCard(monitor: monitor, batch: sweep) } else { SweepCard(monitor: monitor, sweep: sweep) } }.padding(.bottom, 8)
            }
            ArrangementBar(monitor: monitor).padding(.bottom, 6)
            ForEach(board.cards) { BatchCard(monitor: monitor, batch: $0) }
            ForEach(board.groups) { GroupView(monitor: monitor, board: board, group: $0, startsExpanded: startsExpanded) }
            if !board.forgotten.isEmpty { forgotten(board.forgotten) }
            // O mostrador também abre, mas nada nele diz que há simuladores e imagens lá dentro.
            SectionHeader(title: "Disco", weight: "simuladores, Docker e npm", isExpanded: false, opensScreen: true) { screen = .disk }
            if !board.repeated.isEmpty { repeated(board.repeated) }
            if !board.ports.isEmpty { ports(board.ports) }
            OrphansView(monitor: monitor, orphans: board.orphans, kept: board.kept)
        }
        .padding(EdgeInsets(top: 2, leading: 12, bottom: 12, trailing: 12))
    }

    @ViewBuilder private func forgotten(_ rows: [Board.Row]) -> some View {
        let isOpen = startsExpanded || monitor.isExpanded("esquecido", default: false)
        SectionHeader(title: "Trabalho esquecido", weight: Format.count(rows.count, "worktree", "worktrees"), isExpanded: isOpen) { monitor.setExpanded("esquecido", !isOpen) }
        if isOpen {
            Text("Fora da main e sem ninguém mexer há mais de 3 dias, começando pelo mais antigo. Revise para levar para a main, ou apague a pasta.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.mudo).padding(.horizontal, 10).padding(.bottom, 6)
            Card { ForEach(rows) { ActionRow(monitor: monitor, row: $0, value: $0.age, share: nil) } }
        }
    }

    @ViewBuilder private func ports(_ rows: [Board.Row]) -> some View {
        let isOpen = startsExpanded || monitor.isExpanded("portas", default: false)
        SectionHeader(title: "Portas em uso", weight: "\(rows.count)", isExpanded: isOpen) { monitor.setExpanded("portas", !isOpen) }
        if isOpen {
            Text("Encerrar quem está na porta a libera. As de programas do sistema que a Ronda não pode ler ficam de fora.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.mudo).padding(.horizontal, 10).padding(.bottom, 6)
            Card { ForEach(rows) { ActionRow(monitor: monitor, row: $0, value: $0.bytes == nil ? nil : $0.value(.memory), share: nil) } }
        }
    }

    @ViewBuilder private func repeated(_ rows: [Board.Row]) -> some View {
        let isOpen = startsExpanded || monitor.isExpanded("repetidos", default: false), peak = Double(rows.compactMap(\.bytes).max() ?? 1)
        SectionHeader(title: "MCPs repetidos", weight: Format.size(rows.reduce(0) { $0 + ($1.bytes ?? 0) }), isExpanded: isOpen) {
            monitor.setExpanded("repetidos", !isOpen)
        }
        if isOpen {
            Text("Cada sessão abre a própria cópia, e o peso já está somado nela. Encerre todas pelo botão, ou clique na linha para escolher.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.mudo).padding(.horizontal, 10).padding(.bottom, 6)
            Card {
                ForEach(rows) { row in
                    ActionRow(monitor: monitor, row: row, value: row.value(.memory), share: (Double(row.bytes ?? 0) / max(peak, 1)).squareRoot())
                    if row.opens, monitor.isOpen(row) { RowParts(monitor: monitor, board: nil, row: row) }
                }
            }
        }
    }

    private var loading: some View {
        VStack(spacing: 10) {
            SpinningRadar(size: 38)
            Text("Dando a primeira volta").font(Theme.rounded(14))
            Text("Lendo processos, containers e worktrees.").font(.system(size: 12)).foregroundStyle(Theme.mudo)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }
}

struct SpinningRadar: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTurning = false

    var body: some View {
        RadarMark(size: size)
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 2.4).repeatForever(autoreverses: false), value: isTurning)
            .onAppear { isTurning = !reduceMotion }
    }
}
