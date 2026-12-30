// Gera o AppIcon (radar em verde-menta sobre grafite) em todos os tamanhos de um .iconset.
// Uso: swift scripts/generate-icon.swift <saida.iconset>
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawIcon(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Grade oficial de ícone do macOS: 824 pt num canvas de 1024 pt.
    let canvas = CGFloat(pixels), margin = canvas * 100 / 1024, box = canvas * 824 / 1024
    let plate = NSBezierPath(roundedRect: NSRect(x: margin, y: margin, width: box, height: box), xRadius: canvas * 185 / 1024, yRadius: canvas * 185 / 1024)
    NSGradient(starting: color(0x33413C), ending: color(0x15191A))!.draw(in: plate, angle: -90)

    // Mesmo radar do app, no espaço 24×24.
    let unit = box * 0.86 / 24, center = NSPoint(x: canvas / 2, y: canvas / 2), outer = 8.6 * unit, inner = 4.4 * unit
    let beam = NSBezierPath()
    beam.move(to: center)
    beam.appendArc(withCenter: center, radius: outer, startAngle: 0, endAngle: 45)
    beam.close()
    color(0x5FD39A, 0.28).setFill()
    beam.fill()
    let radar = NSBezierPath()
    radar.move(to: center)
    radar.appendArc(withCenter: center, radius: outer, startAngle: 45, endAngle: 360)
    radar.move(to: NSPoint(x: center.x, y: center.y + inner))
    radar.appendArc(withCenter: center, radius: inner, startAngle: 90, endAngle: 360)
    radar.lineWidth = 1.9 * unit
    radar.lineCapStyle = .round
    radar.lineJoinStyle = .round
    color(0x5FD39A).setStroke()
    radar.stroke()
    // O que a ronda achou.
    let spot = NSPoint(x: center.x + 6.5 * unit * cos(.pi / 8), y: center.y + 6.5 * unit * sin(.pi / 8)), size = 1.35 * unit
    color(0xF0B34A).setFill()
    NSBezierPath(ovalIn: NSRect(x: spot.x - size, y: spot.y - size, width: size * 2, height: size * 2)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write(Data("uso: swift generate-icon.swift <saida.iconset>\n".utf8))
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let png = drawIcon(pixels: points * scale).representation(using: .png, properties: [:])!
        try png.write(to: output.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
