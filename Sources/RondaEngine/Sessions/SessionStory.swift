import Foundation

/// Do que se tratava uma sessão: assunto, último pedido e onde parou. Sai da conversa gravada no disco.
/// É conteúdo do usuário, então fica só na tela: não entra no retrato, no histórico nem no que vai para a IA.
public struct SessionStory: Sendable, Equatable {
    public var subject: String?
    public var request: String?
    public var reply: String?
    public var branch: String?

    var isEmpty: Bool { subject == nil && request == nil && reply == nil }

    /// A conversa pode ter mais de 1 GB, e o que interessa está no fim. A segunda janela cobre um fim ocupado por uma imagem.
    private static let windows = [1 << 20, 8 << 20]

    static func read(_ session: AgentSession) -> Self? {
        switch session.agent {
        case .claude:
            guard let folder = session.configDir, let cwd = session.projectDirectory, let id = session.sessionId else { return nil }
            return read("\(folder)/projects/\(SessionFile.projectFolder(cwd))/\(id).jsonl", claude)
        case .codex: return CodexConversation.transcript(of: session.pid, startedAt: session.startedAt).flatMap { read($0, codex) }
        case .grok: return nil
        }
    }

    static func read(_ path: String, _ parse: ([[String: Any]]) -> Self) -> Self? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return nil }
        var story: Self?
        for window in windows {
            let offset = size > UInt64(window) ? size - UInt64(window) : 0
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: window) else { break }
            // A janela costuma começar no meio de uma linha.
            let lines = data.split(separator: 10).dropFirst(offset > 0 ? 1 : 0)
            story = parse(lines.reversed().compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
            if offset == 0 || (story?.request != nil && story?.reply != nil) { break }
        }
        return story?.isEmpty == false ? story : nil
    }

    /// Registros do mais novo para o mais antigo.
    static func claude(_ records: [[String: Any]]) -> Self {
        var story = Self(), custom: String?, generated: String?
        for record in records where record["isSidechain"] as? Bool != true {
            story.branch = story.branch ?? (record["gitBranch"] as? String).flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 }
            switch record["type"] as? String {
            case "custom-title": custom = custom ?? record["customTitle"] as? String
            case "ai-title": generated = generated ?? record["aiTitle"] as? String
            case "last-prompt": story.request = story.request ?? typed(record["lastPrompt"] as? String)
            case "user" where story.request == nil:
                guard record["isMeta"] as? Bool != true, record["isCompactSummary"] as? Bool != true else { continue }
                // Avisos de tarefas e de outros agentes também chegam como mensagem do usuário.
                if let origin = (record["origin"] as? [String: Any])?["kind"] as? String, origin != "human" { continue }
                story.request = typed(text(of: record["message"], "text"))
            case "assistant" where story.reply == nil && record["isApiErrorMessage"] as? Bool != true:
                story.reply = clean(text(of: record["message"], "text"), 280)
            default: break
            }
        }
        story.subject = clean(custom ?? generated, 120)
        return story
    }

    static func codex(_ records: [[String: Any]]) -> Self {
        var story = Self()
        for record in records where record["type"] as? String == "response_item" {
            guard let item = record["payload"] as? [String: Any], item["type"] as? String == "message" else { continue }
            switch item["role"] as? String {
            case "user": story.request = story.request ?? typed(text(of: item, "input_text"))
            case "assistant": story.reply = story.reply ?? clean(text(of: item, "output_text"), 280)
            default: break
            }
        }
        return story
    }

    private static func text(of message: Any?, _ kind: String) -> String? {
        let content = (message as? [String: Any])?["content"]
        if let text = content as? String { return text }
        let parts = (content as? [[String: Any]] ?? []).filter { $0["type"] as? String == kind }.compactMap { $0["text"] as? String }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// O que a pessoa escreveu. As instruções que o programa junta à conversa vêm entre marcas ou com o título do arquivo,
    /// e as do Orca, com um texto fixo.
    private static func typed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.hasPrefix("<"), !text.hasPrefix("# AGENTS.md"), !text.hasPrefix("[Request interrupted"), !text.hasPrefix("You are working inside Orca") else { return nil }
        return clean(text, 280)
    }

    private static func clean(_ text: String?, _ limit: Int) -> String? {
        guard let text else { return nil }
        let line = PlainText.line(PlainText.paragraphs(text, limit: limit * 4), limit: limit)
        return line.isEmpty ? nil : line
    }
}
