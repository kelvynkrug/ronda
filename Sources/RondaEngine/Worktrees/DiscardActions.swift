import Darwin
import Foundation

/// O necessário para trazer de volta os arquivos descartados.
public struct DiscardedWork: Codable, Sendable, Equatable {
    public var repository: String
    public var path: String
    /// `nil` sem branch.
    public var branch: String?
    public var head: String
    public var count: Int
    /// Pasta da Ronda com os arquivos e a lista deles.
    public var folder: String

    fileprivate var files: String { folder + "/arquivos" }
    fileprivate var list: URL { URL(fileURLWithPath: folder + "/lista.json") }
}

private struct SavedFile: Codable {
    let path: String
    let kind: LooseFile.Kind
    let blob: String?
    /// Outro programa gravou neste lugar durante o descarte. O git pode dizer que está igual ao commit, como quando só muda o fim de linha.
    var isTaken: Bool?

    static func save(_ files: [LooseFile], taken: (String) -> Bool = { _ in false }, to list: URL) throws {
        try JSONEncoder().encode(files.map { SavedFile(path: $0.path, kind: $0.kind, blob: $0.blob, isTaken: taken($0.path) ? true : nil) }).write(to: list, options: .atomic)
    }
}

extension WorktreeActions {
    struct DiscardPlan: Sendable {
        var item: DiscardedWork
        var files: [LooseFile]
    }

    private var reader: LooseWorkReader { LooseWorkReader(shell: shell) }

    /// Lê tudo de novo e recusa o que não for exatamente o que estava na folha.
    func checkDiscard(_ shown: Worktree, _ work: LooseWork, accepted: String?) async throws -> DiscardPlan {
        try await ensureNobodyInside(shown.path)
        let facts = WorktreeFactsReader(shell: shell)
        guard let head = shown.head, let current = await facts.currentHead(shown.path), let directory = await facts.gitDirectory(of: shown.path) else { throw ActionError("não foi possível ler o git") }
        guard current == .init(commit: head, branch: shown.branch) else { throw ActionError("a branch mudou, confira de novo") }
        if let operation = WorktreeFactsReader.operationInProgress(directory) { throw ActionError("há um \(operation) no meio. Termine ou cancele no terminal") }
        guard let fresh = await reader.read(shown.path, base: work.base, siblings: work.siblings) else { throw ActionError("não foi possível ler todos os arquivos") }
        guard !fresh.files.isEmpty else { throw ActionError("não há mais nada para descartar") }
        guard Self.isSame(fresh.files, work.files) else { throw ActionError("os arquivos mudaram, confira a lista de novo") }
        if let file = fresh.files.first(where: \.isHalfStaged) { throw ActionError("\(file.path) tem uma versão preparada diferente do arquivo. Resolva no terminal") }
        // O disco não distingue os dois, então voltar um apagaria o outro.
        guard Set(fresh.files.map { $0.path.precomposedStringWithCanonicalMapping.lowercased() }).count == fresh.files.count else {
            throw ActionError("há nomes que só diferem em maiúsculas. Resolva no terminal")
        }
        guard fresh.discardQuestion == accepted else { throw ActionError(fresh.discardQuestion, needsConfirmation: true) }
        let folder = discards.appendingPathComponent(UUID().uuidString).path
        return DiscardPlan(item: DiscardedWork(repository: shown.repository, path: shown.path, branch: shown.branch, head: head, count: fresh.files.count, folder: folder), files: fresh.files)
    }

