import CryptoKit
import Foundation

/// O iPhone que pode usar o painel. Um por vez: parear outro desliga o anterior.
struct Pairing {
    struct Device: Codable, Equatable {
        /// Do segredo só fica o resumo. Quem ler o arquivo não consegue se passar pelo iPhone.
        var digest: String
        var pairedAt: Date
    }

    struct Code: Equatable {
        var text: String
        var expiresAt: Date
        var attemptsLeft = 5
    }

    enum Refusal: Error { case wrong, expired }

    static let codeLife: TimeInterval = 120
    /// Sem I, O, 0 e 1, que se confundem na leitura.
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    private let file: URL
    private(set) var device: Device?
    private(set) var code: Code?

    init(directory: URL) {
        file = directory.appendingPathComponent("iphone.json")
        device = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Device.self, from: $0) }
    }

    mutating func offerCode(at now: Date = Date()) {
        code = Code(text: String((0..<8).map { _ in Self.alphabet.randomElement()! }), expiresAt: now + Self.codeLife)
    }

    mutating func withdrawCode() { code = nil }

    /// Devolve o segredo do iPhone, que só existe nesta resposta.
    mutating func pair(_ typed: String, at now: Date = Date()) throws -> String {
        guard var offered = code, now < offered.expiresAt else {
            code = nil
            throw Refusal.expired
        }
        let typed = typed.uppercased().filter { $0.isLetter || $0.isNumber }
        guard Self.digest(typed) == Self.digest(offered.text) else {
            offered.attemptsLeft -= 1
            code = offered.attemptsLeft > 0 ? offered : nil
            throw code == nil ? Refusal.expired : .wrong
        }
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
        try save(Device(digest: Self.digest(secret), pairedAt: now))
        code = nil
        return secret
    }

    func accepts(_ secret: String) -> Bool { device.map { $0.digest == Self.digest(secret) } ?? false }

    mutating func unpair() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        device = nil
        code = nil
    }

    #if DEBUG
    mutating func useSample(pairedAt: Date) { device = Device(digest: "", pairedAt: pairedAt) }
    #endif

    private mutating func save(_ device: Device) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = file.appendingPathExtension("novo")
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: try JSONEncoder().encode(device), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        self.device = device
    }

    private static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
}
