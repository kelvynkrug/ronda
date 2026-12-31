import Foundation
import RondaEngine

struct PanelError: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}

/// Publica o painel na rede do Tailscale, numa porta só dele. Nunca na internet.
struct Tailnet: Sendable {
    struct Identity: Sendable, Equatable {
        /// Nome deste Mac na rede, sem o ponto final.
        var name: String
        /// Conta dona do Mac.
        var login: String
    }

    static let port = 8445

    var shell = Shell()
    var candidates = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]

    private func run(_ arguments: [String]) async throws -> CommandResult {
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw PanelError("O Tailscale não está instalado neste Mac.") }
        // Sem isto o binário do app abre a janela dele em vez de responder.
        guard let result = try? await shell.run(path: path, arguments, environment: ["TAILSCALE_BE_CLI": "1"], timeout: 15), !result.timedOut else { throw PanelError("O Tailscale não respondeu.") }
        return result
    }

    func identity() async throws -> Identity {
        struct Status: Decodable {
            struct Node: Decodable { var DNSName: String; var UserID: Int }
            struct User: Decodable { var LoginName: String }
            var BackendState: String
            var `Self`: Node?
            var User: [String: User]?
        }
        let result = try await run(["status", "--json", "--peers=false"])
        guard let status = try? JSONDecoder().decode(Status.self, from: result.stdout) else { throw PanelError("O Tailscale não respondeu.") }
        guard status.BackendState == "Running", let node = status.`Self` else { throw PanelError("O Tailscale está desligado. Ligue e tente de novo.") }
        let name = node.DNSName.hasSuffix(".") ? String(node.DNSName.dropLast()) : node.DNSName
        guard !name.isEmpty, let login = status.User?[String(node.UserID)]?.LoginName, !login.isEmpty else { throw PanelError("O Tailscale não disse o endereço deste Mac.") }
        return Identity(name: name.lowercased(), login: login)
    }

    private enum Publication: Equatable { case free, ours, taken, onTheInternet }

    private func publication(_ target: String) async throws -> Publication {
        struct Config: Decodable {
            struct Handler: Decodable { var Proxy: String? }
            struct Web: Decodable { var Handlers: [String: Handler]? }
            struct Port: Decodable {}
            var TCP: [String: Port]?
            var Web: [String: Web]?
            var AllowFunnel: [String: Bool]?
        }
        let result = try await run(["serve", "status", "--json"])
        guard result.ok, let config = try? JSONDecoder().decode(Config.self, from: result.stdout) else { throw PanelError("O Tailscale não disse o que já está publicado.") }
        let suffix = ":\(Self.port)"
        if config.AllowFunnel?.contains(where: { $0.key.hasSuffix(suffix) && $0.value }) == true { return .onTheInternet }
        let sites = (config.Web ?? [:]).filter { $0.key.hasSuffix(suffix) }
        guard config.TCP?[String(Self.port)] != nil || !sites.isEmpty else { return .free }
        return sites.count == 1 && sites.values.allSatisfy { $0.Handlers?.count == 1 && $0.Handlers?["/"]?.Proxy == target } ? .ours : .taken
    }

    func publish(_ local: UInt16) async throws {
        let target = "http://127.0.0.1:\(local)"
        switch try await publication(target) {
        case .ours: return
        case .taken: throw PanelError("A porta \(Self.port) do Tailscale já é de outro serviço deste Mac.")
        case .onTheInternet: throw PanelError("A porta \(Self.port) está aberta na internet pelo Funnel. Feche-a antes de ligar o painel.")
        case .free: break
        }
        _ = try await run(["serve", "--bg", "--https=\(Self.port)", target])
        guard try await publication(target) == .ours else {
            // A porta estava livre antes, então o que ficou nela é deste pedido.
            _ = try? await run(["serve", "--https=\(Self.port)", "off"])
            throw PanelError("O Tailscale não aceitou publicar o painel.")
        }
    }

    /// Só tira do ar o que é do painel.
    func unpublish(_ local: UInt16) async throws {
        guard try await publication("http://127.0.0.1:\(local)") == .ours else { return }
        guard try await run(["serve", "--https=\(Self.port)", "off"]).ok else { throw PanelError("O painel parou, mas o endereço continua no Tailscale.") }
    }
}
