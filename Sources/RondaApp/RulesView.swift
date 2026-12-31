import RondaEngine
import RondaPanel
import SwiftUI

struct RulesHeader: View {
    let back: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            CircleButton(symbol: "chevron.left", label: "Voltar", hint: "Voltar (Esc)", action: back).keyboardShortcut(.cancelAction)
            Text("Ajustes").font(Theme.rounded(15)).accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(EdgeInsets(top: 11, leading: 10, bottom: 6, trailing: 10))
    }
}

/// Quando algo parado entra na sugestão de limpeza.
struct RulesView: View {
    let monitor: RondaMonitor
    let panel: Panel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelCard(panel: panel)
            Text("Regras de limpeza").font(Theme.rounded(13)).padding(EdgeInsets(top: 18, leading: 10, bottom: 2, trailing: 10)).accessibilityAddTraits(.isHeader)
            note("Dizem quando algo entra em “Dá para liberar”. Nada sai sem o seu clique.").padding(.bottom, 10)
            VStack(spacing: 6) {
                LimitCard(icon: "terminal", title: "Sessões", detail: "Contando da última atividade.", hours: monitor.rules.sessionHours) { monitor.change(.sessions(hours: $0)) }
                LimitCard(
                    icon: "shippingbox", title: "Stacks do Docker",
                    detail: monitor.rules.stackHours < CleaningRules.usual
                        ? "Só entra se a rede dela ficou parada o prazo inteiro com a Ronda olhando. Sem isso, vale 1 dia."
                        : "Contando do tempo no ar, sem sessão ativa no projeto.",
                    hours: monitor.rules.stackHours
                ) { monitor.change(.stacks(hours: $0)) }
            }
            FoldersSection(monitor: monitor)
            Text("Projetos").font(Theme.rounded(13)).padding(EdgeInsets(top: 18, leading: 10, bottom: 2, trailing: 10)).accessibilityAddTraits(.isHeader)
            note("Desligado, ele nunca é sugerido. Os botões de cada linha continuam.").padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(monitor.ruleProjects, id: \.id) { project in
                    ProjectToggle(name: project.name, isOn: monitor.rules.spared[project.id] == nil) { monitor.change(.project(id: project.id, name: project.name, isSpared: !$0)) }
                }
            }
            .padding(4)
            .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 16, trailing: 12))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
    }
}

/// Onde a Ronda procura repositórios. Ela acha sozinha, e aqui dá para tirar e pôr.
private struct FoldersSection: View {
    let monitor: RondaMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Pastas de projetos").font(Theme.rounded(13)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Adicionar") { FolderChooser.shared.open(monitor) }.buttonStyle(ActionButtonStyle(kind: .plain)).hint("Escolher outra pasta, inclusive em Mesa, Documentos, Downloads ou num disco externo")
            }
            .padding(EdgeInsets(top: 14, leading: 10, bottom: 0, trailing: 4))
            Text("A Ronda acha sozinha as que têm repositórios git, dentro da sua pasta pessoal.")
                .font(.system(size: 12)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true)
                .padding(EdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 10))
            if !monitor.folders.isEmpty {
                VStack(spacing: 0) { ForEach(monitor.folders) { row($0) } }
                    .padding(4)
                    .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func row(_ folder: ProjectFolder) -> some View {
        let isRemoved = folder.state == .removed
        return HStack(spacing: 10) {
            RowIcon(name: "folder")
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: folder.name).font(.system(size: 13, weight: .medium)).foregroundStyle(isRemoved ? Theme.mudo : Theme.texto).lineLimit(1).truncationMode(.middle)
                Text(detail(folder.state)).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
            }
            Spacer(minLength: 4)
            if isRemoved {
                Button("Incluir") { try? monitor.addFolder(folder.path) }.buttonStyle(ActionButtonStyle(kind: .soft)).accessibilityLabel("Incluir \(folder.name)")
            } else {
                Button("Tirar") { monitor.removeFolder(folder) }.buttonStyle(ActionButtonStyle(kind: .soft))
                    .hint("A Ronda deixa de olhar esta pasta. Nada é apagado.").accessibilityLabel("Tirar \(folder.name)")
            }
        }
        .padding(.horizontal, 6).frame(height: 44)
        .accessibilityElement(children: .contain)
    }

    private func detail(_ state: ProjectFolder.State) -> String {
        switch state {
        case .searching: "Procurando…"
        case .found(0): "Nenhum repositório até 3 pastas abaixo"
        case .found(let count): Format.count(count, "repositório", "repositórios")
        case .missing: "Não está neste Mac agora"
        case .locked: "Sem permissão para ler"
        case .removed: "Fora da Ronda"
        }
    }
}

