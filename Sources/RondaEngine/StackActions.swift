import Foundation

/// Motivo pelo qual uma ação não foi feita, em texto pronto para a linha.
public struct ActionError: Error, Equatable {
    public var message: String
    /// A ação só segue se o usuário confirmar.
    public var needsConfirmation = false

    init(_ message: String, needsConfirmation: Bool = false) {
        self.message = message
        self.needsConfirmation = needsConfirmation
    }
}

struct StackActions: Sendable {
    let shell: Shell

    /// Ids na ordem em que os containers subiram, que é a ordem para subir de novo. Recusa se a stack mudou desde a tela.
    func check(_ shown: DockerStack, accepted: String?) async throws -> [DockerContainer] {
        guard let inventory = await DockerCollector.inventory(shell: shell) else { throw ActionError("o Docker não respondeu") }
        guard let current = inventory.stacks(usage: [:]).first(where: { $0.name == shown.name }) else { throw ActionError("a stack já não está no ar") }
        guard Set(current.containers.map(\.id)) == Set(shown.containers.map(\.id)) else { throw ActionError("os containers mudaram, confira de novo") }
        // Sem os detalhes de todos não dá para saber quais somem ao parar.
        guard current.containers.allSatisfy({ $0.startedAt != nil }) else { throw ActionError("o Docker não deu os detalhes de todos os containers, tente de novo") }
        if let warning = current.stoppingWarning, warning != accepted { throw ActionError(warning, needsConfirmation: true) }
        return current.containers.sorted { ($0.startedAt ?? .distantPast, $0.name) < ($1.startedAt ?? .distantPast, $1.name) }
    }

    /// Para sem remover nada. `progress` recebe quantos já pararam.
    func stop(_ containers: [String], progress: @escaping @Sendable (Int) async -> Void) async throws {
        var stopped = 0, failures: [String] = []
        await progress(0)
        await withTaskGroup(of: String?.self) { group in
            for id in containers { group.addTask { await run(["stop", "--time", "30", id]) } }
            for await failure in group {
                if let failure { failures.append(failure) } else { stopped += 1 }
                await progress(stopped)
            }
        }
        guard let first = failures.first else { return }
        // O Docker pode ter parado tudo mesmo que o comando não tenha terminado bem.
        if let left = await DockerCollector.inventory(shell: shell), Set(left.rows.map(\.id)).isDisjoint(with: containers) { return }
        throw ActionError("\(failures.count) de \(containers.count) não pararam: \(first)")
    }

    func start(_ containers: [String]) async throws {
        if let failure = await run(["start"] + containers) { throw ActionError(failure) }
    }

    /// `nil` quando deu certo.
    private func run(_ arguments: [String]) async -> String? {
        do {
            let result = try await shell.run(.docker, arguments, timeout: 90)
            if result.ok { return nil }
            return result.timedOut ? "o Docker demorou demais" : result.errorText.split(whereSeparator: \.isNewline).first.map(String.init) ?? "o Docker recusou o pedido"
        } catch { return "Docker não encontrado" }
    }
}
