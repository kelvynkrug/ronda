import RondaEngine
import SwiftUI

/// Quantos itens estavam vencidos em cada dia, contra a meta.
struct MetricCard: View {
    let monitor: RondaMonitor
    /// Dias inventados, só nas capturas.
    var sample: Baseline.Summary?
    @State private var summary: Baseline.Summary?

    private static let height: CGFloat = 34

    var body: some View {
        Group {
            if let summary = sample ?? summary, let last = summary.records.last {
                HStack(alignment: .bottom, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sobras por dia").font(Theme.rounded(13))
                        Text(Self.note(summary)).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    bars(summary.records, peak: max(summary.records.map(\.total).max() ?? 0, Baseline.goal + 1))
                }
                .padding(12)
                .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.bottom, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Sobras por dia. \(Self.note(summary)). Último dia: \(last.total)")
            }
        }
        .task { summary = try? await monitor.recentBaseline() }
    }

    private static func note(_ summary: Baseline.Summary) -> String {
        let count = summary.records.count
        return "Meta de até \(Baseline.goal), cumprida em \(summary.withinGoal) de " + Format.count(count, "dia", "dias")
    }

    private func bars(_ records: [BaselineRecord], peak: Int) -> some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(records, id: \.day) { record in
                let isOver = record.total > Baseline.goal
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Capsule().fill(isOver ? Theme.ambar : Theme.menta).frame(width: 7, height: max(3, Self.height * CGFloat(record.total) / CGFloat(peak)))
                }
                .frame(width: 10, height: Self.height)
                .contentShape(.rect)
                .hint(Self.detail(record))
            }
        }
    }

    private static func detail(_ record: BaselineRecord) -> String {
        let day = record.day.split(separator: "-").dropFirst().reversed().joined(separator: "/")
        let parts = [
            record.sessions > 0 ? Format.count(record.sessions, "sessão parada", "sessões paradas") : nil,
            record.stacks > 0 ? Format.count(record.stacks, "stack parada", "stacks paradas") : nil,
            record.worktrees > 0 ? Format.count(record.worktrees, "worktree para apagar", "worktrees para apagar") : nil,
        ].compactMap(\.self)
        return day + "\n" + (parts.isEmpty ? "Nada sobrando" : parts.joined(separator: "\n"))
    }
}
