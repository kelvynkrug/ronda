import RondaEngine
import SwiftUI

/// Identidade da Ronda: grafite com verde-menta e âmbar. Toda cor do app sai daqui.
/// Cor sempre quer dizer estado. Em bolinha, presença: menta ativa, âmbar em pausa, anel cinza fora de uso.
/// Em símbolo, botão ou texto, veredito: menta pode sair, âmbar pede uma olhada, coral falhou. O resto é neutro.
enum Theme {
    static let largura: CGFloat = 440

    static let topo = rgb(0x24292C)
    static let fundo = rgb(0x191C1F)
    /// Superfícies sobre o fundo: cartão, controle e destaque.
    static let cartao = Color.white.opacity(0.04)
    static let elevado = Color.white.opacity(0.08)
    static let destaque = Color.white.opacity(0.15)
    static let linha = Color.white.opacity(0.17)
    static let flutuante = rgb(0x2C3236)
    static let texto = rgb(0xEEEAE0)
    static let mudo = rgb(0x9AA5A0)
    static let menta = rgb(0x5FD39A)
    static let ambar = rgb(0xF0B34A)
    static let coral = rgb(0xF2716B)

    /// Verde até 55%, âmbar perto de 78% e coral a partir de 92%, sem degrau entre um e outro.
    static func severity(_ percent: Double) -> Color {
        switch percent {
        case ..<55: menta
        case ..<78: menta.mix(with: ambar, by: (percent - 55) / 23)
        case ..<92: ambar.mix(with: coral, by: (percent - 78) / 14)
        default: coral
        }
    }

    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight, design: .rounded) }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A marca: um radar dando a volta, no traço usado também na barra de menu e no ícone do app.
struct RadarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let u = min(rect.width, rect.height) / 24, center = CGPoint(x: rect.midX, y: rect.midY), outer = 8.6 * u
        var path = Path()
        path.move(to: center)
        path.addLine(to: CGPoint(x: center.x + outer * cos(.pi / 4), y: center.y - outer * sin(.pi / 4)))
        path.addArc(center: center, radius: outer, startAngle: .degrees(-45), endAngle: .degrees(0), clockwise: true)
        path.move(to: CGPoint(x: center.x, y: center.y - 4.4 * u))
        path.addArc(center: center, radius: 4.4 * u, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: true)
        return path
    }
}

struct RadarMark: View {
    var size: CGFloat
    var color = Theme.menta

    var body: some View {
        RadarShape().stroke(color, style: StrokeStyle(lineWidth: size / 12, lineCap: .round, lineJoin: .round)).frame(width: size, height: size).accessibilityHidden(true)
    }
}
