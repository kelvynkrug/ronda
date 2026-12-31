import RondaEngine
import SwiftUI

/// Os quatro mostradores do topo. Passar o mouse, ou clicar, abre a explicação do que a medida quer dizer.
struct GaugesView: View {
    let gauges: [Meter]
    let trends: [Meter.Kind: [RondaMonitor.Reading]]
    let openDisk: () -> Void
    @State var shown: Meter.Kind?
    @State private var opening: Task<Void, Never>?

    private static let margin: CGFloat = 12, tipWidth: CGFloat = 280

    var body: some View {
        HStack(spacing: 2) {
            ForEach(gauges) { gauge in
                Button { if gauge.kind == .disk { openDisk() } else { shown = shown == gauge.kind ? nil : gauge.kind } } label: { GaugeDial(gauge: gauge, isActive: shown == gauge.kind) }
                    .buttonStyle(.plain)
                    .onHover { hover(gauge.kind, $0) }
                    .accessibilityLabel("\(gauge.title), \(gauge.percent.map(Format.percent) ?? "sem leitura"), \(gauge.status)")
                    .accessibilityHint([gauge.info, gauge.detail].compactMap(\.self).joined(separator: " "))
            }
        }
        .padding(.horizontal, Self.margin)
        .overlay(alignment: .bottomLeading) {
            // Ponto sem altura no pé dos mostradores: a dica pende dele, por cima da lista.
            Color.clear.frame(height: 0).overlay(alignment: .topLeading) { tip }
        }
        .animation(.easeOut(duration: 0.14), value: shown)
    }

    @ViewBuilder private var tip: some View {
        if let index = gauges.firstIndex(where: { $0.kind == shown }) {
            GaugeTip(gauge: gauges[index], readings: trends[gauges[index].kind] ?? [])
                .frame(width: Self.tipWidth)
                .fixedSize()
                .offset(x: position(index), y: 6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }

    private func position(_ index: Int) -> CGFloat {
        let column = (Theme.largura - Self.margin * 2) / CGFloat(max(gauges.count, 1)), center = Self.margin + column * (CGFloat(index) + 0.5)
        return min(max(center - Self.tipWidth / 2, Self.margin), Theme.largura - Self.margin - Self.tipWidth)
    }

    /// Espera um instante, para não piscar quando o mouse só está de passagem.
    private func hover(_ kind: Meter.Kind, _ inside: Bool) {
        opening?.cancel()
        guard inside else { return shown = shown == kind ? nil : shown }
        opening = Task {
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { shown = kind }
        }
    }
}

private struct GaugeDial: View {
    let gauge: Meter
    let isActive: Bool
    private static let sweep = 0.75

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                arc(1).stroke(Theme.elevado, style: stroke)
                arc((gauge.percent ?? 0) / 100).stroke(color, style: stroke).shadow(color: color.opacity(0.45), radius: 5)
                HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                    Text(gauge.percent.map { "\(Int($0.rounded()))" } ?? "··").font(Theme.rounded(23, .bold)).contentTransition(.numericText())
                    if gauge.percent != nil { Text("%").font(Theme.rounded(12)).foregroundStyle(Theme.mudo) }
                }
                .monospacedDigit()
            }
            .frame(width: 70, height: 70)
            .padding(.top, 8)
            HStack(spacing: 3) {
                Text(gauge.title).font(Theme.rounded(12.5))
                Image(systemName: gauge.kind == .disk ? "chevron.right" : "info.circle").font(.system(size: 9.5, weight: .medium)).foregroundStyle(isActive ? Theme.texto : Theme.mudo)
            }
            .padding(.top, -7)
            Text(gauge.caption).font(.system(size: 11)).foregroundStyle(Theme.mudo).lineLimit(1).minimumScaleFactor(0.85).padding(.top, 1)
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(isActive ? Theme.cartao : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .animation(.smooth(duration: 0.6), value: gauge.percent)
    }

    private var color: Color { Theme.severity(gauge.severity) }
    private var stroke: StrokeStyle { StrokeStyle(lineWidth: 7, lineCap: .round) }
    private func arc(_ share: Double) -> some Shape { Circle().trim(from: 0, to: Self.sweep * min(1, max(0.001, share))).rotation(.degrees(135)) }
}

private struct GaugeTip: View {
    let gauge: Meter
    let readings: [RondaMonitor.Reading]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text("\(gauge.title) \(gauge.percent.map(Format.percent) ?? "")").foregroundStyle(Theme.severity(gauge.severity))
                Text(gauge.status)
            }
            .font(Theme.rounded(13))
            Text(gauge.info).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            if let first = readings.first, let last = readings.last, last.at.timeIntervalSince(first.at) >= 20 {
                TrendLine(readings: readings, color: Theme.severity(gauge.severity)).frame(height: 34)
                HStack {
                    Text("há " + Format.elapsed(from: first.at, to: last.at))
                    Spacer()
                    Text("agora")
                }
                .font(.system(size: 10.5)).foregroundStyle(Theme.mudo)
            }
            if let detail = gauge.detail, !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.flutuante, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.linha.opacity(0.7)) }
        .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
    }
}

/// Tendência dos últimos minutos, de 0 a 100%.
private struct TrendLine: View {
    let readings: [RondaMonitor.Reading]
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let line = path(geometry.size)
            var area = line
            let _ = {
                area.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height))
                area.addLine(to: CGPoint(x: 0, y: geometry.size.height))
                area.closeSubpath()
            }()
            area.fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0)], startPoint: .top, endPoint: .bottom))
            line.stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
    }

    private func path(_ size: CGSize) -> Path {
        guard let first = readings.first?.at, let last = readings.last?.at, last > first else { return Path() }
        return Path { path in
            path.addLines(readings.map { reading in
                CGPoint(x: size.width * reading.at.timeIntervalSince(first) / last.timeIntervalSince(first), y: 1 + (size.height - 2) * (1 - reading.percent / 100))
            })
        }
    }
}
