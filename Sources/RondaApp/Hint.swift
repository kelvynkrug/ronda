import AppKit
import SwiftUI

/// Dica ao passar o mouse, desenhada pela própria Ronda. A do macOS não aparece de forma confiável num app
/// que nunca vira o ativo e cuja lista é refeita a cada 2 segundos.
@MainActor @Observable final class HintCenter {
    static let shared = HintCenter()
    static let space = "ronda"

    struct Shown: Equatable { var text: String; var point: CGPoint }
    private(set) var shown: Shown?
    @ObservationIgnored private var active: [UUID: (text: String, depth: Int)] = [:]
    @ObservationIgnored private var point = CGPoint.zero
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var clicks: Any?

    private init() {
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel, .keyDown]) { event in
            MainActor.assumeIsolated { HintCenter.shared.hide() }
            return event
        }
    }

    func hover(_ id: UUID, _ text: String, depth: Int, at point: CGPoint) {
        self.point = point
        let isNew = active[id] == nil
        active[id] = (text, depth)
        if isNew { wait() }
    }

    func leave(_ id: UUID) {
        if active.removeValue(forKey: id) != nil { wait() }
    }

    func show(_ text: String, at point: CGPoint) { shown = Shown(text: text, point: point) }

    /// A janela que fecha nem sempre avisa que o mouse saiu.
    func reset() {
        active = [:]
        hide()
    }

    private func hide() {
        waiting?.cancel()
        if shown != nil { shown = nil }
    }

    private func wait() {
        hide()
        guard !active.isEmpty else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            // O de dentro vale mais: a dica do botão, e não a da linha.
            guard !Task.isCancelled, let self, let text = active.values.max(by: { $0.depth < $1.depth })?.text else { return }
            show(text, at: point)
        }
    }
}

private struct HintModifier: ViewModifier {
    let text: String
    @State private var id = UUID()
    @Environment(\.hintDepth) private var depth

    func body(content: Content) -> some View {
        content
            .environment(\.hintDepth, depth + 1)
            .onContinuousHover(coordinateSpace: .named(HintCenter.space)) { phase in
                switch phase {
                case .active(let point) where !text.isEmpty: HintCenter.shared.hover(id, text, depth: depth, at: point)
                default: HintCenter.shared.leave(id)
                }
            }
            .onDisappear { HintCenter.shared.leave(id) }
            .accessibilityHint(text)
    }
}

private struct HintLayer: ViewModifier {
    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(HintCenter.space))
            .overlay {
                GeometryReader { geometry in
                    let area = geometry.size
                    if let hint = HintCenter.shared.shown {
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            HintWidth { Text(hint.text).font(.system(size: 11.5)).foregroundStyle(Theme.texto).lineLimit(14).multilineTextAlignment(.leading) }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(Theme.flutuante, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.linha) }
                                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                                .alignmentGuide(.leading) { size in -max(8, min(hint.point.x - 16, area.width - size.width - 8)) }
                                // Perto do rodapé ela sobe, para não sair da janela.
                                .alignmentGuide(.top) { size in
                                    let below = hint.point.y + 18
                                    return -(below + size.height > area.height - 8 ? max(8, hint.point.y - size.height - 10) : below)
                                }
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

/// Do tamanho do texto, até o limite. `frame(maxWidth:)` ocuparia o limite inteiro e a dica curta sairia longe do mouse.
private struct HintWidth: Layout {
    private func fit(_ subviews: Subviews) -> ProposedViewSize {
        ProposedViewSize(width: min(280, subviews[0].sizeThatFits(.unspecified).width.rounded(.up)), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews[0].sizeThatFits(fit(subviews)) }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension EnvironmentValues {
    @Entry fileprivate var hintDepth = 0
}

extension View {
    func hint(_ text: String) -> some View { modifier(HintModifier(text: text)) }
    /// Onde as dicas são desenhadas. Fica na raiz da janela.
    func hintLayer() -> some View { modifier(HintLayer()) }
}
