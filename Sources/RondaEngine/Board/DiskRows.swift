import Foundation

extension Board {
    /// `restorable`: o que está na Lixeira e a Ronda ainda sabe pôr de volta.
    static func row(_ item: DiskItem, restorable: () -> Int, xcode: () -> String?, _ now: Date) -> Row {
        func ago(_ date: Date) -> String { now.timeIntervalSince(date) < 86_400 ? "hoje" : "há " + days(since: date, now) }
        let kind: Row.Kind, detail: String
        var action = Action(title: "Apagar", confirmation: item.question, help: "Pergunta antes de apagar. Não dá para desfazer.")
        switch item.kind {
        case .simulator:
            kind = .simulator
            detail = (item.version.map { $0 + " · " } ?? "") + (item.isRunning ? "ligado agora" : item.date.map { "usado " + ago($0) } ?? "nunca usado")
            if item.isRunning { action = Action(title: "Apagar", effect: .explain("Está ligado agora. Desligue o simulador antes de apagar."), help: "Só dá para apagar desligado.") }
        case .image:
            kind = .image
            detail = [item.askers ?? item.date.map { "no Mac " + (now.timeIntervalSince($0) < 86_400 ? "desde hoje" : ago($0)) }, item.version].compactMap(\.self).joined(separator: " · ")
        case .npmCache:
            kind = .cache
            detail = "se refaz sozinho"
            action.help = "Pergunta antes de limpar. As próximas instalações demoram mais."
        case .runtime:
            kind = .runtime
            detail = item.date.map { "usado " + ago($0) } ?? "sem uso registrado"
            action = Action(title: "Abrir Xcode", effect: xcode().map(Action.Effect.launch) ?? .explain("O Xcode não foi encontrado."), help: "As versões ficam em Ajustes, Componentes. Apagar uma leva os simuladores dela.")
        case .trash(let path):
            kind = .trash
            let restorable = restorable()
            detail = item.bytes == nil ? "não deu para medir" : restorable > 0 ? "inclui " + Format.count(restorable, "worktree que a Ronda restaura", "worktrees que a Ronda restaura") : "esvazie pelo Finder"
            action = Action(title: "Abrir", effect: .launch(path), help: "Abre a Lixeira no Finder." + (restorable > 0 ? " Esvaziar tira da Ronda a chance de restaurar as worktrees." : ""))
        }
        return Row(id: item.id, kind: kind, title: item.name, detail: detail, tone: item.demand.projects.isEmpty ? .quiet : .attention, presence: item.isRunning ? .online : nil, bytes: item.bytes, since: item.date, help: item.references, action: action)
    }
}
