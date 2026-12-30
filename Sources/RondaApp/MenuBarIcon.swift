import AppKit
import SwiftUI

/// Radar com um ponto de estado: âmbar quando há o que liberar, verde quando não há.
/// O ponto precisa de cor, então a imagem não é template: o traço usa `labelColor`, que o sistema resolve
/// no tom da barra de menu a cada desenho.
enum MenuBarIcon {
    static let attention = make(dot: NSColor(Theme.ambar))
    static let calm = make(dot: NSColor(Theme.menta))

    private static func make(dot: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 21, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.labelColor.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(RadarShape().path(in: CGRect(x: -1, y: -1, width: 20, height: 20)).cgPath)
            context.strokePath()
            // Recorte em volta do ponto, para ele não encostar no traço.
            let spot = CGRect(x: 14.5, y: 0.5, width: 5.5, height: 5.5)
            context.setBlendMode(.clear)
            context.fillEllipse(in: spot.insetBy(dx: -1.5, dy: -1.5))
            context.setBlendMode(.normal)
            context.setFillColor(dot.cgColor)
            context.fillEllipse(in: spot)
            return true
        }
        image.cacheMode = .never
        return image
    }
}
