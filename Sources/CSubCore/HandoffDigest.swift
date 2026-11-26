import Foundation

/// What a transcript says, read without a model (plan step 2, "built from the transcript"):
/// the request, the last answer, the files the agent changed, its todo list and the last turns.
/// Tool output is never read into it.
public struct HandoffDigest: Equatable, Sendable {
    public struct Turn: Equatable, Sendable {
        public let isUser: Bool
        public let text: String
    }

    public struct Todo: Equatable, Sendable {
        public let text: String
        /// "pending", "in_progress" or "completed".
        public let status: String
    }

    public var title: String?
    public var firstRequest: String?
    /// The person's most recent request: in a long session, what the work is about now.
    public var lastRequest: String?
    public var lastAnswer: String?
    /// Paths as the agent wrote them, relative to the session folder when inside it, oldest first.
    public var filesTouched: [String] = []
    public var todos: [Todo] = []
    /// The last turns, oldest first.
    public var turns: [Turn] = []
}

public enum HandoffDigestReader {
    static let keepTurns = 6

    public static func read(_ session: HandoffSession) -> HandoffDigest {
        let url = URL(fileURLWithPath: session.transcript)
        var digest = session.tool == .claude ? claude(url, cwd: session.cwd) : codex(url, cwd: session.cwd)
        if digest.title == nil { digest.title = session.title }
        return digest
    }

    // MARK: - Claude Code

    /// `{"type":"user"|"assistant","message":{"content":…}}` lines; sidechains (subagents) and
    /// meta lines are left out.
    static func claude(_ url: URL, cwd: String) -> HandoffDigest {
        var digest = HandoffDigest()
        var turns: [HandoffDigest.Turn] = []
        var files: [String] = []
        forEachLine(url, containing: ["\"type\":\"user\"", "\"type\":\"assistant\"", "\"custom-title\""]) { line in
            guard let obj = HandoffSessions.json(line) else { return }
            let type = obj["type"] as? String
            if type == "custom-title", let title = obj["customTitle"] as? String, !title.isEmpty {
                digest.title = HandoffSessions.oneLine(title, max: 120)
                return
            }
            guard obj["isSidechain"] as? Bool != true, obj["isMeta"] as? Bool != true,
                  let message = obj["message"] as? [String: Any] else { return }
            if type == "user" {
                if let text = claudeUserText(obj) {
                    if digest.firstRequest == nil { digest.firstRequest = text }
                    digest.lastRequest = text
                    turns.append(.init(isUser: true, text: text))
                }
            } else if type == "assistant", let blocks = message["content"] as? [[String: Any]] {
                var text = ""
                for block in blocks {
                    switch block["type"] as? String {
                    case "text":
                        text += (block["text"] as? String ?? "")
                    case "tool_use":
                        let input = block["input"] as? [String: Any] ?? [:]
                        switch block["name"] as? String {
                        case "Edit", "Write", "MultiEdit", "NotebookEdit":
                            if let path = (input["file_path"] ?? input["notebook_path"]) as? String { files.append(path) }
                        case "TodoWrite":
                            if let todos = input["todos"] as? [[String: Any]] {
                                digest.todos = todos.compactMap { todo in
                                    guard let content = todo["content"] as? String else { return nil }
                                    return .init(text: content, status: todo["status"] as? String ?? "pending")
                                }
                            }
                        default: break
                        }
                    default: break
                    }
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    digest.lastAnswer = trimmed
                    turns.append(.init(isUser: false, text: trimmed))
                }
            }
            if turns.count > keepTurns * 4 { turns.removeFirst(turns.count - keepTurns * 2) }
        }
        digest.turns = Array(turns.suffix(keepTurns))
        digest.filesTouched = uniqueRelative(files, cwd: cwd)
        return digest
    }

    /// The person's own words in a user line: not tool results, slash-command echoes or reminders.
    static func claudeUserText(_ obj: [String: Any]) -> String? {
        guard let message = obj["message"] as? [String: Any] else { return nil }
        if let text = message["content"] as? String { return cleanUserText(text) }
        guard let blocks = message["content"] as? [[String: Any]] else { return nil }
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        return cleanUserText(text)
    }

