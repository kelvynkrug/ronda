import CryptoKit
import Foundation

/// Arquivo que só existe na pasta da worktree, sem commit.
public struct LooseFile: Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case changed, new, deleted }

    public var id: String { path }
    public var path: String
    public var kind: Kind
    /// `nil` em binário.
    public var added: Int?
    public var removed: Int?
    /// Igual, conteúdo e modo, ao que está na branch padrão remota.
    public var isInMain = false
    /// Modo e conteúdo de agora, como o git os identificaria. `nil` quando foi apagado.
    var blob: String?
    /// O git já o conhece, no último commit ou no índice.
    var isTracked = true
    /// O que está preparado no índice é diferente do arquivo, e essa versão não existe em outro lugar.
    var isHalfStaged = false
}

/// O que está solto numa worktree e onde mais aquilo existe. Só compara conteúdo: não julga se vale guardar.
public struct LooseWork: Sendable, Equatable {
    /// Outra pasta do mesmo repositório.
    public struct Sibling: Sendable, Equatable {
        /// `nil` na pasta principal.
        public var name: String?
        public var path: String
    }

    /// A pasta que tem a maior parte disto igual.
    public struct Twin: Sendable, Equatable {
        public var name: String?
        /// Quantos dos que não estão na main ela também tem.
        public var count: Int
        /// Quantos desses estão em commit lá. O resto também está solto e some se ela for limpa.
        public var committed: Int
    }

    public var files: [LooseFile]
    public var base: String?
    /// Títulos dos commits que ainda não estão na branch padrão remota, do mais novo para o mais antigo.
    public var commits: [String] = []
    public var twin: Twin?
    /// Com quem foi comparado, para a ação refazer a mesma leitura.
    var siblings: [Sibling] = []

    public var added: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    public var removed: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }
    public var inMain: Int { files.count(where: \.isInMain) }
    /// Sem cópia igual na main nem na outra pasta.
    public var onlyHere: Int { files.count { $0.kind != .deleted && !$0.isInMain } - (twin?.count ?? 0) }

    /// Pergunta do descarte. Muda quando muda o que se perde, e aí o usuário confirma de novo.
    var discardQuestion: String {
        let total = Format.count(files.count, "arquivo", "arquivos")
        var parts = ["Descartar o que está sem commit em \(total)?"]
        let onlyHere = self.onlyHere
        if onlyHere > 0 { parts.append(onlyHere == files.count(where: { $0.kind != .deleted }) ? "Nada disto está em outro lugar." : "\(onlyHere) só \(onlyHere == 1 ? "existe" : "existem") aqui.") }
        return (parts + ["Uma cópia fica no Histórico."]).joined(separator: " ")
    }
}

struct LooseWorkReader: Sendable {
    let shell: Shell

