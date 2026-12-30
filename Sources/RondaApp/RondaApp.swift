import AppKit
import RondaEngine
import SwiftUI

@main
enum Main {
    @MainActor static func main() {
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of: "--captura"), index + 1 < CommandLine.arguments.count {
            return Capture.run(to: CommandLine.arguments[index + 1], expanded: CommandLine.arguments.contains("--aberto"), states: CommandLine.arguments.contains("--estados"))
        }
        #endif
        RondaApp.main()
    }
}

struct RondaApp: App {
    @State private var monitor: RondaMonitor
    @State private var conversation: Conversation

    init() {
        let monitor = RondaMonitor()
        monitor.start()
        let conversation = Conversation(monitor: monitor)
        _monitor = State(initialValue: monitor)
        _conversation = State(initialValue: conversation)
        // Uma pergunta em curso não pode continuar depois que o app sai.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { conversation.stop() }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(monitor: monitor, conversation: conversation)
                .background(WindowVisibility { monitor.setOpen($0) })
        } label: {
            Image(nsImage: monitor.board?.needsAttention == true ? MenuBarIcon.attention : MenuBarIcon.calm)
                .accessibilityLabel(iconLabel)
        }
        .menuBarExtraStyle(.window)
    }

    private var iconLabel: String {
        guard let board = monitor.board else { return "Ronda, primeira leitura em andamento" }
        guard board.needsAttention else { return "Ronda, nada pesando à toa" }
        return board.memory.pressure == .normal ? "Ronda, há o que liberar" : "Ronda, pressão de memória alta"
    }
}

/// Avisa quando a janela do popover aparece ou some. O `onAppear` do MenuBarExtra não garante o par.
private struct WindowVisibility: NSViewRepresentable {
    let changed: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Watcher { Watcher(changed) }
    func updateNSView(_ view: Watcher, context: Context) {}

    final class Watcher: NSView {
        private let changed: @MainActor (Bool) -> Void

        init(_ changed: @escaping @MainActor (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return changed(false) }
            // A Ronda não vira o app ativo ao abrir, e sem isto o macOS não mostra nenhuma dica dela.
            window.allowsToolTipsWhenApplicationIsInactive = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
            update()
        }

        @objc private func update() { changed(window?.occlusionState.contains(.visible) == true) }
    }
}
