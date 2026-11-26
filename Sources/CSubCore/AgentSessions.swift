import Foundation

/// One agent session (a thread) on the Agents tab (Pen board A01): a Claude Code or Codex session,
/// running or finished, read from the transcripts the tools keep.
public struct AgentSession: Equatable, Identifiable, Sendable {
    public var id: String { "\(session.tool.rawValue):\(session.sessionId)" }
    /// Its transcript, folder, title and last activity; `profileId` is the account it ran on,
    /// when that is known.
    public var session: HandoffSession
    /// The project it works in, as the list names it: the repository's folder (for a git
    /// worktree, the main checkout's), else the session's own folder.
    public var project: String
    /// The live process the launcher noted, when there is one.
    public var running: RunningSession?
    /// Running, or written to a moment ago (a session started before the launchers noted folders).
    public var isActive: Bool
}

public enum AgentSessions {
    /// Sessions idle for longer than this are left out.
    public static let window: TimeInterval = 7 * 86_400
    /// A transcript written this recently counts as active even without a launcher note.
    public static let activeWithin: TimeInterval = 90

    /// What was read from each transcript, kept between refreshes: transcripts reach hundreds of
    /// megabytes, and only the ones that changed are read again.
    public struct Cache: Sendable {
        var entries: [String: Entry] = [:]
        struct Entry: Sendable {
            let changed: Date
            let session: HandoffSession?
        }

        public init() {}
    }

    /// The sessions of both tools in any folder, most recently active first: the active ones, then
    /// up to `limit` finished ones. Sessions whose folder is gone are left out: nothing could
    /// continue there.
    public static func list(
        profiles: [Profile],
        running: [RunningSession],
        paths: CSubPaths,
        now: Date = Date(),
        limit: Int = 30,
        cache: inout Cache
    ) -> [AgentSession] {
        let since = now.addingTimeInterval(-window)
        var next = Cache()
        var sessions: [HandoffSession] = []

        // Claude Code: <account>/projects/<folder>/<session id>.jsonl; sub-agents write deeper and
        // are not threads. The accounts may share `projects`, so each transcript is listed once.
        let owners = Dictionary(profiles.filter { $0.provider == .claude }.compactMap { profile -> (String, String)? in
            let folder = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            return ClaudeSettingsManager.inspectAccountStatus(profileConfigDir: folder, paths: paths).accountUuid.map { ($0, profile.id) }
        }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var transcripts: [(url: URL, changed: Date)] = []
        for profile in profiles where profile.provider == .claude {
            let root = URL(fileURLWithPath: profile.configDir, isDirectory: true).appendingPathComponent("projects", isDirectory: true)
            guard seen.insert(ProjectPins.realPath(root.path) ?? root.path).inserted else { continue }
            for project in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
                let dir = root.appendingPathComponent(project, isDirectory: true)
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".jsonl") {
                    let url = dir.appendingPathComponent(name)
                    if let changed = modified(url.path), changed >= since { transcripts.append((url, changed)) }
                }
            }
        }
        // More than `limit` are read: some turn out to have no folder any more.
        for item in transcripts.sorted(by: { $0.changed > $1.changed }).prefix(limit + running.count + 20) {
            let key = item.url.path
            let cached = cache.entries[key]
            let entry = cached?.changed == item.changed ? cached!
                : Cache.Entry(changed: item.changed, session: claudeSession(item.url, changed: item.changed, knownCwd: cached?.session?.cwd, owners: owners, paths: paths))
            next.entries[key] = entry
            if let session = entry.session { sessions.append(session) }
        }

        // Codex: <CODEX_HOME>/sessions/<year>/<month>/<day>/rollout-…jsonl, per account. Its folder
        // and first request never change, so a transcript is read once.
        for profile in profiles where profile.provider == .codex {
            let home = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let logs = CodexUsage.recentLogs(codexHome: home, since: since).compactMap { log in modified(log.path).map { (url: log, changed: $0) } }
            for item in logs.sorted(by: { $0.changed > $1.changed }).prefix(limit + running.count) {
                let key = item.url.path
                let cached = cache.entries[key]
                var session = cached?.session
                if session == nil, cached?.changed != item.changed, let meta = HandoffSessions.codexMeta(item.url) {
                    session = HandoffSession(tool: .codex, sessionId: meta.id, transcript: key, cwd: ProjectPins.canonicalFolder(meta.cwd, paths: paths),
                                             title: HandoffSessions.codexTitle(item.url), updatedAt: item.changed, profileId: profile.id)
                }
                session = session.map {
                    HandoffSession(tool: .codex, sessionId: $0.sessionId, transcript: key, cwd: $0.cwd, title: $0.title, updatedAt: item.changed, profileId: profile.id)
                }
                next.entries[key] = Cache.Entry(changed: item.changed, session: session)
                if let session { sessions.append(session) }
            }
        }
        cache = next

