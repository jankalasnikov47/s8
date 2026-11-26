import Foundation
import Darwin

/// A Claude Code or Codex session a handoff can start from (plan step 1).
public struct HandoffSession: Codable, Equatable, Identifiable, Sendable {
    public var id: String { sessionId }
    public let tool: Provider
    public let sessionId: String
    /// The transcript the tool writes: `projects/<folder>/<id>.jsonl` or `sessions/…/rollout-…-<id>.jsonl`.
    public let transcript: String
    /// The folder the session runs in.
    public let cwd: String
    /// Claude Code's session title, or the first request.
    public var title: String?
    public let updatedAt: Date
    /// The account it ran on, when known (always for Codex, whose sessions are per account).
    public var profileId: String?
}

public enum HandoffSessions {
    /// Claude Code's folder for a project: the path with every character other than a letter or a
    /// digit replaced by `-` (`/Users/a/storefront` → `-Users-a-storefront`).
    public static func claudeProjectFolderName(_ cwd: String) -> String {
        String(cwd.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
    }

    /// Claude sessions started in `folder`, newest first. The accounts may share `projects`, so the
    /// same transcript is listed once.
    public static func claude(in folder: String, profiles: [Profile], paths: CSubPaths, limit: Int = 12) -> [HandoffSession] {
        let cwd = ProjectPins.canonicalFolder(folder, paths: paths)
        var seen = Set<String>()
        var found: [(url: URL, changed: Date, profile: Profile)] = []
        for profile in profiles where profile.provider == .claude {
            let dir = URL(fileURLWithPath: profile.configDir, isDirectory: true)
                .appendingPathComponent("projects", isDirectory: true)
                .appendingPathComponent(claudeProjectFolderName(cwd), isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".jsonl") {
                let url = dir.appendingPathComponent(name)
                let real = ProjectPins.realPath(url.path) ?? url.path
                guard seen.insert(real).inserted,
                      let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
                found.append((url, changed, profile))
            }
        }
        return found.sorted { $0.changed > $1.changed }.prefix(limit).map { item in
            HandoffSession(
                tool: .claude,
                sessionId: String(item.url.deletingPathExtension().lastPathComponent),
                transcript: item.url.path,
                cwd: cwd,
                title: claudeTitle(item.url),
                updatedAt: item.changed,
                profileId: nil
            )
        }
    }

    /// Codex sessions started in `folder` on any OpenAI account, newest first, from the last two weeks.
    public static func codex(in folder: String, profiles: [Profile], paths: CSubPaths, now: Date = Date(), limit: Int = 12) -> [HandoffSession] {
        let cwd = ProjectPins.canonicalFolder(folder, paths: paths)
        var out: [HandoffSession] = []
        for profile in profiles where profile.provider == .codex {
            let home = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            for log in CodexUsage.recentLogs(codexHome: home, since: now.addingTimeInterval(-14 * 86_400)).prefix(200) {
                guard let meta = codexMeta(log), ProjectPins.canonicalFolder(meta.cwd, paths: paths) == cwd,
                      let changed = (try? FileManager.default.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date else { continue }
                out.append(HandoffSession(tool: .codex, sessionId: meta.id, transcript: log.path, cwd: cwd,
                                          title: codexTitle(log), updatedAt: changed, profileId: profile.id))
                if out.count >= limit * 2 { break }
            }
        }
        return Array(out.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit))
    }

    /// The most recently active session in `folder`, of either tool (or of `tool`).
    public static func latest(in folder: String, tool: Provider? = nil, profiles: [Profile], paths: CSubPaths) -> HandoffSession? {
        let claude = tool == .codex ? [] : self.claude(in: folder, profiles: profiles, paths: paths, limit: 1)
        let codex = tool == .claude ? [] : self.codex(in: folder, profiles: profiles, paths: paths, limit: 1)
        return (claude + codex).max { $0.updatedAt < $1.updatedAt }
    }

    /// A session by id, looked up in `folder`.
    public static func session(id: String, in folder: String, profiles: [Profile], paths: CSubPaths) -> HandoffSession? {
        (claude(in: folder, profiles: profiles, paths: paths, limit: 200) + codex(in: folder, profiles: profiles, paths: paths, limit: 200))
            .first { $0.sessionId == id || $0.sessionId.hasPrefix(id) }
    }

    // MARK: - Titles

    /// The last `custom-title` near the end of the file, else the first request.
    static func claudeTitle(_ url: URL) -> String? {
        for line in tailLines(url, bytes: 256 * 1024).reversed() where has(line, "\"custom-title\"") {
            if let obj = json(line), let title = obj["customTitle"] as? String, !title.isEmpty {
                return oneLine(title)
            }
        }
        for line in headLines(url, bytes: 512 * 1024) where has(line, "\"type\":\"user\"") {
            if let obj = json(line), let text = HandoffDigestReader.claudeUserText(obj) {
                return oneLine(text)
            }
        }
        return nil
    }

    static func codexTitle(_ url: URL) -> String? {
        for line in headLines(url, bytes: 1024 * 1024) where has(line, "\"user_message\"") || has(line, "\"role\":\"user\"") {
            guard let obj = json(line), let payload = obj["payload"] as? [String: Any] else { continue }
            var texts: [String] = []
            if payload["type"] as? String == "user_message", let text = payload["message"] as? String {
                texts = [text]
            } else if payload["type"] as? String == "message", payload["role"] as? String == "user" {
                texts = ((payload["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }
            }
            if let clean = texts.lazy.compactMap(HandoffDigestReader.cleanUserText).first {
                return oneLine(clean)
            }
        }
        return nil
    }

    static func codexMeta(_ url: URL) -> (id: String, cwd: String)? {
        guard let first = headLines(url, bytes: 256 * 1024).first, let obj = json(first),
              obj["type"] as? String == "session_meta", let payload = obj["payload"] as? [String: Any],
              let id = payload["id"] as? String, let cwd = payload["cwd"] as? String else { return nil }
        return (id, cwd)
    }

    // MARK: - Reading

    static func oneLine(_ text: String, max: Int = 90) -> String {
        let flat = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
    }

    static func json(_ line: Substring) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    }

    static func json(_ line: String) -> [String: Any]? { json(Substring(line)) }

    /// Whether a transcript line holds `needle`, compared as bytes: these lines run to megabytes,
    /// and the list of sessions looks through dozens of transcripts.
    static func has(_ line: Substring, _ needle: StaticString) -> Bool {
        line.utf8.withContiguousStorageIfAvailable { hay in
            needle.withUTF8Buffer { memmem(hay.baseAddress, hay.count, $0.baseAddress, $0.count) != nil }
        } ?? line.contains(needle.description)
    }

    /// The lines of a piece of a transcript, split on the newline byte.
    private static func lines(_ data: Data) -> [Substring] {
        String(decoding: data, as: UTF8.self).utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true).map { Substring($0) }
    }

    /// Whole lines in the first `bytes` of a file.
    static func headLines(_ url: URL, bytes: Int) -> [Substring] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: bytes)) ?? Data()
        var lines = lines(data)
        if data.count >= bytes, !lines.isEmpty { lines.removeLast() }
        return lines
    }

    /// Whole lines in the last `bytes` of a file.
    static func tailLines(_ url: URL, bytes: Int) -> [Substring] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var lines = lines(data)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }
}
