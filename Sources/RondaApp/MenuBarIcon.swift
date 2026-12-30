import AppKit
import RondaEngine
import SwiftUI

/// Radar dando a volta, com um ponto de estado parado no canto: âmbar quando há o que liberar, verde quando não há.
/// O giro fica com o Core Animation: refazer a imagem a cada quadro custaria 15% de um núcleo, e assim custa menos de 0,1%.
struct MenuBarIcon: View {
    let monitor: RondaMonitor
    let radar: SpinningIcon

    var body: some View {
        Image(nsImage: Self.draw(dot: monitor.board?.needsAttention == true ? Theme.ambar : Theme.menta, withRadar: !radar.isShown)).accessibilityLabel(label)
    }

    private var label: String {
        guard let board = monitor.board else { return "Ronda, primeira leitura em andamento" }
        guard board.needsAttention else { return "Ronda, nada pesando à toa" }
        return board.memory.pressure == .normal ? "Ronda, há o que liberar" : "Ronda, pressão de memória alta"
    }

    fileprivate static let size = NSSize(width: 21, height: 18)
    fileprivate static let dot = CGRect(x: 14.5, y: 12, width: 5.5, height: 5.5)
    fileprivate static let radarPath: CGPath = {
        var down = CGAffineTransform(scaleX: 1, y: -1)
        return RadarShape().path(in: CGRect(x: -10, y: -10, width: 20, height: 20)).cgPath.copy(using: &down)!
    }()
    /// Tudo menos a volta do ponto, para o traço não encostar nele.
    fileprivate static let around: CGPath = {
        let path = CGMutablePath()
        path.addRect(CGRect(x: -2, y: -2, width: 24, height: 22))
        path.addEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5))
        return path
    }()

    /// O ponto precisa de cor, então a imagem não é template: o traço usa `labelColor`, que o sistema resolve
    /// no tom da barra de menu a cada desenho.
    static func draw(dot color: Color, withRadar: Bool) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor(color).cgColor)
            context.fillEllipse(in: dot)
            guard withRadar else { return true }
            context.addPath(around)
            context.clip(using: .evenOdd)
            context.translateBy(x: 9, y: 9)
            context.setStrokeColor(NSColor.labelColor.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(radarPath)
            context.strokePath()
            return true
        }
        image.cacheMode = .never
        return image
    }
}

/// Coloca o radar que gira sobre o botão da barra de menu. O MenuBarExtra não entrega esse botão: se um dia ele não
/// for encontrado, o ícone continua completo, só que parado.
@MainActor @Observable
final class SpinningIcon {
    private(set) var isShown = false
    @ObservationIgnored private let view = RadarView()
    @ObservationIgnored private var search: Task<Void, Never>?

    func start() {
        // Sem o botão, o ícone completo volta na hora, e a procura recomeça.
        view.moved = { [weak self] in
            guard let self else { return }
            isShown = view.window != nil
            if !isShown { attachSoon() }
        }
        // Trocar de monitor pode recriar o botão.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachSoon() }
        }
        attachSoon()
    }

    private func attachSoon() {
        search?.cancel()
        search = Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled || attach() { return }
            }
        }
    }

    private func attach() -> Bool {
        func button(in view: NSView) -> NSStatusBarButton? { view as? NSStatusBarButton ?? view.subviews.lazy.compactMap(button).first }
        guard let button = NSApp.windows.lazy.compactMap({ $0.contentView.flatMap(button) }).first else { return false }
        if view.superview !== button { button.addSubview(view) }
        view.setFrameOrigin(NSPoint(x: (button.bounds.width - view.frame.width) / 2, y: (button.bounds.height - view.frame.height) / 2))
        view.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        return true
    }
}

private final class RadarView: NSView {
    var moved: () -> Void = {}
    private let radar = CAShapeLayer()

    init() {
        super.init(frame: NSRect(origin: .zero, size: MenuBarIcon.size))
        wantsLayer = true
        radar.path = MenuBarIcon.radarPath
        radar.position = CGPoint(x: 9, y: 9)
        radar.fillColor = nil
        radar.lineWidth = 1.5
        radar.lineCap = .round
        radar.lineJoin = .round
        let hole = CAShapeLayer()
        hole.path = MenuBarIcon.around
        hole.fillRule = .evenOdd
        layer?.mask = hole
        layer?.addSublayer(radar)
        for (center, name) in [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
            (.default, .NSProcessInfoPowerStateDidChange),
        ] { center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.updateMotion() } } }
    }

    required init?(coder: NSCoder) { nil }

    /// O clique é do botão.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { effectiveAppearance.performAsCurrentDrawingAppearance { radar.strokeColor = NSColor.labelColor.cgColor } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        radar.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMotion()
        moved()
    }

    /// Uma volta a cada 5 s. Parado em pouca energia e para quem pede menos movimento no macOS.
    private func updateMotion() {
        radar.removeAnimation(forKey: "giro")
        guard window != nil, !ProcessInfo.processInfo.isLowPowerModeEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = 5
        turn.repeatCount = .infinity
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
        radar.add(turn, forKey: "giro")
    }
}
