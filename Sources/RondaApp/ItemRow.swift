import RondaEngine
import SwiftUI

struct ItemRow<Accessory: View>: View {
    let row: Board.Row
    /// Texto da coluna de valor, conforme a ordem escolhida. Sem valor, a medida não se aplica ao item.
    var value: String?
    /// Sem comparação não há barra.
    var share: Double? = 0
    /// `nil` quando não há o que mostrar dentro.
    var isOpen: Bool?
    var open: (() -> Void)?
    @ViewBuilder var accessory: Accessory
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            RowIcon(name: row.kind.icon)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(row.title).font(.system(size: 13, weight: .semibold)).truncationMode(.middle)
                    if let isOpen {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.mudo)
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                    }
                }
                HStack(spacing: 6) {
                    RowMark(row: row)
                    if row.isGrowing { VerdictMark(symbol: "arrow.up.right", color: Theme.ambar) }
                    Text(row.detail).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 2)
            // O botão fica entre o texto e o valor: os valores alinham na borda, e a linha sem botão mostra mais texto.
            accessory.fixedSize()
            weight
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(hovering ? Theme.cartao : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { open?() }
        .onHover { hovering = $0 }
        .hint([row.title, row.detail, row.presence?.meaning, row.help].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .contain)
        .accessibilityActions { if let open { Button(isOpen == true ? "Recolher" : "Abrir detalhes", action: open) } }
    }

    private var weight: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(value ?? "").font(Theme.rounded(12.5)).monospacedDigit()
            if let share {
                ZStack(alignment: .trailing) {
                    Capsule().fill(Theme.elevado)
                    Capsule().fill(Theme.mudo).frame(width: max(3, 56 * share))
                }
                .frame(width: 56, height: 4)
            }
        }
        .frame(width: 58, alignment: .trailing)
        .opacity(value == nil ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel(value.map { $0 == "…" ? "ainda não medido" : $0 == row.age ? "sem ninguém mexer há \($0)" : $0 + (row.isDisk ? " em disco" : "") } ?? "não se aplica")
    }
}

/// Bolinha é presença: há algo rodando agora? Símbolo é veredito: pode sair, ou pede uma olhada.
/// Os dois usam as mesmas cores, então a forma é que separa.
private struct RowMark: View {
    let row: Board.Row

    var body: some View {
        if let presence = row.presence {
            PresenceDot(presence: presence)
        } else if row.tone == .safe {
            VerdictMark(symbol: "checkmark", color: Theme.menta)
        } else if row.tone == .attention {
            VerdictMark(symbol: "exclamationmark", color: Theme.ambar)
        }
    }
}

struct VerdictMark: View {
    let symbol: String
    let color: Color

    var body: some View { Image(systemName: symbol).font(.system(size: 9, weight: .heavy)).foregroundStyle(color).frame(width: 9).accessibilityHidden(true) }
}

struct PresenceDot: View {
    let presence: Board.Row.Presence

    var body: some View {
        ZStack {
            switch presence {
            case .online:
                Circle().fill(Theme.menta.opacity(0.25))
                Circle().fill(Theme.menta).frame(width: 6, height: 6)
            case .paused: Circle().fill(Theme.ambar).frame(width: 6, height: 6)
            case .offline: Circle().strokeBorder(Theme.mudo, lineWidth: 1.5).frame(width: 7, height: 7)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
    }
}

extension Board.Row.Presence {
    var meaning: String {
        switch self {
        case .online: "Ativa: há algo rodando agora."
        case .paused: "Em pausa: aberta, sem nada rodando."
        case .offline: "Parada há mais tempo que o prazo das regras."
        }
    }
}

struct RowIcon: View {
    let name: String
    var color = Theme.mudo

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 30, height: 30)
            .background(color.opacity(0.17), in: Circle())
            .accessibilityHidden(true)
    }
}

extension Board.Row.Kind {
    var icon: String {
        switch self {
        case .session: "terminal"
        case .stack: "shippingbox"
        case .worktree: "arrow.triangle.branch"
        case .app: "macwindow"
        case .repeated: "square.on.square"
        case .orphan: "gearshape"
        case .background: "gearshape.2"
        case .program: "gearshape"
        case .simulator: "iphone"
        case .process: "cpu"
        case .container: "shippingbox"
        case .port: "network"
        case .image: "square.stack.3d.up"
        case .cache: "archivebox"
        case .runtime: "square.and.arrow.down"
        case .trash: "trash"
        }
    }
}
