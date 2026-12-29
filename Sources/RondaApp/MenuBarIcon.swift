import AppKit
import SwiftUI

/// Chave com um ponto de estado: âmbar quando há o que liberar, verde quando não há.
/// O ponto precisa de cor, então a imagem não é template: o traço usa `labelColor`, que o sistema resolve
/// no tom da barra de menu a cada desenho.
enum MenuBarIcon {
    static let attention = make(dot: NSColor(Theme.ambar))
    static let calm = make(dot: NSColor(Theme.menta))

    private static func make(dot: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.labelColor.cgColor)
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            context.addPath(KeyShape().path(in: CGRect(x: 0, y: 1.5, width: 17, height: 17)).cgPath)
            context.strokePath()
            context.setFillColor(dot.cgColor)
            context.fillEllipse(in: CGRect(x: 14, y: 1.5, width: 5.5, height: 5.5))
            return true
        }
        image.cacheMode = .never
        return image
    }
}