/// A janela de escolher pasta. O popover fecha quando ela abre, então a recusa aparece nela mesma.
@MainActor private final class FolderChooser: NSObject, NSOpenSavePanelDelegate {
    static let shared = FolderChooser()
    private var panel: NSOpenPanel?
    private var monitor: RondaMonitor?

    func open(_ monitor: RondaMonitor) {
        NSApp.activate()
        if let panel { return panel.makeKeyAndOrderFront(nil) }
        let panel = NSOpenPanel()
        (self.panel, self.monitor) = (panel, monitor)
        (panel.canChooseFiles, panel.canChooseDirectories) = (false, true)
        (panel.prompt, panel.message) = ("Adicionar", "Escolha a pasta onde ficam seus projetos")
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.delegate = self
        panel.begin { response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel.url { try? monitor.addFolder(url.path) }
                self.panel = nil
            }
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        do { try monitor?.checkFolder(url.path) } catch let error as ActionError {
            throw NSError(domain: "Ronda", code: 1, userInfo: [NSLocalizedDescriptionKey: error.message])
        }
    }
}

private struct LimitCard: View {
    let icon: String
    let title: String
    let detail: String
    let hours: Int
    let choose: (Int) -> Void
    @Namespace private var selection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RowIcon(name: icon)
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    ForEach(CleaningRules.choices, id: \.self) { choice in
                        let isOn = choice == hours
                        Button { withAnimation(.snappy(duration: 0.22)) { choose(choice) } } label: {
                            Text(CleaningRules.title(hours: choice)).font(.system(size: 12, weight: isOn ? .semibold : .regular)).lineLimit(1).fixedSize()
                                .padding(.horizontal, 10).frame(height: 24)
                                .background { if isOn { Capsule(style: .circular).fill(Theme.destaque).matchedGeometryEffect(id: "ligado", in: selection) } }
                                .contentShape(.capsule)
                        }
                        .buttonStyle(QuietButtonStyle(isOn: isOn))
                        .accessibilityLabel("\(title): sugerir após \(CleaningRules.title(hours: choice))")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(Theme.elevado, in: Capsule(style: .circular))
            }
            Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true).padding(.leading, 40)
        }
        .padding(10)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

private struct ProjectToggle: View {
    let name: String
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding { isOn } set: { set($0) }) {
            Text(verbatim: name).font(.system(size: 13, weight: .medium)).foregroundStyle(isOn ? Theme.texto : Theme.mudo).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.mini).tint(Theme.menta)
        .padding(.horizontal, 10).frame(height: 36)
        .accessibilityLabel("Sugerir limpeza de \(name)")
    }
}

/// Regra proposta pela IA. O texto é do app, e só o clique a põe em vigor.
struct RuleCard: View {
    let monitor: RondaMonitor
    let change: RuleChange
    /// Como estava antes do clique, para desfazer.
    @State private var before: CleaningRules?

    var body: some View {
        let isApplied = change.applied(to: monitor.rules) == monitor.rules
        HStack(spacing: 10) {
            RowIcon(name: isApplied ? "checkmark" : "slider.horizontal.3", color: isApplied ? Theme.menta : Theme.mudo)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: change.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(isApplied ? "Em vigor" : change.current(in: monitor.rules)).font(.system(size: 11.5)).foregroundStyle(isApplied ? Theme.menta : Theme.mudo)
            }
            Spacer(minLength: 4)
            if !isApplied {
                Button("Aplicar") {
                    before = monitor.rules
                    monitor.change(change)
                }
                .buttonStyle(ActionButtonStyle(kind: .filled)).hint("Muda só o que é sugerido. Nada é encerrado sozinho.")
            } else if let before {
                Button("Desfazer") { monitor.use(before) }.buttonStyle(ActionButtonStyle(kind: .outline))
            }
        }
        .padding(10)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
