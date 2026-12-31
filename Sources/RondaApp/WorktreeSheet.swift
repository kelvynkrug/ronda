import RondaEngine
import SwiftUI

struct WorktreeHeader: View {
    let monitor: RondaMonitor
    let review: Review

    var body: some View {
        HStack(spacing: 6) {
            CircleButton(symbol: "chevron.left", label: "Voltar", hint: "Voltar (Esc)") { monitor.closeReview() }
            VStack(alignment: .leading, spacing: 1) {
                Text(review.title).font(Theme.rounded(15)).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
        }
        .hint(review.worktree.path)
        .padding(EdgeInsets(top: 11, leading: 10, bottom: 8, trailing: 14))
        .background { Button("") { monitor.closeReview() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    private var detail: String {
        [review.project, monitor.row(review.row)?.detail.components(separatedBy: " · ").first, review.worktree.diskBytes.map { Format.size($0) + " em disco" }].compactMap(\.self).joined(separator: " · ")
    }
}

/// O que está solto na worktree e onde mais aquilo existe.
struct WorktreeSheet: View {
    let monitor: RondaMonitor
    let review: Review

    /// A pasta também pode ter saído por fora, e aí nada garante que a branch continue.
    private var wasTrashedHere: Bool { if case .done = monitor.activities[review.activity] { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let past = review.past, !review.isGone { PastView(monitor: monitor, past: past) }
            switch review.reading {
            case _ where review.isGone: notice("A pasta não está mais aqui", review.worktree.branch.flatMap { !wasTrashedHere || review.worktree.state.isDisposable ? nil : "Os commits continuam na branch \($0). Não a apague antes de levá-los para a main." } ?? "Ela foi movida ou apagada.")
            case .loading: notice("Lendo os arquivos", "Comparando com a main e com as outras worktrees do projeto.", isWorking: true)
            case .failed: notice("Não deu para ler tudo", "Pode haver um conflito por resolver ou outro repositório dentro dela. Abra a pasta para ver de perto.")
            case .ready(let work):
                if work.files.isEmpty, work.commits.isEmpty {
                    work.base == nil ? notice("Nenhum arquivo solto", "Sem uma main remota conhecida, não há como saber se falta levar algum commit." + (review.worktree.folderRefusal == nil && review.worktree.branch != nil ? " Tudo está na branch, que continua mesmo sem a pasta." : "")) : notice("Nada pendente aqui", "Nenhum arquivo solto e nenhum commit fora da main.")
                }
                if !work.files.isEmpty { WhereItIs(work: work) }
                if !work.commits.isEmpty { CommitList(titles: work.commits, base: work.base) }
                ForEach(Self.kinds, id: \.kind) { kind in
                    let files = work.files.filter { $0.kind == kind.kind }
                    if !files.isEmpty { FileList(title: kind.title, files: files) { monitor.revealReviewed($0) } }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 2, leading: 12, bottom: 16, trailing: 12))
    }

    private static let kinds: [(kind: LooseFile.Kind, title: String)] = [(.changed, "Alterados"), (.new, "Novos"), (.deleted, "Apagados")]

    private func notice(_ title: String, _ text: String, isWorking: Bool = false) -> some View {
        VStack(spacing: 8) {
            if isWorking { SpinningRadar(size: 30) }
            Text(title).font(Theme.rounded(14))
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.mudo).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 32)
    }
}

/// Do que tratava a última conversa que aconteceu na worktree, para lembrar antes de decidir.
private struct PastView: View {
    let monitor: RondaMonitor
    let past: PastConversation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Última conversa").font(Theme.rounded(13)).accessibilityAddTraits(.isHeader)
                Text("há " + Format.elapsed(from: past.date, to: Date())).font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                Spacer(minLength: 4)
                if monitor.isPastOpen {
                    Text("aberta agora").font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
                } else {
                    Button("Retomar") { monitor.resumePast() }.buttonStyle(ActionButtonStyle(kind: .soft)).hint("Abre esta conversa no terminal, de onde parou.")
                }
            }
            StoryLines(story: past.story)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Quanto do trabalho já está salvo em outro lugar e quanto só existe aqui.
private struct WhereItIs: View {
    let work: LooseWork

    private struct Part: Identifiable { var id: String, count: Int, color: Color, note: String? }

    private var parts: [Part] {
        var parts: [Part] = []
        if work.onlyHere > 0 { parts.append(Part(id: "só \(work.onlyHere == 1 ? "existe" : "existem") aqui", count: work.onlyHere, color: Theme.ambar, note: nil)) }
        if let twin = work.twin {
            let loose = twin.count - twin.committed
            parts.append(Part(id: twin.name.map { "também em " + $0 } ?? "também na pasta principal", count: twin.count, color: Theme.texto.opacity(0.55), note: loose == 0 ? "Lá em commit." : (twin.committed == 0 ? "Lá também" : "\(loose) lá também") + " sem commit. Se aquela pasta for limpa, só \(loose == 1 ? "resta" : "restam") aqui."))
        }
        if work.inMain > 0 { parts.append(Part(id: "já \(work.inMain == 1 ? "igual" : "iguais") na main", count: work.inMain, color: Theme.menta, note: nil)) }
        let deleted = work.files.count - parts.reduce(0) { $0 + $1.count }
        if deleted > 0 { parts.append(Part(id: deleted == 1 ? "apagado aqui" : "apagados aqui", count: deleted, color: Theme.texto.opacity(0.25), note: nil)) }
        return parts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("\(work.files.count)").font(Theme.rounded(30)).monospacedDigit()
                Text(work.files.count == 1 ? "arquivo sem commit" : "arquivos sem commit").font(.system(size: 13, weight: .medium))
                Spacer(minLength: 4)
                Text("+\(work.added)  −\(work.removed)").font(Theme.rounded(12.5)).monospacedDigit().foregroundStyle(Theme.mudo)
                    .accessibilityLabel("\(work.added) linhas a mais, \(work.removed) a menos")
            }
            GeometryReader { area in
                HStack(spacing: 3) {
                    ForEach(parts) { part in
                        Capsule().fill(part.color).frame(width: max(6, (area.size.width - 3 * Double(parts.count - 1)) * Double(part.count) / Double(max(work.files.count, 1))))
                    }
                }
                .frame(width: area.size.width, alignment: .leading)
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(parts) { part in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(part.color).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2) {
                            (Text("\(part.count) ").fontWeight(.semibold) + Text(part.id)).font(.system(size: 12.5)).lineLimit(2)
                            if let note = part.note { Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if work.base == nil { Text("Sem uma main remota conhecida, não há com o que comparar.").font(.system(size: 11.5)).foregroundStyle(Theme.mudo) }
            }
        }
        .padding(14)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct CommitList: View {
    let titles: [String]
    let base: String?
    @State private var isExpanded = false

    var body: some View {
        let shown = isExpanded ? titles : Array(titles.prefix(3))
        VStack(alignment: .leading, spacing: 6) {
            SheetTitle(text: "Commits fora da main", count: titles.count)
            Card {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, title in
                    Text(title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail).hint(title)
                        .padding(.horizontal, 10).frame(height: 28)
                }
                if titles.count > 3 { Disclosure(title: isExpanded ? "Mostrar menos" : "Mais \(titles.count - 3)", isExpanded: $isExpanded) }
            }
        }
    }
}

private struct SheetTitle: View {
    let text: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(Theme.rounded(13.5))
            Text("\(count)").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Theme.mudo)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Lista curta aparece inteira. Longa, vem dobrada por pasta.
private struct FileList: View {
    let title: String
    let files: [LooseFile]
    let open: (String) -> Void

    private struct Folder: Identifiable { var id: String, files: [LooseFile] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SheetTitle(text: title, count: files.count)
            Card {
                if files.count <= 8 {
                    ForEach(files) { FileRow(file: $0, name: $0.path, open: open) }
                } else {
                    ForEach(folders) { FolderRow(name: $0.id, files: $0.files, open: open) }
                }
            }
        }
    }

    /// Primeira pasta em que os caminhos se separam.
    private var folders: [Folder] {
        let parts = files.map { $0.path.split(separator: "/").dropLast().map(String.init) }
        var common = parts.first ?? []
        for part in parts { common = zip(common, part).prefix { $0 == $1 }.map(\.0) }
        return Dictionary(grouping: zip(files, parts)) { $0.1.prefix(common.count + 1).joined(separator: "/") }
            .map { Folder(id: $0.key, files: $0.value.map(\.0)) }.sorted { ($0.files.count, $1.id) > ($1.files.count, $0.id) }
    }
}

private struct FolderRow: View {
    let name: String
    let files: [LooseFile]
    let open: (String) -> Void
    @State private var isExpanded = false

    var body: some View {
        Disclosure(title: (name.isEmpty ? "na raiz" : name + "/") + "  ·  \(files.count)", isExpanded: $isExpanded)
        if isExpanded { ForEach(files) { FileRow(file: $0, name: name.isEmpty ? $0.path : String($0.path.dropFirst(name.count + 1)), open: open).padding(.leading, 30) } }
    }
}

private struct FileRow: View {
    let file: LooseFile
    let name: String
    let open: (String) -> Void
    @State private var hovering = false

    var body: some View {
        Button { open(file.path) } label: {
            HStack(spacing: 8) {
                Text(name).font(.system(size: 12.5)).foregroundStyle(Theme.texto).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 6)
                if file.isInMain {
                    HStack(spacing: 5) {
                        Circle().fill(Theme.menta).frame(width: 6, height: 6)
                        Text("na main")
                    }
                } else if let numbers {
                    Text(numbers).monospacedDigit()
                }
            }
            .font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
            .padding(.horizontal, 10).frame(height: 28)
            .background(hovering ? Theme.elevado : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(file.kind == .deleted)
        .onHover { hovering = $0 && file.kind != .deleted }
        .hint(file.kind == .deleted ? file.path : file.path + "\nMostrar no Finder")
    }

    private var numbers: String? {
        let parts = [file.added.flatMap { $0 > 0 ? "+\($0)" : nil }, file.removed.flatMap { $0 > 0 ? "−\($0)" : nil }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Ações da folha, sempre à vista.
struct WorktreeActionBar: View {
    let monitor: RondaMonitor
    let review: Review

    private var hasWork: Bool { review.work.map { !$0.files.isEmpty || !$0.commits.isEmpty || $0.base == nil } ?? false }
    /// Nenhum commit depende da pasta: dá para apagar só ela.
    private var canTrashFolder: Bool { !canDelete && review.worktree.folderRefusal == nil && review.work?.files.isEmpty == true }
    /// Sem main remota não há para onde levar, então apagar a pasta vira a ação principal.
    private var hasNowhereToGo: Bool { canTrashFolder && review.work?.base == nil }
    private var folderTitle: String { review.worktree.branch == nil ? "Apagar a pasta" : "Apagar a pasta e manter a branch" }
    private static let folderHint = "Move a pasta para a Lixeira. Os commits continuam no repositório, e dá para restaurar."
    /// Sem nada pendente, a lista já oferece apagar.
    private var canDelete: Bool { review.work?.files.isEmpty == true && monitor.row(review.row)?.action?.effect == .end }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let activity = monitor.activities[review.activity] {
                ActivityRow(
                    activity: activity, icon: "arrow.triangle.branch", title: review.title, confirmTitle: monitor.confirmTitle(review.activity) ?? "Seguir",
                    confirm: { monitor.confirm(review.activity) }, dismiss: { monitor.dismiss(review.activity) }, undo: { monitor.undo($0, on: review.activity) }
                )
            }
            if !isAsking, !review.isGone {
                HStack(spacing: 8) {
                    if canDelete {
                        Button {
                            let row = review.row
                            monitor.closeReview()
                            monitor.act(on: row)
                        } label: { Label("Apagar worktree", systemImage: "trash").frame(maxWidth: .infinity) }
                            .buttonStyle(WideButtonStyle())
                            .hint(Self.folderHint)
                    } else if hasNowhereToGo {
                        Button { monitor.trashReviewedFolder() } label: { Label(folderTitle, systemImage: "trash").frame(maxWidth: .infinity) }
                            .buttonStyle(WideButtonStyle())
                            .hint(Self.folderHint)
                    } else {
                        Button { monitor.takeReviewedToMain() } label: { Label("Levar para a main com IA", systemImage: "sparkles").frame(maxWidth: .infinity) }
                            .buttonStyle(WideButtonStyle())
                            .disabled(!hasWork)
                            .hint("Abre o Claude nesta pasta, em modo de plano e com este diagnóstico. Você aprova por lá.")
                    }
                    IconButton(symbol: "terminal", label: "Abrir no terminal") { monitor.openTerminal() }
                    IconButton(symbol: "folder", label: "Mostrar no Finder") { monitor.revealReviewed() }
                    if review.work?.files.isEmpty == false {
                        IconButton(symbol: "trash", label: "Descartar os arquivos", hint: "Descartar os arquivos. A Ronda guarda uma cópia para restaurar") { monitor.discardReviewed() }
                    } else if canTrashFolder, !hasNowhereToGo {
                        IconButton(symbol: "trash", label: folderTitle, hint: folderTitle + ". " + Self.folderHint) { monitor.trashReviewedFolder() }
                    }
                }
                .disabled(isBusy)
                if hasWork, !canDelete, !hasNowhereToGo { account.disabled(isBusy) }
            }
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12))
    }

    private var isBusy: Bool { monitor.activities[review.activity]?.isBusy == true }
    private var isAsking: Bool { if case .confirming? = monitor.activities[review.activity] { true } else { false } }

    private var account: some View {
        HStack(spacing: 4) {
            Text("Abre o Claude em modo de plano, na conta")
            Menu {
                Picker("Conta", selection: Binding { review.account } set: { monitor.choose($0) }) {
                    ForEach(review.accounts) { Text($0.name).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 3) {
                    Text(review.account.name).fontWeight(.semibold).foregroundStyle(Theme.texto)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                }
                .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .hint(review.isAccountKnown ? "Conta da última conversa neste projeto" : "Nenhuma conversa anterior neste projeto. Confira a conta")
            .accessibilityLabel("Conta")
            .accessibilityValue(review.account.name)
        }
        .font(.system(size: 11.5)).foregroundStyle(Theme.mudo)
        .frame(maxWidth: .infinity)
    }
}

private struct IconButton: View {
    let symbol: String
    let label: String
    var hint: String?
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 36, height: 36)
                .foregroundStyle(Theme.texto.opacity(hovering ? 1 : 0.8))
                .background(hovering ? Theme.destaque : Theme.elevado, in: Circle()).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .hint(hint ?? label)
        .accessibilityLabel(label)
    }
}

private struct WideButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.fundo)
            .frame(height: 36)
            .background(Theme.menta.opacity(hovering ? 1 : 0.9), in: Capsule(style: .circular))
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }
}
