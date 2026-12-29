// Gera o AppIcon (chave em grafite sobre verde-menta) em todos os tamanhos de um .iconset.
// Uso: swift scripts/generate-icon.swift <saida.iconset>
import AppKit

let mint = NSColor(srgbRed: 0x5F / 255, green: 0xD3 / 255, blue: 0x9A / 255, alpha: 1)
let ink = NSColor(srgbRed: 0x0B / 255, green: 0x20 / 255, blue: 0x16 / 255, alpha: 1)

func drawIcon(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Grade oficial de ícone do macOS: 824 pt num canvas de 1024 pt.
    let canvas = CGFloat(pixels), margin = canvas * 100 / 1024, box = canvas * 824 / 1024
    mint.setFill()
    NSBezierPath(roundedRect: NSRect(x: margin, y: margin, width: box, height: box), xRadius: canvas * 185 / 1024, yRadius: canvas * 185 / 1024).fill()

    // Mesma chave do app, no espaço 16×16 com y para baixo.
    let unit = box * 0.74 / 16, left = canvas / 2 - 8.4 * unit, top = canvas / 2 + 8 * unit
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: left + x * unit, y: top - y * unit) }
    let key = NSBezierPath(ovalIn: NSRect(x: left + 2.2 * unit, y: top - 11 * unit, width: 6 * unit, height: 6 * unit))
    for (a, b) in [(point(8.2, 8), point(14.6, 8)), (point(12, 8), point(12, 10.6)), (point(14.4, 8), point(14.4, 9.9))] {
        key.move(to: a)
        key.line(to: b)
    }
    key.lineWidth = 1.7 * unit
    key.lineCapStyle = .round
    ink.setStroke()
    key.stroke()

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
