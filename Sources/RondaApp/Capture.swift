#if DEBUG
import AppKit
import RondaEngine
import SwiftUI

/// Desenha o popover com os dados reais num PNG, sem abrir nada na tela. Só existe no build de depuração.
@MainActor enum Capture {
    static func run(to path: String, expanded: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let monitor = RondaMonitor()
        monitor.setOpen(true)
        Task {
            while monitor.board == nil { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(4))
            let host = NSHostingView(rootView: PopoverView(monitor: monitor, maxBodyHeight: expanded ? 4000 : 560, startsExpanded: expanded))
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            for _ in 0..<5 {
                window.setContentSize(host.fittingSize)
                try? await Task.sleep(for: .milliseconds(200))
            }
            if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
        app.run()
    }
}
#endif
