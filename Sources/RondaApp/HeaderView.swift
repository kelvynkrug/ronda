import RondaEngine
import SwiftUI

struct HeaderView: View {
    let board: Board

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                KeyShape().stroke(Theme.mudo, style: StrokeStyle(lineWidth: 1.7, lineCap: .round)).frame(width: 16, height: 16)
                Text("Ronda").font(Theme.mono(13, .bold)).kerning(0.5).foregroundStyle(Theme.mudo)
                Spacer()
                chip
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Format.gigabytes(board.memory.usedBytes)).font(Theme.mono(34, .bold)).kerning(-1).contentTransition(.numericText())
                Text("GB em uso de \(Int((Double(board.memory.totalBytes) / 1_073_741_824).rounded()))").font(.system(size: 13)).foregroundStyle(Theme.mudo)
                Spacer()
                pressure
            }
            .padding(.top, 4)
            WeightBar(shares: shares, total: board.memory.usedBytes).padding(.top, 9)
            legend.padding(.top, 7)
        }
        .padding(EdgeInsets(top: 13, leading: 16, bottom: 11, trailing: 16))
    }

    private var chip: some View {
        let bytes = board.reclaimableBytes, color = board.needsAttention && bytes > 0 ? Theme.ambar : Theme.menta
        return Text(bytes > 0 ? "\(Format.size(bytes)) sem uso há 24 h" : "nada parado")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .help("Memória de sessões sem atividade e stacks no ar há mais de 24 h")
    }

    private var pressure: some View {
        let (text, color): (String, Color) = switch board.memory.pressure {
        case .normal: ("pressão normal", Theme.menta)
        case .warning: ("pressão alta", Theme.ambar)
        case .critical: ("pressão crítica", Theme.ambar)
        case .unknown: ("pressão desconhecida", Theme.mudo)
        }
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.mudo)
        }
        .help("Swap em uso: \(Format.size(board.memory.swapUsedBytes))")
    }

    private var shares: [WeightBar.Share] {
        let heavy = board.groups.filter { $0.memoryBytes > 0 }
        let rest = heavy.dropFirst(Theme.projetos.count).reduce(0) { $0 + $1.memoryBytes }
        return zip(heavy, Theme.projetos).map { WeightBar.Share(id: $0.id, name: $0.title, bytes: $0.memoryBytes, color: $1) }
            + (rest > 0 ? [WeightBar.Share(id: "outros", name: "outros", bytes: rest, color: Theme.mudo)] : [])
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(shares) { share in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(share.color).frame(width: 8, height: 8)
                    Text(share.name).lineLimit(1).truncationMode(.middle)
                }
                .help("\(share.name): \(Format.size(share.bytes))")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.mudo)
    }
}

/// Peso de cada projeto dentro da memória em uso. O trecho vazio é o resto do sistema.
private struct WeightBar: View {
    struct Share: Identifiable {
        var id: String
        var name: String
        var bytes: UInt64
        var color: Color
    }

    let shares: [Share]
    let total: UInt64

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                ForEach(shares) { share in
                    share.color.frame(width: max(2, geometry.size.width * Double(share.bytes) / Double(max(total, 1)) - 2))
                }
            }
        }
        .frame(height: 8)
        .background(Theme.elevado)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityElement()
        .accessibilityLabel("Peso por projeto: " + shares.map { "\($0.name) \(Format.size($0.bytes))" }.joined(separator: ", "))
    }
}
