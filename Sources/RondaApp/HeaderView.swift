import RondaEngine
import SwiftUI

/// Marca, avisos e os comandos do app.
struct HeaderView: View {
    let monitor: RondaMonitor
    let board: Board
    let openHistory: () -> Void
    let openRules: () -> Void
    /// O clique prende a explicação; o mouse só a mostra enquanto está em cima.
    @State var isPinned = false
    @State private var isHovering = false

    private var showsWarnings: Bool { isPinned || isHovering }

    var body: some View {
        HStack(spacing: 2) {
            RadarMark(size: 20)
            Text("Ronda").font(Theme.rounded(15)).padding(.leading, 5).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).lineLimit(1).padding(.trailing, 4) }
            if !board.warnings.isEmpty {
                Button { isPinned.toggle() } label: {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ambar).frame(width: 28, height: 28)
                        .background(showsWarnings ? Theme.elevado : .clear, in: Circle()).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .onHover { isHovering = $0 }
                .accessibilityLabel("Avisos: " + board.warnings.joined(separator: " "))
            }
            CircleButton(symbol: "slider.horizontal.3", label: "Regras de limpeza", hint: "Regras: quando algo parado entra na limpeza (⌘,)", action: openRules)
                .keyboardShortcut(",")
            CircleButton(symbol: "clock.arrow.circlepath", label: "Histórico", hint: "O que a Ronda já fez, com como desfazer (⌘Y)", action: openHistory)
                .keyboardShortcut("y")
            CircleButton(symbol: "arrow.clockwise", label: "Varrer de novo", hint: "Varrer de novo e pôr a lista em ordem (⌘R)") { monitor.refresh() }
                .disabled(monitor.isScanning)
                .keyboardShortcut("r")
            CircleButton(symbol: "power", label: "Sair da Ronda", hint: "Sair da Ronda (⌘Q)") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(EdgeInsets(top: 11, leading: 16, bottom: 0, trailing: 10))
        .overlay(alignment: .top) { if showsWarnings, !board.warnings.isEmpty { warnings.padding(.horizontal, 12).offset(y: 44).allowsHitTesting(false) } }
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(board.warnings.count == 1 ? "Uma leitura falhou" : "\(board.warnings.count) leituras falharam").font(Theme.rounded(13)).foregroundStyle(Theme.ambar)
            ForEach(board.warnings, id: \.self) { Text($0).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.flutuante, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.linha.opacity(0.7)) }
        .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
    }

    /// Só aparece quando há algo a dizer: no dia a dia a leitura é sempre de agora.
    private var note: String? {
        if monitor.isScanning { return "varrendo worktrees…" }
        return switch board.remote {
        case .unconfirmed: "main remota sem leitura"
        case .read(let date) where Date().timeIntervalSince(date) > 600: "main lida há \(Format.elapsed(from: date, to: Date()))"
        case .none, .read: nil
        }
    }
}

struct HistoryHeader: View {
    let back: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            CircleButton(symbol: "chevron.left", label: "Voltar", hint: "Voltar (Esc)", action: back).keyboardShortcut(.cancelAction)
            Text("Histórico").font(Theme.rounded(15)).accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(EdgeInsets(top: 11, leading: 10, bottom: 6, trailing: 10))
    }
}

/// O que dá para liberar agora. A lista só aparece depois do clique, e nada sai sem confirmar.
struct SweepCard: View {
    let monitor: RondaMonitor
    let sweep: Batch

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.menta)
                .frame(width: 34, height: 34).background(Theme.menta.opacity(0.18), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.rounded(14))
                Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
            }
            .lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Button("Rever") { monitor.start(sweep) }
                .buttonStyle(ActionButtonStyle(kind: .filled))
                .hint("Mostra a lista antes. Você escolhe o que entra.")
        }
        .padding(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 12))
        .background(
            LinearGradient(colors: [Theme.menta.opacity(0.16), Theme.menta.opacity(0.05)], startPoint: .leading, endPoint: .trailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.menta.opacity(0.22)) }
        .accessibilityElement(children: .contain)
    }

    /// Apagar worktree só manda para a Lixeira, então disco não entra em "liberar".
    private var title: String {
        let freed = sweep.freed
        if freed.memory > 0 { return "Dá para liberar até " + Format.size(freed.memory) }
        return freed.disk > 0 ? Format.size(freed.disk) + " podem ir para a Lixeira" : "Há itens parados para encerrar"
    }

    private var note: String {
        sweep.note + " sem uso" + (sweep.freed.memory > 0 && sweep.freed.disk > 0 ? " · \(Format.size(sweep.freed.disk)) vão para a Lixeira" : "")
    }
}
