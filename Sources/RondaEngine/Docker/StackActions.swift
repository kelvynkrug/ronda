import Foundation

struct StackActions: Sendable {
    let shell: Shell
    var curl = "/usr/bin/curl"

    /// Num prazo curto, a stack só para se nada passou pela rede dela desde a leitura que a listou.
    func confirmQuiet(_ stack: DockerStack) async throws {
        guard let socket = await DockerTraffic.socket(shell: shell) else { throw ActionError("não deu para conferir se ela está em uso", question: "Não deu para conferir se ela está em uso. Parar mesmo assim?") }
        let traffic = await DockerTraffic.collect(ids: stack.containers.map(\.id), socket: socket, curl: curl)
        for container in stack.containers {
            guard let bytes = traffic[container.id] else { throw ActionError("não deu para conferir se ela está em uso", question: "Não deu para conferir se ela está em uso. Parar mesmo assim?") }
            guard bytes == container.traffic else { throw ActionError("foi usada agora há pouco", question: "Foi usada agora há pouco. Parar mesmo assim?") }
        }
    }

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

    /// Um container só. Os outros da stack seguem no ar.
    func check(_ shown: DockerContainer, in stack: DockerStack, accepted: String?) async throws -> DockerContainer {
        guard let inventory = await DockerCollector.inventory(shell: shell) else { throw ActionError("o Docker não respondeu") }
        guard let now = inventory.stacks(usage: [:]).first(where: { $0.name == stack.name }), let current = now.containers.first(where: { $0.id == shown.id }) else { throw ActionError("o container já não está no ar") }
        guard current.startedAt != nil else { throw ActionError("o Docker não deu os detalhes do container, tente de novo") }
        if let warning = now.stoppingWarning(for: current), warning != accepted { throw ActionError(warning, needsConfirmation: true) }
        return current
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

extension DockerStack {
    var stoppingRisk: String? {
        let lost = containers.filter(\.isTemporary).count
        return lost == 0 ? nil : Format.count(lost, "container temporário será apagado", "containers temporários serão apagados") + " ao parar"
    }

    func stoppingWarning(for container: DockerContainer) -> String? {
        let risks = [
            container.isTemporary ? "Ele é temporário e será apagado ao parar" : nil, containers.count > 1 ? "Os outros containers de \(name) podem depender dele" : nil,
        ].compactMap(\.self)
        return risks.isEmpty ? nil : risks.joined(separator: ". ") + ". Parar mesmo assim?"
    }

    var stoppingWarning: String? { stoppingRisk.map { $0 + ". Parar mesmo assim?" } }
}