    /// `nil` quando alguma leitura falha: uma lista incompleta pareceria trabalho a menos.
    func read(_ path: String, base: String?, siblings: [LooseWork.Sibling] = []) async -> LooseWork? {
        async let status = status(path)
        async let numbers = shell.git(["diff", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", "HEAD"], in: path, timeout: 30)
        guard var files = await status, let numbers = try? await numbers, numbers.ok else { return nil }
        let lines = Self.parseNumbers(numbers.stdout)
        for index in files.indices {
            if let count = lines[files[index].path] { (files[index].added, files[index].removed) = count }
            guard files[index].kind != .deleted else { continue }
            guard let (mode, content) = Self.content(path + "/" + files[index].path) else { return nil }
            files[index].blob = Self.blob(mode, content)
            if files[index].kind == .new, !content.contains(0) { files[index].added = content.count(where: { $0 == 0x0A }) + (content.isEmpty || content.last == 0x0A ? 0 : 1) }
        }
        var commits: [String] = []
        if let base {
            guard let main = await tree(base, in: path), let log = try? await shell.git(["log", "--format=%s", "HEAD", "^" + base, "--"], in: path), log.ok else { return nil }
            for index in files.indices { files[index].isInMain = files[index].blob == main[files[index].path] }
            commits = log.text.split(whereSeparator: \.isNewline).map(String.init)
        }
        return LooseWork(files: files, base: base, commits: commits, twin: await twin(of: files, among: siblings), siblings: siblings)
    }

    /// Lista de agora, sem ler conteúdo. `nil` se a leitura falhar ou tiver algo que não dá para tratar com segurança.
    func status(_ path: String) async -> [LooseFile]? {
        guard let status = try? await shell.git(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames"], in: path, timeout: 30), status.ok else { return nil }
        return Self.parse(status.stdout)
    }

    /// Modo, conteúdo e caminho de cada arquivo de um commit.
    func tree(_ ref: String, in path: String) async -> [String: String]? {
        guard let list = try? await shell.git(["ls-tree", "-r", "-z", "--full-tree", ref], in: path, timeout: 30), list.ok else { return nil }
        return Dictionary(list.stdout.split(separator: 0).compactMap { line in
            guard let tab = line.firstIndex(of: 0x09) else { return nil }
            let fields = String(decoding: line[..<tab], as: UTF8.self).split(separator: " ")
            return fields.count == 3 ? (String(decoding: line[(tab + 1)...], as: UTF8.self), "\(fields[0]) \(fields[2])") : nil
        }, uniquingKeysWith: { $1 })
    }

    /// Arquivo apagado não conta: uma pasta que nunca o teve pareceria igual.
    private func twin(of files: [LooseFile], among siblings: [LooseWork.Sibling]) async -> LooseWork.Twin? {
        let rest = files.filter { !$0.isInMain && $0.kind != .deleted }
        let best = siblings.lazy.map { sibling in (sibling, rest.filter { Self.blob(at: sibling.path + "/" + $0.path) == $0.blob }) }
            .filter { !$0.1.isEmpty }.max { $0.1.count < $1.1.count }
        guard let (sibling, shared) = best else { return nil }
        // Sem conseguir ler o commit de lá, vale o lado seguro: tudo solto.
        let commit = await tree("HEAD", in: sibling.path) ?? [:]
        return LooseWork.Twin(name: sibling.name, count: shared.count, committed: shared.count { commit[$0.path] == $0.blob })
    }

    /// `nil` para o que esta leitura não sabe tratar com segurança: conflito, outro repositório dentro ou nome fora de UTF-8.
    static func parse(_ status: Data) -> [LooseFile]? {
        var files: [String: LooseFile] = [:]
        for field in status.split(separator: 0) {
            guard field.count > 3, field[field.startIndex + 2] == 32, let code = String(data: field.prefix(2), encoding: .ascii), let path = String(data: field.dropFirst(3), encoding: .utf8) else { return nil }
            let isUntracked = code == "??"
            guard !path.hasSuffix("/"), !code.contains("U"), code != "AA", code != "DD" else { return nil }
            // Retirado do índice com o arquivo no lugar: o git o lista duas vezes.
            if files[path] != nil {
                files[path]?.kind = .changed
                files[path]?.isHalfStaged = true
                continue
            }
            let kind: LooseFile.Kind = code.contains("D") ? .deleted : isUntracked || code.contains("A") ? .new : .changed
            files[path] = LooseFile(path: path, kind: kind, isTracked: !isUntracked, isHalfStaged: !isUntracked && !code.contains(" "))
        }
        return files.values.sorted { $0.path < $1.path }
    }

    static func parseNumbers(_ data: Data) -> [String: (Int?, Int?)] {
        Dictionary(data.split(separator: 0).compactMap { field in
            let parts = String(decoding: field, as: UTF8.self).split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            return parts.count == 3 ? (String(parts[2]), (Int(parts[0]), Int(parts[1]))) : nil
        }, uniquingKeysWith: { $1 })
    }

    /// O que o git guardaria: modo e texto do arquivo ou, num link simbólico, para onde ele aponta.
    static func content(_ path: String) -> (mode: String, data: Data)? {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: path) else { return nil }
        switch attributes[.type] as? FileAttributeType {
        case .typeSymbolicLink: return (try? manager.destinationOfSymbolicLink(atPath: path)).map { ("120000", Data($0.utf8)) }
        case .typeRegular:
            let isExecutable = (attributes[.posixPermissions] as? NSNumber).map { $0.intValue & 0o100 != 0 } ?? false
            return (try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)).map { (isExecutable ? "100755" : "100644", $0) }
        default: return nil
        }
    }

    static func blob(at path: String) -> String? { content(path).map { blob($0.mode, $0.data) } }

    /// Sem os filtros do git, como fim de linha e LFS. Com eles o resultado é "diferente", que é o lado seguro.
    static func blob(_ mode: String, _ content: Data) -> String {
        var sum = Insecure.SHA1()
        sum.update(data: Data("blob \(content.count)\0".utf8))
        sum.update(data: content)
        return mode + " " + sum.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