    /// Strips `<system-reminder>` blocks and drops command echoes, interruptions and Codex's own
    /// context messages; nil when nothing of the person's is left.
    public static func cleanUserText(_ raw: String) -> String? {
        var text = raw
        while let start = text.range(of: "<system-reminder>"), let end = text.range(of: "</system-reminder>", range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Echoes and context the tools inject as user messages: commands, interruptions, Codex's
        // environment and plugin list, T3 Code's provider handoffs and the history it replays,
        // Claude Code's compaction summary.
        let skip = ["<command-", "<local-command", "Caveat:", "[Request interrupted", "<environment_context>", "<user_instructions>",
                    "# AGENTS.md instructions", "<turn_aborted>", "<user_shell_command>", "Context handoff (",
                    "<recommended_plugins>", "[Historical user;", "[Historical assistant;",
                    "This session is being continued from a previous conversation"]
        guard !text.isEmpty, !skip.contains(where: { text.hasPrefix($0) }) else { return nil }
        return text
    }

    // MARK: - Codex

    /// The conversation from `event_msg` user and agent messages, or, in versions that log only
    /// those, from `response_item` messages; `apply_patch` calls for files; the last `update_plan`.
    static func codex(_ url: URL, cwd: String) -> HandoffDigest {
        var digest = HandoffDigest()
        var events: [HandoffDigest.Turn] = []
        var items: [HandoffDigest.Turn] = []
        var files: [String] = []
        func keep(_ list: inout [HandoffDigest.Turn], _ turn: HandoffDigest.Turn, first: inout String?) {
            if turn.isUser, first == nil { first = turn.text }
            list.append(turn)
            if list.count > keepTurns * 4 { list.removeFirst(list.count - keepTurns * 2) }
        }
        var firstFromEvents: String?
        var firstFromItems: String?
        forEachLine(url, containing: ["\"user_message\"", "\"agent_message\"", "\"role\":\"user\"", "\"role\":\"assistant\"", "apply_patch", "update_plan"]) { line in
            guard let obj = HandoffSessions.json(line), let payload = obj["payload"] as? [String: Any] else { return }
            let kind = payload["type"] as? String
            switch (obj["type"] as? String, kind) {
            case ("event_msg", "user_message"):
                if let text = (payload["message"] as? String).flatMap(cleanUserText) {
                    keep(&events, .init(isUser: true, text: text), first: &firstFromEvents)
                }
            case ("event_msg", "agent_message"):
                if let text = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    keep(&events, .init(isUser: false, text: text), first: &firstFromEvents)
                }
            case ("response_item", "message"):
                let role = payload["role"] as? String
                guard role == "user" || role == "assistant" else { return }
                let text = ((payload["content"] as? [[String: Any]]) ?? [])
                    .filter { ["input_text", "output_text"].contains($0["type"] as? String ?? "") }
                    .compactMap { $0["text"] as? String }
                    .compactMap { role == "user" ? cleanUserText($0) : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                if !text.isEmpty { keep(&items, .init(isUser: role == "user", text: text), first: &firstFromItems) }
            case ("response_item", "custom_tool_call"), ("response_item", "function_call"):
                let name = payload["name"] as? String
                let input = (payload["input"] as? String) ?? (payload["arguments"] as? String) ?? ""
                if name == "update_plan", let data = input.data(using: .utf8),
                   let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let plan = args["plan"] as? [[String: Any]] {
                    digest.todos = plan.compactMap { step in
                        guard let text = step["step"] as? String else { return nil }
                        return .init(text: text, status: step["status"] as? String ?? "pending")
                    }
                } else if input.contains("*** Begin Patch") {
                    files += patchFiles(input)
                }
            default: break
            }
        }
        let turns = events.contains(where: \.isUser) ? events : items
        digest.firstRequest = events.contains(where: \.isUser) ? firstFromEvents : firstFromItems
        digest.lastRequest = turns.last(where: \.isUser)?.text ?? digest.firstRequest
        digest.lastAnswer = turns.last(where: { !$0.isUser })?.text
        digest.turns = Array(turns.suffix(keepTurns))
        digest.filesTouched = uniqueRelative(files, cwd: cwd)
        return digest
    }

    /// `*** Add File: a`, `*** Update File: b`, `*** Delete File: c` in an `apply_patch` input
    /// (JSON-escaped newlines included).
    static func patchFiles(_ input: String) -> [String] {
        let text = input.replacingOccurrences(of: "\\n", with: "\n")
        return text.split(separator: "\n").compactMap { line in
            for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "] where line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }
    }

    // MARK: - Helpers

    static func uniqueRelative(_ paths: [String], cwd: String) -> [String] {
        var seen = Set<String>()
        return paths.compactMap { path in
            let relative = path.hasPrefix(cwd + "/") ? String(path.dropFirst(cwd.count + 1)) : path
            return seen.insert(relative).inserted ? relative : nil
        }
    }

    /// Calls `body` with each line that contains one of `needles`, streaming the file in chunks
    /// (transcripts reach hundreds of megabytes).
    static func forEachLine(_ url: URL, containing needles: [String], _ body: (Substring) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let markers = needles.map { Data($0.utf8) }
        var pending = Data()
        func emit(_ line: Data) {
            guard markers.contains(where: { line.range(of: $0) != nil }) else { return }
            body(Substring(String(decoding: line, as: UTF8.self)))
        }
        while let chunk = try? handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                emit(pending[start..<newline])
                start = pending.index(after: newline)
            }
            pending = Data(pending[start...])
        }
        if !pending.isEmpty { emit(pending) }
    }
}

/// Removes what looks like a secret from text taken out of a transcript: API keys and tokens of
/// the common services, bearer tokens, JWTs, private keys and `name = value` pairs whose name says
/// key, secret, token or password.
public enum Redactor {
    static let patterns: [(NSRegularExpression, String)] = [
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#, "[redacted private key]"),
        (#"\bsk-(?:ant-|proj-)?[A-Za-z0-9_\-]{20,}"#, "[redacted]"),
        (#"\b(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{20,}"#, "[redacted]"),
        (#"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#, "[redacted]"),
        (#"\bAKIA[0-9A-Z]{16}\b"#, "[redacted]"),
        (#"\bAIza[0-9A-Za-z_\-]{35}\b"#, "[redacted]"),
        (#"\bnpm_[A-Za-z0-9]{36}\b"#, "[redacted]"),
        (#"\bsbp_[A-Za-z0-9]{20,}\b"#, "[redacted]"),
        (#"\btr_(?:prod|stg|dev)_[A-Za-z0-9_\-]{12,}\b"#, "[redacted]"),
        (#"\b(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#, "[redacted]"),
        (#"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#, "[redacted jwt]"),
        (#"(?i)\bbearer\s+[A-Za-z0-9._\-~+/]{20,}=*"#, "Bearer [redacted]"),
        (#"(?i)\b([A-Z0-9_]*(?:api[_-]?key|secret|token|password|passwd)[A-Z0-9_]*)(\s*[:=]\s*)["']?[^\s"'`]{8,}["']?"#, "$1$2[redacted]"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public static func redact(_ text: String) -> String {
        var out = text
        for (regex, template) in patterns {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        return out
    }
}
