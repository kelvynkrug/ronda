import Foundation
import RondaEngine

let usage = """
    Uso:
      ronda-cli snapshot [--json] [--fetch]   estado da máquina por projeto
      ronda-cli baseline [--fetch]            conta os itens vencidos e grava o registro do dia

      --fetch atualiza o origin dos repositórios com worktrees antes de classificar
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let options = Set(arguments.dropFirst())
let allowed: Set<String> = arguments.first == "snapshot" ? ["--json", "--fetch"] : ["--fetch"]
guard let command = arguments.first, ["snapshot", "baseline"].contains(command), options.isSubset(of: allowed) else { fail(usage) }

// As pastas escolhidas em Ajustes valem aqui também.
let folders = ProjectFolders()
folders.load(UserDefaults(suiteName: "com.kelvynkrug.ronda"))
let snapshot = await SnapshotBuilder(folders: folders).build(fetchingRemotes: options.contains("--fetch"))

if command == "baseline" {
    do {
        let records = try Baseline.save(Baseline.record(for: snapshot))
        for r in records { print("\(r.day)  \(r.total) vencidos: \(r.worktrees) worktrees, \(r.sessions) sessões, \(r.stacks) stacks") }
    } catch {
        fail("Não foi possível gravar a linha de base: \(error.localizedDescription)")
    }
} else if options.contains("--json") {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
} else {
    print(Table.render(snapshot))
}
