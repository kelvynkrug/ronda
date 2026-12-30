import RondaEngine
import SwiftUI

struct PopoverView: View {
    let monitor: RondaMonitor
    var maxBodyHeight = Self.availableHeight
    var startsExpanded = false
    @State var showsHistory = false
    var shownGauge: Meter.Kind?
    @State private var contentHeight: CGFloat = 0
    @State private var hasMoreBelow = false

    /// Deixa espaço para o topo e a barra de menu.
    private static var availableHeight: CGFloat { max(280, min(600, (NSScreen.main?.visibleFrame.height ?? 800) - 220)) }
    /// A dica dos mostradores abre por cima da lista e precisa caber na janela.
    private static let minimumHeight: CGFloat = 230

    var body: some View {
        VStack(spacing: 0) {
            if let board = monitor.board {
                if showsHistory {
                    HistoryHeader { showsHistory = false }
                } else {
                    HeaderView(monitor: monitor, board: board, showsHistory: $showsHistory)
                    GaugesView(gauges: board.gauges, trends: monitor.trends, shown: shownGauge).padding(.bottom, 6).zIndex(1)
                }
                ScrollView {
                    Group { if showsHistory { HistoryView(monitor: monitor) } else { content(board) } }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: max(Self.minimumHeight, min(contentHeight, maxBodyHeight)))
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
            } else {
                loading
            }
        }
        .frame(width: Theme.largura)
        .foregroundStyle(Theme.texto)
        .background(LinearGradient(colors: [Theme.topo, Theme.fundo], startPoint: .top, endPoint: .init(x: 0.5, y: 0.45)))
        .preferredColorScheme(.dark)
    }

    private func content(_ board: Board) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let sweep = board.sweep {
                Group { if sweep.isActive { BatchCard(monitor: monitor, batch: sweep) } else { SweepCard(monitor: monitor, sweep: sweep) } }.padding(.bottom, 8)
            }
            ArrangementBar(monitor: monitor).padding(.bottom, 6)
            ForEach(board.cards) { BatchCard(monitor: monitor, batch: $0) }
            ForEach(board.groups) { GroupView(monitor: monitor, board: board, group: $0, startsExpanded: startsExpanded) }
            if !board.repeated.isEmpty { repeated(board.repeated) }
            OrphansView(monitor: monitor, orphans: board.orphans, kept: board.kept)
        }
        .padding(EdgeInsets(top: 2, leading: 12, bottom: 12, trailing: 12))
    }

    @ViewBuilder private func repeated(_ rows: [Board.Row]) -> some View {
        let isOpen = startsExpanded || monitor.isExpanded("repetidos", default: false), peak = Double(rows.compactMap(\.bytes).max() ?? 1)
        SectionHeader(title: "MCPs repetidos", weight: Format.size(rows.reduce(0) { $0 + ($1.bytes ?? 0) }), isExpanded: isOpen) {
            monitor.setExpanded("repetidos", !isOpen)
        }
        if isOpen {
            Text("Cada sessão abre a própria cópia, e o peso já está somado nela. Para liberar, hiberne sessões.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.mudo).padding(.horizontal, 10).padding(.bottom, 6)
            Card { ForEach(rows) { ItemRow(row: $0, value: $0.value(.memory), share: (Double($0.bytes ?? 0) / max(peak, 1)).squareRoot()) { _ in EmptyView() } } }
        }
    }

    private var loading: some View {
        VStack(spacing: 10) {
            SpinningRadar()
            Text("Dando a primeira volta").font(Theme.rounded(14))
            Text("Lendo processos, containers e worktrees.").font(.system(size: 12)).foregroundStyle(Theme.mudo)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }
}

private struct SpinningRadar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTurning = false

    var body: some View {
        RadarMark(size: 38)
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 2.4).repeatForever(autoreverses: false), value: isTurning)
            .onAppear { isTurning = !reduceMotion }
    }
}
