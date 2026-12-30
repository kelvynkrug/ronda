import Foundation
import Testing
@testable import RondaEngine

@Suite struct LooseWorkTests {
    @Test func hashIsTheOneGitUses() async throws {
        let box = try await GitSandbox()
        #expect(LooseWorkReader.blob("100644", Data("a\nb\nc\n".utf8)) == "100644 " + (try await box.git("rev-parse", "HEAD:f.txt")))
    }

    @Test func listsEveryFileWithItsKindAndLines() async throws {
        let box = try await GitSandbox(), odd = "pasta/com espaço\te\nquebra é.txt"
        try box.write("g.txt", "x\n")
        try await box.commitAll("g")
        try await box.git("merge", "-q", "main", in: box.worktree)
        try box.write("f.txt", "a\nB\nc\nd\n", in: box.worktree)
        try FileManager.default.removeItem(atPath: box.worktree + "/g.txt")
        try box.write(odd, "1\n2", in: box.worktree)
        try box.write("pasta/node_modules/lixo.js", "x", in: box.worktree)
        try box.write("no-indice.txt", "1\n", in: box.worktree)
        try await box.git("add", "no-indice.txt", in: box.worktree)
        try FileManager.default.createSymbolicLink(atPath: box.worktree + "/atalho", withDestinationPath: "nao/existe")
        try Data([0, 1, 10]).write(to: URL(fileURLWithPath: box.worktree + "/bin.dat"))

        let work = try #require(await LooseWorkReader(shell: box.shell).read(box.worktree, base: "origin/main", siblings: []))
        let found = Dictionary(uniqueKeysWithValues: work.files.map { ($0.path, $0) })
        #expect(Set(found.keys) == ["f.txt", "g.txt", odd, "no-indice.txt", "atalho", "bin.dat"])
        #expect(found["f.txt"]?.kind == .changed && found["f.txt"]?.added == 2 && found["f.txt"]?.removed == 1)
        #expect(found["g.txt"]?.kind == .deleted && found["g.txt"]?.blob == nil)
        #expect(found[odd]?.kind == .new && found[odd]?.added == 2 && found["no-indice.txt"]?.added == 1)
        #expect(found["bin.dat"]?.added == nil && found["atalho"]?.blob == LooseWorkReader.blob("120000", Data("nao/existe".utf8)))
        // O `g.txt` ainda não foi enviado, então apagá-lo aqui já é igual à main.
        #expect(work.inMain == 1 && found["g.txt"]?.isInMain == true && work.commits == ["g"])
    }

    @Test func saysWhatIsAlreadyInMainAndInAnotherFolder() async throws {
        let box = try await GitSandbox()
        try box.write("levado.txt", "igual\n")
        try await box.commitAll("levado")
        try await box.push()
        try box.write("levado.txt", "igual\n", in: box.worktree)
        try box.write("repetido.txt", "r\n", in: box.worktree)
        try box.write("so-aqui.txt", "s\n", in: box.worktree)
        for (folder, text) in [("a", "outro\n"), ("b", "r\n")] { try box.write(folder + "/repetido.txt", text, in: box.root) }

        let siblings = ["a", "b"].map { LooseWork.Sibling(name: $0, path: box.root + "/" + $0) }
        let work = try #require(await LooseWorkReader(shell: box.shell).read(box.worktree, base: "origin/main", siblings: siblings))
        #expect(work.files.count == 3 && work.inMain == 1 && work.onlyHere == 1)
        #expect(work.twin == .init(name: "b", count: 1, committed: 0))
    }

    @Test func refusesWhatItCannotReadWhole() async throws {
        let box = try await GitSandbox()
        try FileManager.default.createDirectory(atPath: box.worktree + "/dentro", withIntermediateDirectories: true)
        try await box.git("init", "-q", in: box.worktree + "/dentro")
        try box.write("x", "1", in: box.worktree + "/dentro")
        #expect(await LooseWorkReader(shell: box.shell).read(box.worktree, base: "origin/main", siblings: []) == nil)
        #expect(LooseWorkReader.parse(Data("UU f.txt\0".utf8)) == nil)
    }

    @Test func keepsLeadingCombiningMark() {
        #expect(LooseWorkReader.parse(Data("?? \u{301}a\0".utf8))?.first?.path == "\u{301}a")
    }

    @Test func deletedFilesHaveNoUniqueContent() {
        var work = LooseWork(files: [.init(path: "a", kind: .deleted)], base: nil)
        #expect(work.onlyHere == 0 && work.discardQuestion == "Descartar o que está sem commit em 1 arquivo? Uma cópia fica no Histórico.")
        work.files.append(.init(path: "b", kind: .new))
        #expect(work.onlyHere == 1 && work.discardQuestion == "Descartar o que está sem commit em 2 arquivos? Nada disto está em outro lugar. Uma cópia fica no Histórico.")
    }

    @Test func readsTheIndexColumns() throws {
        func file(_ status: String) throws -> LooseFile { try #require(LooseWorkReader.parse(Data(status.utf8))?.first) }
        #expect(try file("?? a\0").isTracked == false && file("A  a\0").isTracked)
        #expect(try file(" A a\0").kind == .new && file("AM a\0").kind == .new && file("AD a\0").kind == .deleted)
        for mixed in ["AM a\0", "AD a\0", "MM a\0", "MD a\0", "D  a\0?? a\0"] { #expect(try file(mixed).isHalfStaged) }
        for plain in ["M  a\0", " M a\0", "D  a\0", " D a\0", "?? a\0", " A a\0"] { #expect(try !file(plain).isHalfStaged) }
    }

    /// Com o mesmo texto, ganhar permissão de execução é uma mudança.
    @Test func modeCountsAsContentAndCommittedCopiesAreTold() async throws {
        let box = try await GitSandbox(), other = box.root + "/outra"
        try await box.git("worktree", "add", "-q", other, "-b", "outra")
        try box.write("lá.txt", "x\n", in: other)
        try await box.commitAll("lá", in: other)
        try box.write("lá.txt", "x\n", in: box.worktree)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.worktree + "/f.txt")
        let work = try #require(await LooseWorkReader(shell: box.shell).read(box.worktree, base: "origin/main", siblings: [.init(name: "outra", path: other)]))
        #expect(work.files.map(\.path) == ["f.txt", "lá.txt"] && work.inMain == 0 && work.onlyHere == 1)
        #expect(work.twin == .init(name: "outra", count: 1, committed: 1) && work.discardQuestion == "Descartar o que está sem commit em 2 arquivos? 1 só existe aqui. Uma cópia fica no Histórico.")
    }
}
