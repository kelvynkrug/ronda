import RondaEngine
import SwiftUI

struct ItemRow<Accessory: View>: View {
    let row: Board.Row
    /// Texto da coluna de valor, conforme a ordem escolhida. Sem valor, a medida não se aplica ao item.
    var value: String?
    /// Sem comparação não há barra.
    var share: Double? = 0
    @ViewBuilder var accessory: Accessory
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            RowIcon(name: row.kind.icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 13, weight: .semibold)).truncationMode(.middle)
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 6, height: 6)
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
        .onHover { hovering = $0 }
        .help([row.title, row.detail, row.help].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .contain)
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
        .accessibilityLabel(value.map { $0 == "…" ? "ainda não medido" : $0 + (row.isDisk ? " em disco" : "") } ?? "não se aplica")
    }

    private var color: Color {
        switch row.tone {
        case .safe: Theme.menta
        case .attention: Theme.ambar
        case .live: Theme.texto
        case .quiet, .unsure: Theme.mudo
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
        }
    }
}
