import RondaEngine
import SwiftUI

struct PopoverView: View {
    let monitor: RondaMonitor
    var maxBodyHeight = Self.availableHeight
    var startsExpanded = false
    @State var showsHistory = false
    @State private var contentHeight: CGFloat = 0
    @State private var hasMoreBelow = false

    /// Deixa espaço para o cabeçalho, o rodapé e a barra de menu.
    private static var availableHeight: CGFloat { max(260, min(560, (NSScreen.main?.visibleFrame.height ?? 800) - 230)) }

    var body: some View {
        VStack(spacing: 0) {
            if let board = monitor.board {
                if showsHistory { HistoryHeader { showsHistory = false } } else { HeaderView(board: board) }
                separator
                ScrollView {
                    Group { if showsHistory { HistoryView(monitor: monitor) } else { content(board) } }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: min(contentHeight, maxBodyHeight))
                .scrollBounceBehavior(.basedOnSize)
                // A barra fixa do sistema tiraria os pesos do alinhamento; o esmaecido avisa que há mais.
                .scrollIndicators(.never)
                .overlay(alignment: .bottom) {
                    if hasMoreBelow {
                        LinearGradient(colors: [Theme.fundo.opacity(0), Theme.fundo], startPoint: .top, endPoint: .bottom)
                            .frame(height: 28)
                            .allowsHitTesting(false)
                    }
                }
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 4 } action: { hasMoreBelow = $1 }
                separator
                FooterView(monitor: monitor, board: board, showsHistory: $showsHistory)
            } else {
                loading
            }
        }
        .frame(width: 420)
        .foregroundStyle(Theme.texto)
        .background(Theme.fundo)
        .preferredColorScheme(.dark)
    }

    private var separator: some View { Theme.linha.frame(height: 1) }

    private func content(_ board: Board) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(board.groups) { ProjectGroupView(monitor: monitor, group: $0, isExpanded: startsExpanded) }
            if !board.repeated.isEmpty {
                SectionHeader(title: "Repetidos entre sessões").foregroundStyle(Theme.mudo)
                ForEach(board.repeated) { ItemRow(row: $0) }
            }
            OrphansView(monitor: monitor, orphans: board.orphans, kept: board.kept)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            KeyShape().stroke(Theme.menta, style: StrokeStyle(lineWidth: 2.4, lineCap: .round)).frame(width: 30, height: 30)
            Text("Dando a primeira volta").font(.system(size: 13, weight: .semibold))
            Text("Lendo processos, containers e worktrees.").font(.system(size: 12)).foregroundStyle(Theme.mudo)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }
}

private struct HistoryHeader: View {
    let back: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)).frame(width: 24, height: 24).contentShape(.rect) }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut(.cancelAction)
                .help("Voltar (Esc)")
                .accessibilityLabel("Voltar")
            Text("Histórico").font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct FooterView: View {
    let monitor: RondaMonitor
    let board: Board
    @Binding var showsHistory: Bool

    var body: some View {
        HStack(spacing: 12) {
            if !board.warnings.isEmpty {
                Label(Format.count(board.warnings.count, "aviso", "avisos"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.mudo)
                    .help(board.warnings.joined(separator: "\n"))
            }
            Text(status).foregroundStyle(Theme.mudo).lineLimit(1)
            Spacer(minLength: 0)
            Button { showsHistory.toggle() } label: { Text("Histórico").frame(height: 24).contentShape(.rect) }
                .keyboardShortcut("y")
                .help("O que a Ronda já fez, com como desfazer (⌘Y)")
            Button { monitor.refresh() } label: { Image(systemName: "arrow.clockwise").frame(width: 24, height: 24).contentShape(.rect) }
                .disabled(monitor.isScanning)
                .keyboardShortcut("r")
                .help("Varrer de novo (⌘R)")
                .accessibilityLabel("Varrer de novo")
            Button { NSApp.terminate(nil) } label: { Text("Sair").frame(height: 24).contentShape(.rect) }
                .keyboardShortcut("q")
                .help("Sair da Ronda (⌘Q)")
        }
        .buttonStyle(QuietButtonStyle())
        .font(.system(size: 11.5))
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
    }

    private var status: String {
        if monitor.isScanning { return "varrendo worktrees…" }
        return switch board.remote {
        case .unconfirmed: "main remota sem leitura confirmada"
        case .read(let date) where Date().timeIntervalSince(date) > 600: "main remota lida há \(Format.elapsed(from: date, to: Date()))"
        case .none, .read: "atualizado agora"
        }
    }
}

struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering || configuration.isPressed ? Theme.texto : Theme.mudo)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }
}
