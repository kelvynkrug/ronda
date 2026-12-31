import Darwin
import Foundation

/// Que projeto pede cada imagem, pelo que está escrito nos arquivos dele: compose, Dockerfile e as versões que o Supabase guarda.
struct ImageDemand: Sendable {
    private var projects: [String: Set<String>] = [:]
    /// Quem pede a imagem sem dizer a versão de um jeito que dê para ler, pelo nome dela.
    private var unsure: [String: Set<String>] = [:]
    /// Alguma pasta ou arquivo não abriu, ou uma imagem inteira está numa variável, então a falta de pedido não prova nada.
    private var isIncomplete = false

    private static let heavy: Set<String> = ["node_modules", "Pods", "DerivedData"]
    /// Arquivo de `supabase/.temp` e a imagem de que ele fala.
    private static let supabase = ["postgres-version": "postgres", "rest-version": "postgrest", "storage-version": "storage-api", "gotrue-version": "gotrue"]
    private static let depth = 8

    /// Sem nenhuma pasta para olhar, a falta de pedido também não prova nada.
    init(roots: [String], isIncomplete: Bool = false) {
        self.isIncomplete = isIncomplete || roots.isEmpty
        for root in roots { visit(root, project: nil, level: 0) }
    }

    func demand(for references: [String]) -> DiskItem.Demand {
        func names(_ from: [String: Set<String>], _ key: (String) -> String) -> [String] {
            references.reduce(into: Set<String>()) { $0.formUnion(from[key($1)] ?? []) }.sorted()
        }
        let sure = names(projects, Self.key)
        if !sure.isEmpty { return DiskItem.Demand(projects: sure) }
        let maybe = Set(names(unsure) { Self.name(Self.key($0)) } + names(unsure) { Self.anyRegistry(Self.key($0)) }).sorted()
        // A CLI do Supabase escolhe sozinha a versão que o projeto não anota. E imagem sem nome não tem o que procurar.
        let isOpen = references.isEmpty || references.contains { Self.key($0).hasPrefix("supabase/") }
        return DiskItem.Demand(projects: maybe, isCertain: maybe.isEmpty && !isIncomplete && !isOpen)
    }

    private mutating func visit(_ folder: String, project: String?, level: Int) {
        guard let entries = Self.entries(folder) else { return isIncomplete = true }
        let name = (folder as NSString).lastPathComponent
        let project = entries.contains { $0.name == ".git" } ? name : project
        for (file, isFolder) in entries {
            let path = folder + "/" + file
            if !isFolder {
                if Self.isCompose(file) || file == "devcontainer.json" { add(Self.composeImages(text(path)), project ?? name) }
                if file.lowercased().contains("dockerfile") { add(Self.dockerfileImages(text(path)), project ?? name) }
            } else if file == ".temp", name == "supabase" {
                for (version, image) in Self.supabase {
                    let tag = text(path + "/" + version).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tag.isEmpty { add([Reference(text: "supabase/\(image):\(tag)")], project ?? ((folder as NSString).deletingLastPathComponent as NSString).lastPathComponent) }
                }
            } else if level < Self.depth, !file.hasPrefix(".") || file == ".devcontainer", !Self.heavy.contains(file) {
                visit(path, project: project ?? (file == ".devcontainer" ? name : nil), level: level + 1)
            }
        }
    }

    /// Uma imagem pedida num arquivo. Com variável ou presa a um digest, outra versão dela também pode ser a pedida.
    struct Reference: Equatable {
        var text: String
        var isOpen = false
    }

    private mutating func add(_ references: [Reference], _ project: String) {
        for reference in references {
            let key = Self.key(reference.text), name = Self.name(key)
            guard !name.isEmpty else { continue }
            if !key.contains(Self.unknown), !reference.text.contains("@") { projects[key, default: []].insert(project) }
            guard reference.isOpen || reference.text.contains("@") else { continue }
            let last = (name as NSString).lastPathComponent
            if last.contains(Self.unknown) { isIncomplete = true } else { unsure[name.contains(Self.unknown) ? Self.anyRegistry(key) : name, default: []].insert(project) }
        }
    }

