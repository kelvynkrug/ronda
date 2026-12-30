import SwiftUI

/// Identidade da Ronda: grafite com verde-menta e âmbar. Toda cor do app sai daqui.
enum Theme {
    static let fundo = rgb(0x1C1F21)
    static let elevado = rgb(0x272B2E)
    static let linha = rgb(0x32383A)
    static let texto = rgb(0xECE7DC)
    static let mudo = rgb(0xA2ABA6)
    static let menta = rgb(0x5FD39A)
    static let ambar = rgb(0xF0B34A)
    static let coral = rgb(0xF2857B)
    static let azul = rgb(0x7FB6FF)

    /// Cores dos projetos na barra de peso, na ordem em que aparecem.
    static let projetos = [menta, azul, ambar, rgb(0xC9A3FF)]

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A marca: uma chave, no traço usado também na barra de menu.
struct KeyShape: Shape {
    func path(in rect: CGRect) -> Path {
        let u = rect.width / 16
        var path = Path(ellipseIn: CGRect(x: 2.2 * u, y: 5 * u, width: 6 * u, height: 6 * u))
        path.move(to: CGPoint(x: 8.2 * u, y: 8 * u)); path.addLine(to: CGPoint(x: 14.6 * u, y: 8 * u))
        path.move(to: CGPoint(x: 12 * u, y: 8 * u)); path.addLine(to: CGPoint(x: 12 * u, y: 10.6 * u))
        path.move(to: CGPoint(x: 14.4 * u, y: 8 * u)); path.addLine(to: CGPoint(x: 14.4 * u, y: 9.9 * u))
        return path.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
