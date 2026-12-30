import RondaEngine
import SwiftUI

struct ProjectGroupView: View {
    let monitor: RondaMonitor
    let group: Board.Group
    @State var isExpanded = false

    var body: some View {
        if group.rows.isEmpty {
            // Projeto sem pendência ocupa uma linha só: o próprio título abre os itens.
            Button { isExpanded.toggle() } label: {
                SectionHeader(title: group.title, weight: weight, isExpanded: isExpanded).contentShape(.rect)
            }
            .buttonStyle(QuietButtonStyle())
            .help(group.quietSummary)
            .accessibilityHint(group.quietSummary)
            .accessibilityValue(isExpanded ? "aberto" : "fechado")
        } else {
            SectionHeader(title: group.title, weight: weight).foregroundStyle(Theme.mudo)
            ForEach(group.rows) { ActionRow(monitor: monitor, row: $0) }
            if !group.quiet.isEmpty { Disclosure(title: group.quietSummary, isExpanded: $isExpanded) }
        }
        if isExpanded { ForEach(group.quiet) { ActionRow(monitor: monitor, row: $0) } }
    }

    private var weight: String {
        [
            group.memoryBytes > 0 ? Format.size(group.memoryBytes) : nil,
            group.diskBytes > 0 ? "\(Format.size(group.diskBytes)) em disco" : nil,
        ].compactMap(\.self).joined(separator: " · ")
    }
}

struct SectionHeader: View {
    let title: String
    var weight = ""
    /// `nil` quando o título não abre nada.
    var isExpanded: Bool?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold)).kerning(0.9).textCase(.uppercase).lineLimit(1)
            if let isExpanded { Chevron(isExpanded: isExpanded) }
            Spacer()
            Text(weight).font(Theme.mono(11.5))
        }
        .padding(EdgeInsets(top: 12, leading: 8, bottom: 4, trailing: 8))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct Chevron: View {
    let isExpanded: Bool

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isExpanded ? 90 : 0))
    }
}

/// Linha que abre e fecha os itens recolhidos.
struct Disclosure: View {
    let title: String
    @Binding var isExpanded: Bool

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 9) {
                Chevron(isExpanded: isExpanded).frame(width: 22)
                Text(title).font(.system(size: 11.5))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .contentShape(.rect)
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityValue(isExpanded ? "aberto" : "fechado")
    }
}
