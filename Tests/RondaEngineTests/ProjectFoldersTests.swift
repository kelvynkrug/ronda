import Foundation
import Testing
@testable import RondaEngine

/// Uma pasta pessoal de mentira. Só a existência de `.git` importa para achar as pastas.
@Suite struct ProjectFoldersTests {
    private let home: String

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ronda-pastas-" + UUID().uuidString)
        for path in ["codigo/a/.git", "trabalho/cliente/time/b/.git", "sozinho/.git", "fundo/1/2/3/4/.git", "fotos/2026", ".oculta/c/.git", "Documents/d/.git", "Library/e/.git", "dependencias/node_modules/f/.git"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        // Worktree ligada tem um arquivo no lugar da pasta, e chega pelo repositório dela.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("ligadas/g"), withIntermediateDirectories: true)
        try Data("gitdir: /x".utf8).write(to: folder.appendingPathComponent("ligadas/g/.git"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("atalho"), withDestinationURL: folder.appendingPathComponent("Documents"))
        home = PathMatch.canonical(folder.path)
    }

    private func clean() { try? FileManager.default.removeItem(atPath: home) }
    private func short(_ paths: [String]) -> [String] { paths.map { String($0.dropFirst(home.count + 1)) } }

    @Test func findsFoldersWithRepositoriesAndFollowsChanges() throws {
        defer { clean() }
        let folders = ProjectFolders(home: home)
        #expect(short(folders.paths()) == ["codigo", "sozinho", "trabalho"])
        // O que ela acha é o que a varredura sabe ler.
        #expect(short(WorktreeCollector.discover(roots: folders.paths())) == ["codigo/a", "sozinho", "trabalho/cliente/time/b"])
        try FileManager.default.moveItem(atPath: home + "/codigo", toPath: home + "/code")
        #expect(short(folders.paths()) == ["code", "sozinho", "trabalho"])
    }

    @Test func removedAndAddedFoldersLastBetweenLaunches() throws {
        defer { clean() }
        let defaults = try testDefaults(), folders = ProjectFolders(home: home)
        folders.remove(home + "/codigo")
        #expect(try folders.add(home + "/Documents") == home + "/Documents")
        folders.save(defaults)
        let again = ProjectFolders(home: home)
        again.load(defaults)
        #expect(short(again.paths()) == ["Documents", "sozinho", "trabalho"])
        // A achada sozinha continua à vista para voltar. A escolhida à mão some quando sai.
        #expect(again.list().first { $0.path == home + "/codigo" }?.state == .removed)
        again.remove(home + "/Documents")
        _ = try again.add(home + "/codigo")
        #expect(short(again.list().map(\.path)) == ["codigo", "sozinho", "trabalho"] && short(again.paths()).contains("codigo"))
    }

    @Test func refusesTheWholeHome() {
        defer { clean() }
        let folders = ProjectFolders(home: home)
        for path in ["/", (home as NSString).deletingLastPathComponent, home] { #expect(throws: ActionError.self) { try folders.add(path) } }
        #expect(folders.paths().count == 3)
    }

    @Test func aFolderInsideAnotherDoesNotRepeatItsRepositories() {
        defer { clean() }
        #expect(WorktreeCollector.discover(roots: [home + "/trabalho", home + "/trabalho/cliente"]).count == 1)
    }

    /// Tirar a pasta, ou desligar o disco dela, não pode soltar o projeto que a pessoa protegeu.
    @Test func sparedProjectKeepsItsNameOutsideTheFolders() async throws {
        defer { clean() }
        let folders = ProjectFolders(home: home), builder = SnapshotBuilder(folders: folders, shell: Shell(tools: Tools(searchPath: [])), isOffline: true)
        let stacks = [home + "/codigo/a", home + "/sumiu/b/api"].map { DockerStack(name: "s", path: $0, containers: []) }
        func projects(_ spared: [String]) async -> Set<String> { Set(await builder.sample(await builder.scan(sparing: spared), stacks: stacks).projects.filter { !$0.stacks.isEmpty }.map(\.id)) }
        folders.remove(home + "/codigo")
        #expect(await projects([]) == [ProjectGrouper.noProject])
        #expect(await projects([home + "/codigo/a", home + "/sumiu/b", ProjectGrouper.noProject]) == [home + "/codigo/a", home + "/sumiu/b"])
        let scan = await builder.scan(sparing: [home + "/codigo/a"])
        #expect(scan.folders.first { $0.path == home + "/codigo" }?.state == .removed)
    }

    /// As worktrees do Orca ficam longe do repositório, e a sessão dentro delas também é do projeto protegido.
    @Test func sparedProjectKeepsItsWorktreesOutsideTheFolders() async throws {
        defer { clean() }
        let box = try await GitSandbox(), repository = PathMatch.canonical(box.repo), far = home + "/longe"
        #expect(try await box.shell.git(["worktree", "add", "-b", "longe", far], in: repository).ok)
        let builder = SnapshotBuilder(roots: [home + "/codigo"], shell: box.shell, isOffline: true), scan = await builder.scan(sparing: [repository])
        let projects = await builder.sample(scan, stacks: [DockerStack(name: "s", path: far, containers: [])]).projects
        #expect(projects.first { !$0.stacks.isEmpty }?.id == repository)
        // Protegido não é o mesmo que olhado: as worktrees dele seguem fora da lista.
        #expect(!scan.worktrees.contains { $0.repository == repository })
    }

    @Test func nothingIsCertainWithSomethingOutOfSight() throws {
        defer { clean() }
        func isCertain(_ folders: ProjectFolders) -> Bool { folders.imageDemand().demand(for: ["redis:8"]).isCertain }
        let folders = ProjectFolders(home: home)
        #expect(isCertain(folders))
        folders.remove(home + "/codigo")
        #expect(!isCertain(folders))
        _ = try folders.add(home + "/codigo")
        #expect(isCertain(folders))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: home + "/fotos")
        #expect(!isCertain(folders) && folders.paths().count == 3)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/fotos")
    }

    @Test @MainActor func monitorCountsRemovesAndBringsBack() async throws {
        defer { clean() }
        let monitor = RondaMonitor(
            builder: SnapshotBuilder(folders: ProjectFolders(home: home), shell: Shell(tools: Tools(searchPath: [])), isOffline: true),
            defaults: try testDefaults(), history: History(directory: URL(fileURLWithPath: home + "/historico"))
        )
        func state(_ name: String) -> ProjectFolder.State? { monitor.folders.first { $0.path == home + "/" + name }?.state }
        func wait(_ done: () -> Bool) async throws { for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(20)) } }
        monitor.refresh()
        try await wait { state("codigo") == .found(repositories: 1) }
        #expect(state("codigo") == .found(repositories: 1))

        monitor.removeFolder(try #require(monitor.folders.first { $0.path == home + "/codigo" }))
        #expect(state("codigo") == .removed)
        try monitor.addFolder(home + "/fotos")
        #expect(state("fotos") == .searching)
        try await wait { state("fotos") == .found(repositories: 0) }
        #expect(state("fotos") == .found(repositories: 0) && state("codigo") == .removed)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: home + "/fotos")
        monitor.refresh()
        try await wait { state("fotos") == .locked }
        #expect(state("fotos") == .locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/fotos")
        try FileManager.default.removeItem(atPath: home + "/fotos")
        monitor.refresh()
        try await wait { state("fotos") == .missing }
        #expect(state("fotos") == .missing)
        monitor.removeFolder(try #require(monitor.folders.first { $0.path == home + "/fotos" }))
        #expect(state("fotos") == nil)
        try monitor.addFolder(home + "/codigo")
        try await wait { state("codigo") == .found(repositories: 1) }
        #expect(state("codigo") == .found(repositories: 1))
    }
}