    private static func isSame(_ a: [LooseFile], _ b: [LooseFile]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.path == $1.path && $0.kind == $1.kind && $0.blob == $1.blob && $0.isTracked == $1.isTracked }
    }

    /// Os arquivos são movidos, e não copiados: entre copiar e apagar, uma gravação de outro programa se perderia.
    func discard(_ plan: DiscardPlan) async throws {
        let manager = FileManager.default, item = plan.item, tracked = plan.files.filter(\.isTracked).map(\.path)
        do { try manager.createDirectory(atPath: item.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { throw NothingChanged(message: "não foi possível guardar a cópia") }
        let fd = try acquireLock(item.folder + "/acao.lock", waiting: false)
        defer { releaseLock(fd) }
        let names = URL(fileURLWithPath: item.folder + "/caminhos")
        do {
            // O restore pode apagar um arquivo ignorado que tomou o lugar de uma pasta.
            let moving = Set(plan.files.filter { $0.kind != .deleted }.map(\.path))
            for path in tracked {
                var relative = ""
                for part in path.split(separator: "/").dropLast() {
                    relative += (relative.isEmpty ? "" : "/") + part
                    let parent = item.path + "/" + relative
                    var info = stat()
                    if lstat(parent, &info) != 0 {
                        if errno == ENOENT { break }
                        throw NothingChanged(message: "não foi possível conferir \(parent)")
                    }
                    if info.st_mode & S_IFMT != S_IFDIR {
                        guard moving.contains(relative) else {
                            throw NothingChanged(message: "\(parent) está no lugar de uma pasta. Resolva no terminal")
                        }
                        break
                    }
                }
            }
            try manager.createDirectory(atPath: item.files, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try SavedFile.save(plan.files, to: item.list)
            try Data(tracked.flatMap { Array($0.utf8) + [0] }).write(to: names)
        } catch {
            try? manager.removeItem(atPath: item.folder)
            if let refusal = error as? NothingChanged { throw refusal }
            throw NothingChanged(message: "não foi possível guardar a cópia")
        }
        var lostStaging = false
        do {
            for file in plan.files where file.kind != .deleted { try Self.move(item.path + "/" + file.path, to: item.files + "/" + file.path) }
            // Uma pasta nova pode estar no lugar de um arquivo, e só vazia ela dá lugar a ele.
            removeEmptyFolders(plan.files.map(\.path), in: item.path)
            // O que foi movido é o que o usuário viu, e nada reapareceu no lugar.
            for file in plan.files where LooseWorkReader.blob(at: item.files + "/" + file.path) != file.blob || Self.exists(item.path + "/" + file.path) {
                throw ActionError(file.kind == .deleted ? "\(file.path) está na pasta, mas o git o dá como apagado. Resolva no terminal" : "os arquivos mudaram agora há pouco, confira de novo")
            }
            if !tracked.isEmpty {
                let index = try? await shell.git([
                    "-c", "core.hooksPath=/dev/null", "--literal-pathspecs", "restore", "--source=HEAD", "--staged",
                    "--pathspec-from-file=" + names.path, "--pathspec-file-nul",
                ], in: item.path, timeout: 300)
                guard let index, index.ok else {
                    throw ActionError(index?.errorText.contains("sparse") == true ? "há arquivos fora do sparse checkout. Resolva no terminal" : "o git não conseguiu voltar os arquivos")
                }
                lostStaging = true
                // Sem `-f`, e não com `restore --worktree`: o que outro programa gravar neste meio-tempo não é sobrescrito.
                let committed = Data(plan.files.filter { $0.isTracked && $0.kind != .new }.flatMap { Array($0.path.utf8) + [0] })
                let written = try? await shell.git(["-c", "core.hooksPath=/dev/null", "checkout-index", "-u", "-z", "--stdin"], in: item.path, timeout: 300, input: committed)
                guard let written, written.ok else {
                    let refused = written?.errorText ?? ""
                    guard refused.contains("already exists") else { throw ActionError("o git não conseguiu voltar os arquivos") }
                    try SavedFile.save(plan.files, taken: { refused.contains($0 + " already exists") }, to: item.list)
                    throw ActionError("um arquivo foi gravado durante o descarte")
                }
            }
        } catch {
            let message = (error as? ActionError)?.message ?? "não foi possível mover os arquivos"
            do { try await restoreLocked(item) } catch { throw ActionError(message + ". Parte deles está guardada, use Restaurar no histórico") }
            throw NothingChanged(message: message + (lostStaging ? ". Tudo voltou, mas fora da área de preparo do git" : ""))
        }
    }

    /// `rmdir` só leva pasta vazia. Uma com arquivo ignorado dentro fica.
    private func removeEmptyFolders(_ files: [String], in root: String) {
        var folders: Set<String> = []
        for file in files {
            var folder = (file as NSString).deletingLastPathComponent
            while !folder.isEmpty, folders.insert(folder).inserted { folder = (folder as NSString).deletingLastPathComponent }
        }
        for folder in folders.sorted(by: { $0.count > $1.count }) { rmdir(root + "/" + folder) }
    }

    /// Pode ser repetido: cada arquivo que já voltou, ou que nem chegou a sair, fica como está. Tudo volta sem preparo no índice.
    /// O que foi editado depois do descarte também fica, e a versão guardada continua guardada.
    func putBack(_ item: DiscardedWork) async throws {
        guard Self.exists(item.folder) else { throw ActionError("a cópia não está mais guardada") }
        let fd = try acquireLock(item.folder + "/acao.lock", waiting: false)
        defer { releaseLock(fd) }
        try await restoreLocked(item)
    }

    private func restoreLocked(_ item: DiscardedWork) async throws {
        func refusal(_ message: String) -> ActionError { ActionError(message + ". A versão descartada está em \(item.files)") }
        guard let files = try? JSONDecoder().decode([SavedFile].self, from: Data(contentsOf: item.list)) else { throw refusal("não foi possível ler a lista") }
        guard FileManager.default.fileExists(atPath: item.path) else { throw refusal("a pasta não está no lugar. Se a worktree foi apagada, restaure ela primeiro") }
        guard let head = await WorktreeFactsReader(shell: shell).currentHead(item.path) else { throw refusal("não foi possível ler o git") }
        guard head.branch == item.branch else { throw refusal("a worktree está em outra branch agora") }
        guard let dirty = await reader.status(item.path), let before = await reader.tree(item.head, in: item.path), let now = await reader.tree("HEAD", in: item.path) else { throw refusal("não foi possível ler o git") }
        let edited = Set(dirty.map(\.path))

        // Igual ao commit de quando foi descartado: tirar não perde nada.
        func isUntouched(_ file: SavedFile) -> Bool { file.isTaken != true && !edited.contains(file.path) && before[file.path] == now[file.path] }
        // Primeiro os apagados: a pasta de um deles pode ter dado lugar a um arquivo.
        let deleted = files.filter { $0.kind == .deleted }
        for file in deleted where Self.exists(item.path + "/" + file.path) && isUntouched(file) { unlink(item.path + "/" + file.path) }
        removeEmptyFolders(deleted.map(\.path), in: item.path)

        var kept: [String] = []
        for file in files where file.kind != .deleted {
            let place = item.path + "/" + file.path, copy = item.files + "/" + file.path, isThere = Self.exists(place)
            guard Self.exists(copy) else { continue }
            guard !isThere || file.kind == .changed && isUntouched(file) || LooseWorkReader.blob(at: place) == file.blob else {
                kept.append(file.path)
                continue
            }
            do { try Self.move(copy, to: place, replacing: isThere) } catch { throw refusal("não foi possível devolver \(file.path)") }
        }
        guard kept.isEmpty else {
            let names = kept.prefix(2).joined(separator: ", ") + (kept.count > 2 ? " e mais \(kept.count - 2)" : "")
            throw ActionError("\(names) mudou depois e ficou como está. A versão descartada está em \(item.files)")
        }
        try? FileManager.default.removeItem(atPath: item.folder)
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Mantém bytes, modo e link simbólico. Sem `replacing`, recusa um destino ocupado.
    static func move(_ from: String, to: String, replacing: Bool = false) throws {
        let manager = FileManager.default, flags = replacing ? 0 : UInt32(RENAME_EXCL)
        try manager.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if renamex_np(from, to, flags) == 0 { return }
        guard errno == EXDEV else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // Em outro disco não há como mover de uma vez: copia ao lado do destino e só então troca.
        let near = to + ".ronda-" + UUID().uuidString
        do {
            try manager.copyItem(atPath: from, toPath: near)
            guard renamex_np(near, to, flags) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(near)
            throw error
        }
        unlink(from)
    }
}
