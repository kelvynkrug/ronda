#if DEBUG
import AppKit
import RondaEngine
import SwiftUI

/// Desenha o popover com os dados reais num PNG, sem abrir nada na tela nem consultar a rede. Só existe no build de depuração.
@MainActor enum Capture {
    static func run(to path: String, expanded: Bool, states: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // Preferências à parte, para a captura não mudar as escolhas do usuário.
        let preferences = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-captura-\(getpid())").path
        let monitor = RondaMonitor(builder: SnapshotBuilder(isOffline: true), defaults: UserDefaults(suiteName: preferences)!)
        monitor.arrange(by: option("--agrupar").flatMap(Arrangement.Grouping.init), order: option("--ordenar").flatMap(Arrangement.Order.init))
        monitor.setOpen(true)
        Task {
            while !states, monitor.board == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if !states { try? await Task.sleep(for: .seconds(option("--espera").flatMap(Double.init) ?? 4)) }
            // Só abre a conferência: nada é executado.
            if CommandLine.arguments.contains("--liberar"), let sweep = monitor.board?.sweep { monitor.start(sweep) }
            let view = states ? AnyView(ActivitySamples()) : AnyView(PopoverView(monitor: monitor, maxBodyHeight: expanded ? 4000 : 560, startsExpanded: expanded, shownGauge: option("--dica").flatMap(Meter.Kind.init)))
            let host = NSHostingView(rootView: view)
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

    private static func option(_ name: String) -> String? {
        CommandLine.arguments.firstIndex(of: name).flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    }
}

/// Cada momento de uma ação, para conferir o visual sem executar nada.
private struct ActivitySamples: View {
    private let entry = HistoryEntry(title: "padaria", detail: "", undo: .startStack(containers: []))

    var body: some View {
        VStack(spacing: 6) {
            row(.confirming("Está trabalhando agora. Encerrar?"), "terminal", "Projeto Acme", "Hibernar")
            row(.confirming("Vão junto arquivos fora do git: cache/, .env, config/local.json e mais 2. Apagar?"), "arrow.triangle.branch", "feat/cupom", "Apagar")
            row(.confirming("Está esperando você. A conversa não pode ser retomada pela Ronda. Encerrar?"), "terminal", "Sessão Codex", "Encerrar")
            row(.running("Parando, 3 de 12"), "shippingbox", "padaria · 12 containers", "")
            row(.done("Stack parada · liberou até 4,0 GB", undo: entry), "shippingbox", "padaria · 12 containers", "")
            row(.done("Stack no ar de novo", undo: nil), "shippingbox", "padaria · 12 containers", "")
            row(.failed("a branch feat/x mudou depois. A pasta continua na Lixeira"), "arrow.triangle.branch", "feat/x", "")
        }
        .padding(8)
        .frame(width: Theme.largura)
        .foregroundStyle(Theme.texto)
        .background(Theme.fundo)
        .preferredColorScheme(.dark)
    }

    private func row(_ activity: RondaMonitor.Activity, _ icon: String, _ title: String, _ confirm: String) -> some View {
        ActivityRow(activity: activity, icon: icon, title: title, confirmTitle: confirm, confirm: {}, dismiss: {}, undo: { _ in })
    }
}
#endif