    /// `nil` quando a pasta não abre. Atalho não conta como pasta, o que também evita voltas sem fim.
    static func entries(_ folder: String) -> [(name: String, isFolder: Bool)]? {
        guard let directory = opendir(folder) else { return nil }
        defer { closedir(directory) }
        var found: [(String, Bool)] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            guard name != ".", name != ".." else { continue }
            var isFolder = entry.pointee.d_type == UInt8(DT_DIR)
            if entry.pointee.d_type == UInt8(DT_UNKNOWN) {
                var info = stat()
                isFolder = lstat(folder + "/" + name, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            }
            found.append((name, isFolder))
        }
        return found
    }

    private mutating func text(_ path: String) -> String {
        guard FileManager.default.fileExists(atPath: path) else { return "" }
        guard let file = FileHandle(forReadingAtPath: path) else { isIncomplete = true; return "" }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 1 << 20) else { isIncomplete = true; return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func isCompose(_ name: String) -> Bool { name.contains("compose") && (name.hasSuffix(".yml") || name.hasSuffix(".yaml")) }

    private static func lines(_ text: String) -> [Substring] { text.split(whereSeparator: \.isNewline).filter { !$0.drop(while: \.isWhitespace).hasPrefix("#") } }

    static func composeImages(_ text: String) -> [Reference] {
        lines(text).flatMap { line in
            line.matches(of: /(?:^|[\s{,"'-])image["']?\s*:\s*(?:&\S+\s+)?["']?((?:\$\{[^}]*\}+|[^\s"'#,}])+)/).map { match in
                var text = String(match.1)
                // Em `{image: x:${TAG:-7}}` a última chave é do mapa.
                while text.hasSuffix("}"), text.filter({ $0 == "}" }).count > text.filter({ $0 == "{" }).count { text.removeLast() }
                return reference(text)
            }
        }
    }

    static func dockerfileImages(_ text: String) -> [Reference] {
        var values: [String: String] = [:], images: [Reference] = []
        for line in lines(text.replacing(/\\\r?\n/, with: " ")) {
            if let match = line.firstMatch(of: /(?i)^\s*ARG\s+(\w+)=["']?([^\s"']+)/) { values[String(match.1)] = reference(String(match.2), values).text }
            if let match = line.firstMatch(of: /(?i)^\s*FROM\s+(?:--\S+\s+)*(\S+)/) ?? line.firstMatch(of: /(?i)^\s*COPY\s.*?--from=(\S+)/) { images.append(reference(String(match.1), values)) }
        }
        return images
    }

    /// Fica no lugar da variável sem valor conhecido. O `.env` guarda senhas e não é lido.
    private static let unknown = "\u{FFFD}"

    /// `${TAG:-7}` vale 7, de dentro para fora, porque um valor padrão pode ter outro dentro. O limite de voltas segura um texto malfeito.
    private static func reference(_ raw: String, _ values: [String: String] = [:]) -> Reference {
        var text = raw
        for _ in 0..<20 {
            guard let match = text.firstMatch(of: /\$\{(\w+)([^${}]*)\}|\$(\w+)/) else { break }
            let rest = match.2 ?? "", fallback = rest.hasPrefix(":-") ? rest.dropFirst(2) : rest.hasPrefix("-") ? rest.dropFirst() : Substring(unknown)
            text.replaceSubrange(match.range, with: values[String(match.1 ?? match.3 ?? "")] ?? String(fallback))
        }
        return Reference(text: text.replacingOccurrences(of: "$", with: unknown), isOpen: raw.contains("$"))
    }

    /// A mesma imagem pode vir de registros diferentes, como as do Supabase, e com ou sem `v` na versão.
    static func key(_ reference: String) -> String {
        var name = String(reference.prefix { $0 != "@" })
        if !(name as NSString).lastPathComponent.contains(":") { name += ":latest" }
        for prefix in ["index.docker.io/", "docker.io/", "library/"] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
        guard let range = name.range(of: "supabase/", options: .backwards) else { return name }
        return name[range.lowerBound...].replacingOccurrences(of: ":v", with: ":")
    }

    /// Para quando só o registro está numa variável.
    private static func anyRegistry(_ key: String) -> String { "*/" + (name(key) as NSString).lastPathComponent }

    /// Sem a versão. O endereço do registro pode ter porta, então só vale o último `:`.
    private static func name(_ key: String) -> String { key.lastIndex(of: ":").map { String(key[..<$0]) } ?? key }
}
