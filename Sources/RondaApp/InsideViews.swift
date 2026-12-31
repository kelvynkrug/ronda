import RondaEngine
import SwiftUI

struct PartsTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.mudo)
            .padding(EdgeInsets(top: 8, leading: 12, bottom: 2, trailing: 12))
            .accessibilityAddTraits(.isHeader)
    }
}

/// Do que se tratava a sessão, nas palavras de quem a usou.
struct StoryView: View {
    let story: RondaMonitor.Story
    let reveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let text = story.story {
                StoryLines(story: text)
            } else {
                Text(story.isReading ? "Lendo a conversa…" : "Não há conversa gravada que a Ronda saiba ler.").font(.system(size: 12)).foregroundStyle(Theme.mudo)
            }
            if let folder = story.folder {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head)
                        if let branch = story.story?.branch { Text("branch \(branch)").lineLimit(1).truncationMode(.middle) }
                    }
                    .font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                    Spacer(minLength: 4)
                    Button("Abrir pasta", action: reveal).buttonStyle(ActionButtonStyle(kind: .soft)).hint("Mostra no Finder a pasta em que a sessão está.")
                }
            }
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 6, trailing: 8))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StoryLines: View {
    let story: SessionStory

    var body: some View {
        if let subject = story.subject { line("Assunto", subject) }
        if let request = story.request { line("Seu último pedido", request) }
        if let reply = story.reply { line("Onde parou", reply) }
    }

    private func line(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.mudo)
            Text(verbatim: text).font(.system(size: 12.5)).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Abas do navegador, pelo título.
struct TabsView: View {
    let monitor: RondaMonitor
    let id: String
    let tabs: RondaMonitor.Tabs
    @State private var showsAll = false

    private static let visible = 6

    var body: some View {
        switch tabs.state {
        case .locked:
            HStack(spacing: 8) {
                note("Para ver as abas pelo título, o macOS pede sua permissão. Os títulos ficam só nesta tela.")
                Button("Ver abas") { monitor.unlockTabs(id) }.buttonStyle(ActionButtonStyle(kind: .soft)).hint("O macOS pergunta se a Ronda pode controlar o \(tabs.browser).")
            }
            .padding(.trailing, 8)
        case .reading: note("Lendo as abas…")
        case .failed(let text): note(text)
        case .ready(let listing):
            PartsTitle(text: Format.count(listing.tabs.count, "aba aberta", "abas abertas") + (listing.hidden > 0 ? " e " + Format.count(listing.hidden, "anônima", "anônimas") : ""))
            let shown = showsAll || listing.tabs.count <= Self.visible + 1 ? listing.tabs : Array(listing.tabs.prefix(Self.visible))
            ForEach(shown) { row($0) }
            if shown.count < listing.tabs.count || showsAll {
                Disclosure(title: showsAll ? "Mostrar menos abas" : "Ver todas as \(listing.tabs.count)", isExpanded: $showsAll)
            }
        }
    }

    @ViewBuilder private func row(_ tab: BrowserTab) -> some View {
        let key = RondaMonitor.tabRow(tab, id)
        if let activity = monitor.activities[key] {
            ActivityRow(activity: activity, icon: "globe", title: tab.title, confirmTitle: "", confirm: {}, dismiss: { monitor.dismiss(key) }, undo: { _ in })
        } else {
            HStack(spacing: 10) {
                RowIcon(name: "globe")
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: tab.title).font(.system(size: 13, weight: .semibold))
                    Text(verbatim: tab.site).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                }
                .lineLimit(1)
                Spacer(minLength: 2)
                Button("Fechar") { monitor.close(tab, in: id) }.buttonStyle(ActionButtonStyle(kind: .soft))
                    .hint("Fecha só esta aba. ⇧⌘T no navegador abre de novo.").accessibilityLabel("Fechar a aba \(tab.title)")
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .hint(tab.title + "\n" + tab.site)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true)
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 6, trailing: 4)).frame(maxWidth: .infinity, alignment: .leading)
    }
}