        var folderExists: [String: Bool] = [:]
        sessions = sessions.filter { session in
            if let known = folderExists[session.cwd] { return known }
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: session.cwd, isDirectory: &isDirectory) && isDirectory.boolValue
            folderExists[session.cwd] = exists
            return exists
        }
        .sorted { $0.updatedAt > $1.updatedAt }

        // Which of them a noted process is writing: same tool and folder, written since it started,
        // the one created closest after its start; the oldest process chooses first.
        let toolOf = Dictionary(profiles.map { ($0.id, $0.provider) }, uniquingKeysWith: { first, _ in first })
        var processOf: [String: RunningSession] = [:]
        for process in running.sorted(by: { $0.startedAt < $1.startedAt }) {
            guard let folder = process.cwd.map({ ProjectPins.canonicalFolder($0, paths: paths) }), let tool = toolOf[process.profileId] else { continue }
            let started = process.startedAt.addingTimeInterval(-5)
            let candidates = sessions.filter { $0.tool == tool && $0.cwd == folder && processOf[$0.transcript] == nil && $0.updatedAt >= started }
            func created(_ session: HandoffSession) -> Date {
                (try? FileManager.default.attributesOfItem(atPath: session.transcript))?[.creationDate] as? Date ?? session.updatedAt
            }
            if let match = candidates.filter({ created($0) >= started }).min(by: { created($0) < created($1) }) ?? candidates.first {
                processOf[match.transcript] = process
            }
        }

        var projectOf: [String: String] = [:]
        let all = sessions.map { session -> AgentSession in
            var session = session
            let process = processOf[session.transcript]
            // The launcher knows which account the process uses; a transcript only who wrote last.
            if let process { session.profileId = process.profileId }
            let project = projectOf[session.cwd] ?? projectName(of: session.cwd, paths: paths)
            projectOf[session.cwd] = project
            return AgentSession(session: session, project: project, running: process,
                                isActive: process != nil || now.timeIntervalSince(session.updatedAt) < activeWithin)
        }
        return all.filter(\.isActive) + all.filter { !$0.isActive }.prefix(limit)
    }

    /// "storefront" for the repository at `…/storefront`, for a folder inside it and for its worktrees;
    /// "~" for the home folder.
    static func projectName(of folder: String, paths: CSubPaths) -> String {
        let root = ProjectPins.projectRoot(of: folder, paths: paths)
        return root == ProjectPins.canonicalFolder(paths.homeDirectory.path, paths: paths) ? "~" : URL(fileURLWithPath: root).lastPathComponent
    }

    /// A Claude Code transcript as a session: its folder (the first `cwd` it records), its title
    /// and the account that wrote to it last (its newest `session-owner` line). Nil for a file
    /// that names no folder or holds no request, such as a one-off `claude -p` command.
    static func claudeSession(_ url: URL, changed: Date, knownCwd: String? = nil, owners: [String: String], paths: CSubPaths) -> HandoffSession? {
        var head: [Substring]?
        func headLines() -> [Substring] {
            if head == nil { head = HandoffSessions.headLines(url, bytes: 512 * 1024) }
            return head ?? []
        }
        var cwd = knownCwd
        if cwd == nil {
            guard let line = headLines().first(where: { HandoffSessions.has($0, "\"cwd\":\"") }), let found = jsonString("cwd", in: line) else { return nil }
            cwd = ProjectPins.canonicalFolder(found, paths: paths)
        }
        func owner(_ lines: [Substring]) -> String? {
            lines.last { HandoffSessions.has($0, "\"session-owner\"") }.flatMap { HandoffSessions.json($0)?["accountUuid"] as? String }
        }
        let account = owner(HandoffSessions.tailLines(url, bytes: 64 * 1024)) ?? owner(headLines())
        guard let title = HandoffSessions.claudeTitle(url) else { return nil }
        return HandoffSession(
            tool: .claude,
            sessionId: url.deletingPathExtension().lastPathComponent,
            transcript: url.path,
            cwd: cwd ?? "",
            title: title,
            updatedAt: changed,
            profileId: account.flatMap { owners[$0] }
        )
    }

    /// The first string value of `key` in a JSON line, without decoding the whole line (the line
    /// that first names the folder can be tens of kilobytes of attachments).
    static func jsonString(_ key: String, in line: Substring) -> String? {
        guard let start = line.range(of: "\"\(key)\":\"")?.upperBound else { return nil }
        var end = start
        while end < line.endIndex, line[end] != "\"" {
            end = line.index(end, offsetBy: line[end] == "\\" ? 2 : 1, limitedBy: line.endIndex) ?? line.endIndex
        }
        guard end < line.endIndex else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data("\"\(line[start..<end])\"".utf8), options: .fragmentsAllowed)) as? String
    }

    private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
