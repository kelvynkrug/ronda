import Foundation

enum PathMatch {
    /// Caminho como o kernel o conhece, com a caixa gravada no disco, para casar com o diretório dos processos.
    static func canonical(_ path: String) -> String {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return path }
        defer { close(descriptor) }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return path }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func contains(_ parent: String, _ path: String) -> Bool { path == parent || path.hasPrefix(parent + "/") }
}
