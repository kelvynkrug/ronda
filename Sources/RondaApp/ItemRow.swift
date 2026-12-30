import RondaEngine
import SwiftUI

struct ItemRow<Accessory: View>: View {
    let row: Board.Row
    @ViewBuilder var accessory: (_ hovering: Bool) -> Accessory
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            RowIcon(name: row.icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(row.kind == .worktree ? Theme.mono(12.5, .semibold) : .system(size: 13, weight: .semibold))
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(row.detail).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            weight
            // A coluna existe em toda linha, para os pesos ficarem alinhados.
            Color.clear.frame(width: 72, height: 24).overlay(alignment: .trailing) { accessory(hovering) }
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(hovering ? Theme.elevado.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .opacity(row.tone == .quiet ? 0.78 : 1)
        .onHover { hovering = $0 }
        .help([row.title, row.detail, row.help].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .contain)
    }

    private var weight: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(row.bytes.map(Format.size) ?? "…").font(Theme.mono(12))
            // Raiz quadrada: com escala linear, uma stack de 4 GB apagaria todas as outras barras.
            ZStack(alignment: .trailing) {
                Capsule().fill(Theme.elevado)
                Capsule().fill(Theme.mudo).frame(width: 58 * min(1, sqrt(Double(row.bytes ?? 0) / 4_700_000_000)))
            }
            .frame(width: 58, height: 2)
        }
        .frame(width: 62, alignment: .trailing)
        .accessibilityElement()
        .accessibilityLabel((row.bytes.map(Format.size) ?? "tamanho ainda não medido") + (row.isDisk ? " em disco" : " de memória"))
    }

    private var color: Color {
        switch row.tone {
        case .safe: Theme.menta
        case .attention: Theme.ambar
        case .live: Theme.azul
        case .quiet, .unsure: Theme.mudo
        }
    }
}

extension ItemRow where Accessory == Color {
    init(row: Board.Row) { self.init(row: row) { _ in Color.clear } }
}

struct RowIcon: View {
    let name: String
    var color = Theme.mudo

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 22, height: 22)
            .background(Theme.elevado, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }
}

extension Board.Row {
    var icon: String {
        switch kind {
        case .session: "terminal"
        case .stack: "shippingbox"
        case .worktree: "arrow.triangle.branch"
        case .repeated: "square.on.square"
        case .orphan: "gearshape"
        }
    }
}
