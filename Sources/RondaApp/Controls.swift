import RondaEngine
import SwiftUI

/// Escolha de como a lista é agrupada e ordenada.
struct ArrangementBar: View {
    let monitor: RondaMonitor
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(Arrangement.Grouping.allCases, id: \.self) { grouping in
                    let isOn = monitor.arrangement.grouping == grouping
                    Button { withAnimation(.snappy(duration: 0.22)) { monitor.arrange(by: grouping) } } label: {
                        Text(grouping.title).font(.system(size: 12, weight: isOn ? .semibold : .regular)).lineLimit(1).fixedSize()
                            .padding(.horizontal, 11).frame(height: 24)
                            .background { if isOn { Capsule(style: .circular).fill(Theme.destaque).matchedGeometryEffect(id: "ligado", in: selection) } }
                            .contentShape(.capsule)
                    }
                    .buttonStyle(QuietButtonStyle(isOn: isOn))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .padding(3)
            .background(Theme.elevado, in: Capsule(style: .circular))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Agrupar por")
            Spacer(minLength: 0)
            Menu {
                Picker("Ordenar por", selection: Binding { monitor.arrangement.order } set: { monitor.arrange(order: $0) }) {
                    ForEach(Arrangement.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.mudo)
                    Text(monitor.arrangement.order == .idle ? "Parado" : monitor.arrangement.order.title).font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 12).frame(height: 30)
                .background(Theme.elevado, in: Capsule(style: .circular))
                .contentShape(.capsule)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .hint("Ordenar por \(monitor.arrangement.order.title.lowercased())")
            .accessibilityLabel("Ordenar por")
            .accessibilityValue(monitor.arrangement.order.title)
        }
    }
}

struct CircleButton: View {
    let symbol: String
    let label: String
    var hint: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                .background(hovering ? Theme.elevado : .clear, in: Circle()).contentShape(.circle)
        }
        .buttonStyle(QuietButtonStyle())
        .onHover { hovering = $0 }
        .hint(hint ?? label)
        .accessibilityLabel(label)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn || hovering || configuration.isPressed ? Theme.texto : Theme.mudo)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }
}

struct ActionButtonStyle: ButtonStyle {
    /// `filled` é a ação recomendada, `soft` a das linhas comuns, `warning` confirma algo com risco.
    enum Kind { case filled, soft, outline, warning, plain }

    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, kind == .plain ? 6 : 12)
            // Os botões das linhas têm a mesma largura, para formarem uma coluna.
            .frame(minWidth: kind == .soft || kind == .filled ? 68 : nil)
            .frame(height: 26)
            .foregroundStyle(foreground)
            .background(background, in: Capsule(style: .circular))
            .overlay { if kind == .outline { Capsule(style: .circular).strokeBorder(hovering ? Theme.mudo : Theme.linha) } }
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .filled, .warning: Theme.fundo
        case .outline: Theme.texto
        case .soft: Theme.texto.opacity(hovering ? 1 : 0.8)
        case .plain: hovering ? Theme.texto : Theme.mudo
        }
    }

    private var background: Color {
        switch kind {
        case .filled: Theme.menta.opacity(hovering ? 1 : 0.9)
        case .warning: Theme.ambar.opacity(hovering ? 1 : 0.9)
        case .outline: hovering ? Theme.elevado : .clear
        case .soft: hovering ? Theme.destaque : Theme.elevado
        case .plain: .clear
        }
    }
}

/// Título de grupo. O clique em qualquer ponto dele abre e fecha.
struct SectionHeader<Accessory: View>: View {
    let title: String
    var weight = ""
    var isExpanded = true
    /// O que está recolhido e pede uma olhada, por extenso.
    var notice: (text: String, isSafe: Bool)?
    /// Se há sessão trabalhando ou em pausa no que está recolhido.
    var presence: Board.Row.Presence?
    /// Leva a outra tela em vez de abrir no lugar.
    var opensScreen = false
    var toggle: () -> Void
    /// Só aparece com o mouse no título, mas o VoiceOver o encontra sempre.
    @ViewBuilder var accessory: Accessory
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Text(title).font(Theme.rounded(13.5)).foregroundStyle(Theme.texto).lineLimit(1).truncationMode(.middle)
                    if let presence { PresenceDot(presence: presence) }
                    if let notice {
                        HStack(spacing: 3) {
                            VerdictMark(symbol: notice.isSafe ? "checkmark" : "exclamationmark", color: notice.isSafe ? Theme.menta : Theme.ambar)
                            Text(notice.text).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).lineLimit(1).fixedSize()
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 30)
                .contentShape(.rect)
            }
            .accessibilityValue((opensScreen ? weight : isExpanded ? "aberto" : "fechado") + (presence == .online ? ", com sessão ativa" : "") + (notice.map { ", " + $0.text } ?? ""))
            .accessibilityAddTraits(.isHeader)
            accessory.opacity(hovering ? 1 : 0.001)
            Button(action: toggle) {
                HStack(spacing: 7) {
                    Text(weight).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    Chevron(isExpanded: isExpanded)
                }
                .frame(height: 30).contentShape(.rect)
            }
            .accessibilityHidden(true)
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.horizontal, 10)
        .onHover { hovering = $0 }
    }
}

extension SectionHeader where Accessory == EmptyView {
    init(title: String, weight: String = "", isExpanded: Bool, notice: (text: String, isSafe: Bool)? = nil, opensScreen: Bool = false, toggle: @escaping () -> Void) {
        self.init(title: title, weight: weight, isExpanded: isExpanded, notice: notice, opensScreen: opensScreen, toggle: toggle) { EmptyView() }
    }
}

private struct Chevron: View {
    let isExpanded: Bool

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isExpanded ? 90 : 0)).frame(width: 10)
    }
}

/// Linha que abre e fecha os itens recolhidos.
struct Disclosure: View {
    let title: String
    @Binding var isExpanded: Bool

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 10) {
                Chevron(isExpanded: isExpanded).frame(width: 30)
                Text(title).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(.rect)
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityValue(isExpanded ? "aberto" : "fechado")
    }
}

/// Superfície arredondada que reúne as linhas de um grupo.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.bottom, 4)
    }
}
