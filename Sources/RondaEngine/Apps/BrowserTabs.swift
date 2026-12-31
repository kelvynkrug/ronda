import AppKit
import Foundation

/// Aba aberta num navegador. O título e o site ficam só na tela: não entram no retrato, no histórico nem no que vai para a IA.
public struct BrowserTab: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var site: String
}

public struct BrowserListing: Sendable, Equatable {
    public var tabs: [BrowserTab]
    /// Abas anônimas são só contadas.
    public var hidden: Int
}

/// Conversa com o navegador pelo mesmo caminho do AppleScript. O macOS pede a permissão uma vez.
struct BrowserTabs: Sendable {
    enum Permission: Sendable { case granted, denied, unasked }

    let shell: Shell
    var osascript = "/usr/bin/osascript"
    var permission: @Sendable (Int32) -> Permission = { pid in
        guard let target = NSAppleEventDescriptor(processIdentifier: pid).aeDesc else { return .unasked }
        return switch AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, false) {
        case noErr: .granted
        case OSStatus(errAEEventNotPermitted): .denied
        default: .unasked
        }
    }

    /// Navegadores com o mesmo vocabulário do Chrome.
    static let supported: Set = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium"]

    /// Pelo pid, e não pelo nome: pode haver outro Chrome aberto, sem janela, por um teste automático.
    private static let list = """
        function run(argv) {
          const out = { tabs: [], hidden: 0 }
          for (const w of Application(Number(argv[0])).windows()) {
            if (w.mode() !== 'normal') { out.hidden += w.tabs.length; continue }
            const ids = w.tabs.id(), titles = w.tabs.title(), urls = w.tabs.url()
            ids.forEach((id, i) => out.tabs.push({ id: String(id), title: titles[i] || '', url: urls[i] || '' }))
          }
          return JSON.stringify(out)
        }
        """

    private static let close = """
        function run(argv) {
          for (const w of Application(Number(argv[0])).windows()) {
            if (w.mode() !== 'normal') continue
            const at = w.tabs.id().map(String).indexOf(argv[1])
            if (at >= 0) { w.tabs[at].close(); return 'ok' }
          }
          return 'gone'
        }
        """

    static let deniedText = "Falta a permissão. Ligue em Ajustes do Sistema › Privacidade e Segurança › Automação › Ronda."

    private struct Answer: Decodable {
        struct Tab: Decodable { let id: String; let title: String; let url: String }
        let tabs: [Tab]
        let hidden: Int
    }

    func list(_ pid: Int32) async throws -> BrowserListing {
        // Folga para o usuário responder à permissão na primeira vez.
        let text = try await run(Self.list, [String(pid)], timeout: 90)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(text.utf8)) else { throw ActionError("não deu para entender a resposta do navegador") }
        return BrowserListing(tabs: answer.tabs.map { tab in
            let site = Self.site(tab.url), title = PlainText.line(tab.title, limit: 120)
            return BrowserTab(id: tab.id, title: title.isEmpty ? site : title, site: site)
        }, hidden: answer.hidden)
    }

    func close(_ tab: BrowserTab, in pid: Int32) async throws {
        // O título muda sozinho, como num contador de mensagens. O site é que diz se a aba ainda é a mesma.
        guard let current = try await list(pid).tabs.first(where: { $0.id == tab.id }) else { throw ActionError("a aba já foi fechada") }
        guard current.site == tab.site else { throw ActionError("a aba foi para outro site, confira de novo") }
        guard try await run(Self.close, [String(pid), tab.id], timeout: 15) == "ok" else { throw ActionError("a aba já foi fechada") }
        for _ in 0..<10 {
            if try await !list(pid).tabs.contains(where: { $0.id == tab.id }) { return }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw ActionError("o navegador não fechou a aba. Ele pode estar perguntando algo nela")
    }

    /// Só o endereço do site: o resto pode ter uma chave de acesso.
    static func site(_ url: String) -> String {
        guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty else { return "página local" }
        if ["chrome", "chrome-extension", "brave", "edge", "vivaldi"].contains(parts.scheme) { return "página do navegador" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func run(_ script: String, _ arguments: [String], timeout: Double) async throws -> String {
        guard let result = try? await shell.run(path: osascript, ["-l", "JavaScript", "-e", script] + arguments, timeout: timeout) else { throw ActionError("não foi possível falar com o navegador") }
        if result.ok { return result.trimmed }
        // -1743 é a recusa da permissão.
        if result.errorText.contains("-1743") { throw ActionError(Self.deniedText) }
        throw ActionError(result.timedOut ? "o navegador demorou a responder" : "o navegador não respondeu")
    }
}
