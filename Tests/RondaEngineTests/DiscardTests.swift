import Darwin
import Foundation
import Testing
@testable import RondaEngine

/// Worktree com um arquivo solto de cada tipo que o git distingue.
private struct Bench {
    let box: GitSandbox
    var actions: WorktreeActions
    let odd = "nova pasta/:(glob)*\n é.txt"
    var folder: String { box.worktree }

    init() async throws {
        box = try await GitSandbox()
        for name in ["preparado.txt", "apagado.txt", "roda.sh", "dir/dentro.txt", "antigo.txt", "limpo.txt"] { try box.write(name, name + "\n") }
        try FileManager.default.createSymbolicLink(atPath: box.repo + "/atalho", withDestinationPath: "f.txt")
        try await box.commitAll("mais")
        try await box.push()
        try await box.git("merge", "-q", "main", in: box.worktree)

        let path = Tools(searchPath: ["/opt/homebrew/bin", "/usr/bin", "/bin"].filter { !FileManager.default.fileExists(atPath: $0 + "/docker") })
        actions = WorktreeActions(shell: Shell(tools: path), registries: URL(fileURLWithPath: box.root + "/dados/worktrees"))
        actions.configDirs = { [] }
        actions.patience = 5

        let manager = FileManager.default
        try box.write("f.txt", "mudou\n", in: folder)
        try box.write("preparado.txt", "preparado\n", in: folder)
        try manager.removeItem(atPath: folder + "/apagado.txt")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder + "/roda.sh")
        try manager.removeItem(atPath: folder + "/dir")
        try manager.removeItem(atPath: folder + "/atalho")
        try manager.createSymbolicLink(atPath: folder + "/atalho", withDestinationPath: "nao/existe")
        try box.write(odd, "estranho", in: folder)
        try Data([0, 255, 10, 13]).write(to: URL(fileURLWithPath: folder + "/bin.dat"))
        try box.write("pacote/src/a.txt", "a", in: folder)
        try box.write("pacote/.env", "segredo", in: folder)
        try box.write("so-src/b.txt", "b", in: folder)
        try await box.git("add", "preparado.txt", "so-src/b.txt", in: folder)
        try await box.git("mv", "antigo.txt", "renomeado.txt", in: folder)
    }

    func shown() async throws -> Worktree {
        let facts = try await box.facts()
        return Worktree(path: folder, repository: box.repo, branch: facts.branch, head: facts.head, state: .uncommitted, looseFiles: 0, ignoredFiles: [], processesInside: 0)
    }

    func work() async throws -> LooseWork { try #require(await LooseWorkReader(shell: box.shell).read(folder, base: "origin/main")) }

    func plan() async throws -> WorktreeActions.DiscardPlan {
        let work = try await work()
        return try await actions.checkDiscard(shown(), work, accepted: work.discardQuestion)
    }

    /// Caminho, modo e conteúdo de tudo na pasta, menos o git.
    func contents() throws -> [String: String] {
        var found: [String: String] = [:]
        for case let name as String in try #require(FileManager.default.enumerator(atPath: folder)) where name != ".git" { found[name] = LooseWorkReader.blob(at: folder + "/" + name) ?? "pasta" }
        return found
    }

    func status() async throws -> String { try await box.git("status", "--porcelain", "-uall", in: folder) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func read(_ name: String) -> String? { try? String(contentsOfFile: folder + "/" + name, encoding: .utf8) }
}

@Suite struct DiscardTests {
    @Test(arguments: [false, true]) func protectsIgnoredParent(link: Bool) async throws {
        let bench = try await Bench()
        try bench.box.write(".git/info/exclude", "/dir\n")
        if link { try FileManager.default.createSymbolicLink(atPath: bench.folder + "/dir", withDestinationPath: "pacote") }
        else { try bench.box.write("dir", "segredo", in: bench.folder) }
        let before = try bench.contents(), plan = try await bench.plan()
        #expect(!plan.files.contains { $0.path == "dir" })
        await #expect(throws: NothingChanged.self) { try await bench.actions.discard(plan) }
        #expect(try bench.contents() == before)
        #expect(!bench.exists(plan.item.folder))
    }

    @Test func locksBothDirectionsAndReportsUnreadableList() async throws {
        let bench = try await Bench(), plan = try await bench.plan(), folder = plan.item.folder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let history = History(directory: URL(fileURLWithPath: bench.box.root + "/dados"))
        try await history.add(HistoryEntry(title: "a", detail: "", undo: .restoreFiles(plan.item)))
        let busy = ActionError("a ação ainda está em curso")
        do {
            let fd = try acquireLock(folder + "/acao.lock", waiting: false)
            defer { releaseLock(fd) }
            try await history.closeInterrupted()
            #expect(try await history.entries().first?.state == .running)
            #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
            await #expect(throws: busy) { try await bench.actions.discard(plan) }
            await #expect(throws: busy) { try await bench.actions.putBack(plan.item) }
        }
        try await bench.actions.discard(plan)
        try await history.closeInterrupted()
        #expect(try await history.entries().first?.state == .failed)
        let list = URL(fileURLWithPath: folder + "/lista.json")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: list)) as? [[String: Any]])
        #expect(rows.allSatisfy { Set($0.keys).isSubset(of: ["kind", "path", "blob"]) })
        try Data("[".utf8).write(to: list)
        await #expect(throws: ActionError("não foi possível ler a lista. A versão descartada está em \(folder)/arquivos")) { try await bench.actions.putBack(plan.item) }
        #expect(bench.exists(folder + "/arquivos/f.txt"))
    }

    @Test func concurrentWritersKeepEveryEntry() async throws {
        let box = try await GitSandbox(), directory = URL(fileURLWithPath: box.root + "/dados")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<32 {
                group.addTask { try await History(directory: directory).add(HistoryEntry(title: "\(i)", detail: "", undo: .none)) }
            }
            try await group.waitForAll()
        }
        #expect(try await History(directory: directory).entries().count == 32)
    }

    @Test func discardLeavesTheCommitAndPuttingBackReturnsEveryFile() async throws {
        let bench = try await Bench(), before = try bench.contents(), plan = try await bench.plan()
        try "#!/bin/sh\ntouch \(bench.box.root)/hook\n".write(toFile: bench.box.repo + "/.git/hooks/post-checkout", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bench.box.repo + "/.git/hooks/post-checkout")
        try await bench.actions.discard(plan)
        #expect(try await bench.status() == "")
        #expect(!bench.exists(bench.box.root + "/hook"))
        // O ignorado fica, e só as pastas que esvaziaram saem.
        #expect(bench.read("pacote/.env") == "segredo" && !bench.exists(bench.folder + "/pacote/src"))
        #expect(!bench.exists(bench.folder + "/so-src") && !bench.exists(bench.folder + "/nova pasta"))
        let mode = try FileManager.default.attributesOfItem(atPath: plan.item.folder + "/arquivos")[.posixPermissions] as? Int
        #expect(mode == 0o700)

        try await bench.actions.putBack(plan.item)
        #expect(try bench.contents() == before)
        #expect(!bench.exists(plan.item.folder))
        #expect(try await bench.work().files.map(\.path) == plan.files.map(\.path))
    }

    /// O app pode cair em qualquer ponto. Aqui só parte dos arquivos saiu, e o git nem chegou a rodar.
    @Test func putsBackAfterStoppingInTheMiddle() async throws {
        let bench = try await Bench(), before = try bench.contents(), plan = try await bench.plan()
        try FileManager.default.createDirectory(atPath: plan.item.folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: plan.files.map { file in
            var row = ["path": file.path, "kind": file.kind.rawValue]
            row["blob"] = file.blob
            return row
        }).write(to: URL(fileURLWithPath: plan.item.folder + "/lista.json"))
        for name in ["f.txt", bench.odd] { try WorktreeActions.move(bench.folder + "/" + name, to: plan.item.folder + "/arquivos/" + name) }
        try await bench.actions.putBack(plan.item)
        #expect(try bench.contents() == before)
        await #expect(throws: ActionError("a cópia não está mais guardada")) { try await bench.actions.putBack(plan.item) }
    }

    @Test func gitFailureLeavesEverythingAsItWas() async throws {
        let bench = try await Bench(), before = try bench.contents(), status = try await bench.status(), plan = try await bench.plan()
        let lock = try await bench.box.git("rev-parse", "--absolute-git-dir", in: bench.folder) + "/index.lock"
        try "".write(toFile: lock, atomically: true, encoding: .utf8)
        await #expect(throws: NothingChanged.self) { try await bench.actions.discard(plan) }
        try FileManager.default.removeItem(atPath: lock)
        #expect(try bench.contents() == before)
        #expect(try await bench.status() == status)
        #expect(!bench.exists(plan.item.folder))
    }

    /// Um `git` de mentira grava no arquivo logo antes de o de verdade voltar os rastreados.
    /// Com CRLF, o git diz que o arquivo está igual ao commit, e mesmo assim ele é de quem gravou.
    @Test(arguments: ["f.txt", "apagado.txt"], [false, true]) func writeInTheMiddleOfTheDiscardIsNotOverwritten(name: String, crlf: Bool) async throws {
        let bench = try await Bench(), bin = bench.box.root + "/bin"
        if crlf {
            try bench.box.write(".gitattributes", "*.txt text eol=lf\n", in: bench.folder)
            try await bench.box.git("add", ".gitattributes", in: bench.folder)
            try await bench.box.git("commit", "-qm", "fim de linha", "--", ".gitattributes", in: bench.folder)
        }
        let committed = try await bench.box.git("show", "HEAD:" + name, in: bench.folder).trimmingCharacters(in: .newlines)
        let late = crlf ? committed + "\r\n" : "outro\n", before = try bench.contents(), plan = try await bench.plan()
        let git = try #require(bench.actions.shell.tools.path(.git))
        try Data(late.utf8).write(to: URL(fileURLWithPath: bench.box.root + "/tarde"))
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try "#!/bin/bash\ncase \"$*\" in *' restore '*) /bin/cp '\(bench.box.root)/tarde' '\(bench.folder)/\(name)';; esac\nexec '\(git)' \"$@\"\n".write(toFile: bin + "/git", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/git")
        var actions = WorktreeActions(shell: Shell(tools: Tools(searchPath: [bin])), registries: URL(fileURLWithPath: bench.box.root + "/dados/worktrees"))
        actions.configDirs = { [] }
        let place = URL(fileURLWithPath: bench.folder + "/" + name)
        if name == "apagado.txt" {
            // Não havia versão dele para guardar: o resto volta e a gravação fica.
            await #expect(throws: NothingChanged(message: "um arquivo foi gravado durante o descarte. Tudo voltou, mas fora da área de preparo do git")) { try await actions.discard(plan) }
            #expect(try Data(contentsOf: place) == Data(late.utf8))
            try FileManager.default.removeItem(at: place)
        } else {
            await #expect(throws: ActionError("um arquivo foi gravado durante o descarte. Parte deles está guardada, use Restaurar no histórico")) { try await actions.discard(plan) }
            await #expect(throws: ActionError.self) { try await bench.actions.putBack(plan.item) }
            #expect(try Data(contentsOf: place) == Data(late.utf8))
            #expect(try String(contentsOfFile: plan.item.folder + "/arquivos/f.txt", encoding: .utf8) == "mudou\n")
            // Tirar a versão nova traz a guardada.
            try FileManager.default.removeItem(at: place)
            try await bench.actions.putBack(plan.item)
        }
        #expect(try bench.contents() == before)
    }

    @Test func fileOutOfGitButStillInTheFolderSaysWhy() async throws {
        let bench = try await Bench()
        try await bench.box.git("rm", "-q", "--cached", "limpo.txt", in: bench.folder)
        let exclude = try await bench.box.git("rev-parse", "--path-format=absolute", "--git-path", "info/exclude", in: bench.folder)
        try FileManager.default.createDirectory(atPath: (exclude as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "limpo.txt\n".write(toFile: exclude, atomically: true, encoding: .utf8)
        let before = try bench.contents(), plan = try await bench.plan()
        await #expect(throws: NothingChanged(message: "limpo.txt está na pasta, mas o git o dá como apagado. Resolva no terminal")) { try await bench.actions.discard(plan) }
        #expect(try bench.contents() == before)
    }

    @Test func changeAfterTheCheckStopsTheDiscard() async throws {
        let bench = try await Bench(), plan = try await bench.plan()
        try bench.box.write("f.txt", "mais novo\n", in: bench.folder)
        try bench.box.write("apagado.txt", "voltou\n", in: bench.folder)
        await #expect(throws: NothingChanged.self) { try await bench.actions.discard(plan) }
        #expect(bench.read("f.txt") == "mais novo\n" && bench.read("apagado.txt") == "voltou\n" && bench.read("so-src/b.txt") == "b")
    }

    /// O que o usuário fez depois do descarte vale mais do que a cópia, e nenhuma das duas versões some.
    @Test func workDoneAfterTheDiscardIsKept() async throws {
        let bench = try await Bench(), plan = try await bench.plan()
        try await bench.actions.discard(plan)
        try bench.box.write("f.txt", "outra coisa\n", in: bench.folder)
        try bench.box.write("bin.dat", "texto", in: bench.folder)
        await #expect(throws: ActionError("bin.dat, f.txt mudou depois e ficou como está. A versão descartada está em \(plan.item.folder)/arquivos")) { try await bench.actions.putBack(plan.item) }
        #expect(bench.read("f.txt") == "outra coisa\n" && bench.read("bin.dat") == "texto")
        #expect(bench.read("preparado.txt") == "preparado\n" && bench.read("so-src/b.txt") == "b" && !bench.exists(bench.folder + "/apagado.txt"))
        #expect(try String(contentsOfFile: plan.item.folder + "/arquivos/f.txt", encoding: .utf8) == "mudou\n")

        // Resolvido o conflito, a mesma volta termina.
        try await bench.box.git("checkout", "-q", "--", "f.txt", in: bench.folder)
        try FileManager.default.removeItem(atPath: bench.folder + "/bin.dat")
        try await bench.actions.putBack(plan.item)
        #expect(bench.read("f.txt") == "mudou\n" && !bench.exists(plan.item.folder))
    }

    /// Commit novo no mesmo arquivo não é desfeito pela volta.
    @Test func newCommitInTheSameFileIsKept() async throws {
        let bench = try await Bench(), plan = try await bench.plan()
        try await bench.actions.discard(plan)
        try bench.box.write("f.txt", "commitado\n", in: bench.folder)
        try await bench.box.commitAll("depois", in: bench.folder)
        await #expect(throws: ActionError.self) { try await bench.actions.putBack(plan.item) }
        #expect(bench.read("f.txt") == "commitado\n" && bench.read("roda.sh") == "roda.sh\n")
        try await bench.box.git("checkout", "-q", "-b", "nova", in: bench.folder)
        await #expect(throws: ActionError("a worktree está em outra branch agora. A versão descartada está em \(plan.item.folder)/arquivos")) { try await bench.actions.putBack(plan.item) }
    }

    @Test func refusesWhatIsNotWhatTheUserSaw() async throws {
        let bench = try await Bench(), shown = try await bench.shown(), work = try await bench.work(), question = work.discardQuestion
        await #expect(throws: ActionError(question, needsConfirmation: true)) { try await bench.actions.checkDiscard(shown, work, accepted: nil) }

        try bench.box.write("f.txt", "de novo\n", in: bench.folder)
        await #expect(throws: ActionError("os arquivos mudaram, confira a lista de novo")) { try await bench.actions.checkDiscard(shown, work, accepted: question) }
        try bench.box.write("preparado.txt", "terceira\n", in: bench.folder)
        let mixed = try await bench.work()
        await #expect(throws: ActionError("preparado.txt tem uma versão preparada diferente do arquivo. Resolva no terminal")) {
            try await bench.actions.checkDiscard(shown, mixed, accepted: mixed.discardQuestion)
        }
        try await bench.box.git("commit", "-q", "-am", "andou", in: bench.folder)
        await #expect(throws: ActionError("a branch mudou, confira de novo")) { try await bench.actions.checkDiscard(shown, mixed, accepted: mixed.discardQuestion) }
    }

    @Test func refusesNamesTheDiskCannotTellApart() async throws {
        let bench = try await Bench()
        try await bench.box.git("mv", "limpo.txt", "Limpo.txt", in: bench.folder)
        let work = try await bench.work()
        await #expect(throws: ActionError("há nomes que só diferem em maiúsculas. Resolva no terminal")) {
            try await bench.actions.checkDiscard(bench.shown(), work, accepted: work.discardQuestion)
        }
    }

    @Test func fileAndFolderThatTradedPlacesGoAndComeBack() async throws {
        let bench = try await Bench(), manager = FileManager.default
        for name in ["limpo.txt", "atalho"] {
            try manager.removeItem(atPath: bench.folder + "/" + name)
            try bench.box.write(name + "/dentro.txt", "novo", in: bench.folder)
        }
        try bench.box.write("dir", "agora é arquivo", in: bench.folder)
        let before = try bench.contents(), plan = try await bench.plan()
        try await bench.actions.discard(plan)
        #expect(try await bench.status() == "" && bench.read("limpo.txt") == "limpo.txt\n" && bench.read("dir/dentro.txt") == "dir/dentro.txt\n")
        try await bench.actions.putBack(plan.item)
        #expect(try bench.contents() == before)
    }

    @Test func refusesWithSomeoneInside() async throws {
        let bench = try await Bench(), work = try await bench.work(), shown = try await bench.shown()
        var actions = bench.actions
        actions.patience = 0
        // Fora da árvore dos testes, como estaria um processo de outro programa.
        _ = try await bench.box.shell.run(path: "/bin/sh", ["-c", "(exec /bin/sleep 20) >/dev/null 2>&1 &"], cwd: bench.folder)
        // Antes de virar `sleep` ele é um shell parado, que não conta como uso.
        try await Task.sleep(for: .milliseconds(500))
        await #expect(throws: ActionError("há processo aberto nela: sleep")) { try await actions.checkDiscard(shown, work, accepted: work.discardQuestion) }
    }

    /// Pelo caminho do app: pergunta, registro e volta pelo histórico.
    @Test func goesThroughTheHistory() async throws {
        let bench = try await Bench(), before = try bench.contents(), work = try await bench.work(), shown = try await bench.shown()
        let history = History(directory: URL(fileURLWithPath: bench.box.root + "/dados"))
        let actions = Actions(shell: bench.actions.shell, history: history, worktrees: bench.actions)
        let entry = try await actions.perform(.files(shown, work), accepted: work.discardQuestion) { _ in }
        #expect(entry.state == .done && entry.detail == "\(work.files.count) arquivos descartados · cópia guardada" && entry.undo.label == "Restaurar")
        #expect(try await history.entries().map(\.id) == [entry.id])
        #expect(try await actions.undo(entry) == "\(work.files.count) arquivos de volta")
        #expect(try bench.contents() == before)
    }

    @Test(arguments: [false, true]) func pruningUsesTrashAndKeepsCopyOnFailure(fails: Bool) async throws {
        let box = try await GitSandbox(), root = URL(fileURLWithPath: box.root)
        let copy = root.appendingPathComponent("descartes/x"), bin = root.appendingPathComponent("lixeira")
        let history = History(directory: root) { url in
            if fails { throw POSIXError(.EIO) }
            try FileManager.default.moveItem(at: url, to: bin)
        }
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let old = HistoryEntry(title: "a", detail: "", undo: .restoreFiles(.init(repository: "/r", path: "/w", head: "abc", count: 1, folder: copy.path)))
        let entries = (0..<199).map { _ in HistoryEntry(title: "b", detail: "", undo: .none) } + [old]
        try JSONEncoder().encode(entries).write(to: root.appendingPathComponent("historico.json"))
        try await history.add(HistoryEntry(title: "b", detail: "", undo: .none))
        #expect(FileManager.default.fileExists(atPath: copy.path) == fails)
        #expect(FileManager.default.fileExists(atPath: bin.path) == !fails)
        #expect(try await history.entries().count == 200)
    }
}
