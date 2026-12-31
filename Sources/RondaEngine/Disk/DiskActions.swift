import Foundation

/// Apaga um item por vez, sempre pelo comando do próprio dono dele e sem forçar.
struct DiskActions: Sendable {
    let shell: Shell
    var xcrun = "/usr/bin/xcrun"
    var home = NSHomeDirectory()
    var folders = ProjectFolders(fixed: [])
    var processes: @Sendable () -> [ProcessSample] = { ProcessCollector.collect() }

    /// Relê o item antes de apagar. O que mudou desde a leitura não sai com a resposta antiga.
    func check(_ shown: DiskItem, accepted: String?) async throws {
        switch shown.kind {
        case .simulator:
            let collector = DiskCollector(shell: shell, usage: DiskUsage(shell: shell), xcrun: xcrun)
            guard let list = await collector.simulators() else { throw ActionError("não foi possível ler os simuladores") }
            guard let current = list.first(where: { $0.id == shown.id }) else { throw ActionError("ele já foi apagado") }
            guard !current.isRunning else { throw ActionError("ele está ligado agora. Desligue antes de apagar") }
            guard current.date == shown.date, current.name == shown.name else { throw ActionError("ele foi usado depois da leitura. Confira de novo") }
        case .image(let id, let references):
            for reference in references {
                guard let found = try? await shell.run(.docker, ["image", "inspect", "--format", "{{.Id}}", reference]), found.ok else { throw ActionError("ela já foi apagada, ou o Docker não respondeu") }
                guard found.trimmed == id else { throw ActionError("\(reference) agora é outra imagem. Confira de novo") }
            }
            guard folders.imageDemand().demand(for: references) == shown.demand else { throw ActionError("o que os projetos pedem mudou. Confira de novo") }
            guard let users = try? await shell.run(.docker, ["ps", "-a", "--filter", "ancestor=" + id, "--format", "{{.Names}}"]), users.ok else { throw ActionError("o Docker não respondeu") }
            guard users.trimmed.isEmpty else { throw ActionError("há um container feito a partir dela: \(users.trimmed.split(whereSeparator: \.isNewline)[0])") }
        case .npmCache:
            guard !processes().contains(where: Self.isInstalling) else { throw ActionError("há uma instalação do npm em curso, espere ela terminar") }
        case .runtime, .trash: throw ActionError("a Ronda não apaga este item")
        }
        guard let question = shown.question, question == accepted else { throw ActionError(shown.question ?? "", needsConfirmation: true) }
    }

    func erase(_ item: DiskItem) async throws {
        switch item.kind {
        case .simulator(let udid):
            guard UUID(uuidString: udid) != nil else { throw ActionError("o identificador do simulador não é válido") }
            try await run(path: xcrun, ["simctl", "delete", udid], timeout: 120, "não foi possível apagar o simulador")
        case .image(let id, let references):
            guard let docker = shell.tools.path(.docker) else { throw ActionError("o Docker não foi encontrado") }
            try await run(path: docker, ["image", "rm"] + (references.isEmpty ? [id] : references), timeout: 120, references.count > 1 ? "o Docker não apagou a imagem inteira. Um dos nomes dela pode ter saído" : "o Docker não apagou a imagem")
        case .npmCache(let path):
            guard let npm = npmPath() else { throw ActionError("o npm não foi encontrado") }
            // Ele é um script do Node, que mora na mesma pasta.
            let search = [(npm as NSString).deletingLastPathComponent] + shell.tools.searchPath
            try await run(path: npm, ["cache", "clean", "--force", "--cache", path], environment: ["PATH": search.joined(separator: ":")], timeout: 300, "o npm não limpou o cache")
        case .runtime, .trash: throw ActionError("a Ronda não apaga este item")
        }
    }

    private func run(path: String, _ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval, _ failure: String) async throws {
        guard let result = try? await shell.run(path: path, arguments, cwd: home, environment: environment, timeout: timeout) else { throw ActionError(failure) }
        guard !result.timedOut else { throw ActionError("demorou demais, e parte pode ter saído. Confira de novo") }
        guard result.ok else { throw ActionError(failure) }
    }

    /// O nvm guarda um npm por versão do Node, fora das pastas conhecidas.
    func npmPath() -> String? {
        let folder = home + "/.nvm/versions/node"
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return (shell.tools.searchPath + versions.map { "\(folder)/\($0)/bin" }).map { $0 + "/npm" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Só quem grava no cache. Um `npm run dev` ou um MCP aberto por `npx` já leu o que precisava.
    static func isInstalling(_ process: ProcessSample) -> Bool {
        let words = process.arguments.joined(separator: " ").split(separator: " ").map(String.init)
        guard let index = words.firstIndex(where: { ["npm", "npm-cli.js"].contains(($0 as NSString).lastPathComponent) }) else { return false }
        return words.dropFirst(index + 1).first { !$0.hasPrefix("-") }.map { ["install", "i", "ci", "add", "update", "up", "upgrade", "cache"].contains($0) } ?? false
    }
}
