#if DEBUG
import AppKit
import RondaEngine
import SwiftUI

/// Desenha o popover com os dados reais num PNG, sem abrir nada na tela. Só consulta a rede com `--avisos` e `--pergunta`. Só existe no build de depuração.
@MainActor enum Capture {
    static func run(to path: String, expanded: Bool, states: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // O aviso só nasce de uma leitura que falhou, então esta captura atualiza o git como o app faz.
        let showsWarnings = CommandLine.arguments.contains("--avisos")
        // Preferências à parte, para a captura não mudar as escolhas do usuário.
        let preferences = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-captura-\(getpid())").path
        let monitor = RondaMonitor(builder: SnapshotBuilder(isOffline: !showsWarnings), defaults: UserDefaults(suiteName: preferences)!)
        monitor.arrange(by: option("--agrupar").flatMap(Arrangement.Grouping.init), order: option("--ordenar").flatMap(Arrangement.Order.init))
        monitor.setOpen(true)
        Task {
            while !states, monitor.board == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if !states { try? await Task.sleep(for: .seconds(option("--espera").flatMap(Double.init) ?? 4)) }
            if CommandLine.arguments.contains("--recolhido") { for group in monitor.board?.groups ?? [] { monitor.setExpanded(group.id, false) } }
            // Abre as linhas feitas de outras, como a do Docker.
            if CommandLine.arguments.contains("--partes") { for id in ["docker|aberto", "segundo-plano"] { monitor.setExpanded(id, true) } }
            // Só abre a conferência: nada é executado.
            if CommandLine.arguments.contains("--liberar"), let sweep = monitor.board?.sweep { monitor.start(sweep) }
            // Pergunta de verdade à IA, com os dados desta máquina.
            let conversation = Conversation(monitor: monitor)
            if let question = option("--pergunta") {
                conversation.ask(question)
                while conversation.isThinking, !CommandLine.arguments.contains("--pensando") { try? await Task.sleep(for: .milliseconds(100)) }
            }
            // Aciona a linha pelo título, só quando a ação dela é uma explicação.
            if let title = option("--ver"), let row = monitor.board?.groups.flatMap({ $0.rows + $0.quiet }).first(where: { $0.title == title }), case .explain? = row.action?.effect { monitor.act(on: row.id) }
            // Só mostra a pergunta da lixeira, ou por que ela recusa.
            if let title = option("--lixeira"), let row = monitor.board?.groups.flatMap({ $0.rows + $0.quiet }).first(where: { $0.title == title || $0.id.hasSuffix(title) }) { monitor.trashFolder(on: row.id) }
            // Desenha uma dica como se o mouse estivesse no ponto.
            if let text = option("--dica-texto") { HintCenter.shared.show(text, at: CGPoint(x: option("--x").flatMap(Double.init) ?? 200, y: option("--y").flatMap(Double.init) ?? 200)) }
            // Só abre a folha. `--descartar` e `--apagar-pasta` mostram a pergunta, sem confirmar.
            if let title = option("--folha"), let row = monitor.board?.groups.flatMap({ $0.rows + $0.quiet }).first(where: { $0.title == title || $0.id.hasSuffix(title) }), row.action?.effect == .review {
                monitor.act(on: row.id)
                while monitor.review?.reading == .loading { try? await Task.sleep(for: .milliseconds(50)) }
                if CommandLine.arguments.contains("--descartar") { monitor.discardReviewed() }
                if CommandLine.arguments.contains("--apagar-pasta") { monitor.trashReviewedFolder() }
            }
            let view = states ? AnyView(ActivitySamples()) : AnyView(PopoverView(monitor: monitor, conversation: conversation, height: option("--altura").flatMap(Double.init).map { CGFloat($0) } ?? (expanded ? 2600 : 760), showsWarnings: showsWarnings, startsExpanded: expanded, screen: CommandLine.arguments.contains("--conversa") ? .conversation : CommandLine.arguments.contains("--historico") ? .history : .list, shownGauge: option("--dica").flatMap(Meter.Kind.init)))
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
    private let session = HistoryEntry(title: "", detail: "", undo: .resumeSession(try! JSONDecoder().decode(SessionTicket.self, from: Data(#"{"sessionId":"","cwd":"","configDir":""}"#.utf8))))

    var body: some View {
        VStack(spacing: 6) {
            row(.confirming("Está trabalhando agora. Fechar mesmo assim?"), "terminal", "Projeto Acme", "Fechar")
            row(.done("Fechada · conversa salva · liberou até 491 MB", undo: session), "terminal", "Projeto Acme", "")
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
