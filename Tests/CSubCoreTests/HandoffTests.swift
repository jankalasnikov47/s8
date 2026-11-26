import XCTest
@testable import CSubCore

/// Handoff: the code snapshot must leave the user's repository exactly as
/// it was, and the transcript readers must find the request, the answer, the files and the todos
/// in the formats Claude Code and Codex write.
final class HandoffTests: XCTestCase {
    private var home: URL!
    private var paths: CSubPaths!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("csub-handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func git(_ args: String..., in dir: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com"] + args
        p.currentDirectoryURL = dir
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testSnapshotSavesTheWorkingTreeWithoutTouchingTheRepository() throws {
        let repo = home.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git("init", "-q", in: repo)
        try "one\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "ignored.log\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try git("add", "-A", in: repo)
        try git("commit", "-qm", "init", in: repo)
        // A hook that would leave a mark if anything ran it.
        let marker = home.appendingPathComponent("hook-ran")
        for hook in ["pre-commit", "post-commit", "reference-transaction"] {
            try AtomicFile.writeString("#!/bin/sh\ntouch '\(marker.path)'\n", to: repo.appendingPathComponent(".git/hooks/\(hook)"), permissions: 0o755)
        }
        // Staged, unstaged, untracked and ignored changes.
        try "two\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git("add", "a.txt", in: repo)
        try "three\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        try "noise\n".write(to: repo.appendingPathComponent("ignored.log"), atomically: true, encoding: .utf8)

        let head = try git("rev-parse", "HEAD", in: repo)
        let staged = try git("diff", "--cached", in: repo)
        let status = try git("status", "--short", in: repo)

        let snap = try GitRepo.snapshot(folder: repo.path, name: "2026-11-25-0100-repo", message: "csub handoff: test")

        XCTAssertEqual(snap.branch, "handoff/2026-11-25-0100-repo")
        XCTAssertEqual(try git("rev-parse", "HEAD", in: repo), head, "HEAD stays")
        XCTAssertEqual(try git("diff", "--cached", in: repo), staged, "the index stays")
        XCTAssertEqual(try git("status", "--short", in: repo), status, "the working tree stays")
        XCTAssertEqual(try git("symbolic-ref", "--short", "HEAD", in: repo), try git("symbolic-ref", "--short", "HEAD", in: repo))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "no hook ran")
        // The snapshot holds the working tree as it is: the unstaged edit and the untracked file, not the ignored one.
        XCTAssertEqual(try git("show", "\(snap.branch):a.txt", in: repo), "three")
        XCTAssertEqual(try git("show", "\(snap.branch):notes.md", in: repo), "new")
        XCTAssertEqual(try git("ls-tree", "--name-only", snap.branch, in: repo).split(separator: "\n").sorted(), [".gitignore", "a.txt", "notes.md"])
        XCTAssertEqual(try git("rev-parse", "\(snap.branch)^", in: repo), head, "it sits on HEAD")

        // A second snapshot with the same name gets its own branch.
        XCTAssertEqual(try GitRepo.snapshot(folder: repo.path, name: "2026-11-25-0100-repo", message: "again").branch, "handoff/2026-11-25-0100-repo-2")
    }

    func testTranscriptReadersFindTheRequestAnswerFilesAndTodos() throws {
        let cwd = home.appendingPathComponent("code/app", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let folder = ProjectPins.canonicalFolder(cwd.path, paths: paths)

        // Claude Code: projects/<folder with non-alphanumerics as ->/<session id>.jsonl
        let store = CSubStore(paths: paths)
        let claude = try store.registerProfile(rawName: "work", customConfigDir: home.appendingPathComponent(".claude").path)
        let project = URL(fileURLWithPath: claude.configDir).appendingPathComponent("projects/\(HandoffSessions.claudeProjectFolderName(folder))", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let lines = [
            #"{"type":"user","sessionId":"s1","cwd":"\#(folder)","message":{"role":"user","content":"<system-reminder>context</system-reminder>"}}"#,
            #"{"type":"user","sessionId":"s1","cwd":"\#(folder)","message":{"role":"user","content":[{"type":"text","text":"Translate the deck to Swedish. The api_key=sk-ant-abcdefghijklmnopqrstuvwxyz0123 is in .env"}]}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Starting with the slides."},{"type":"tool_use","name":"Edit","input":{"file_path":"\#(folder)/deck.md"}},{"type":"tool_use","name":"TodoWrite","input":{"todos":[{"content":"Slides 1-9","status":"completed"},{"content":"Slide 10 table","status":"in_progress"}]}}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"secret tool output"}]}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"role":"assistant","content":[{"type":"text","text":"subagent chatter"}]}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Slides 1-9 done; slide 10 is half done."}]}}"#,
            #"{"type":"custom-title","customTitle":"Translate the deck","sessionId":"s1"}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: project.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)

        let sessions = HandoffSessions.claude(in: cwd.path, profiles: [claude], paths: paths)
        XCTAssertEqual(sessions.map(\.sessionId), ["s1"])
        XCTAssertEqual(sessions.first?.title, "Translate the deck")
        let digest = HandoffDigestReader.read(try XCTUnwrap(sessions.first))
        XCTAssertEqual(digest.firstRequest, "Translate the deck to Swedish. The api_key=sk-ant-abcdefghijklmnopqrstuvwxyz0123 is in .env")
        XCTAssertEqual(digest.lastAnswer, "Slides 1-9 done; slide 10 is half done.")
        XCTAssertEqual(digest.filesTouched, ["deck.md"])
        XCTAssertEqual(digest.todos.map(\.status), ["completed", "in_progress"])
        XCTAssertEqual(digest.turns.count, 3, "no tool output, no subagent, no reminder-only line")

        // Codex: the rollout's session_meta names the folder; this version logs response items.
        let codexProfile = try store.registerProfile(rawName: "plus", customConfigDir: home.appendingPathComponent(".codex").path, provider: .codex)
        let day = URL(fileURLWithPath: codexProfile.configDir).appendingPathComponent("sessions/2026/11/25", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let rollout = [
            #"{"type":"session_meta","payload":{"id":"c1","cwd":"\#(folder)"}}"#,
            ##"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions\n\nrules"}]}}"##,
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Add a pricing slide"}]}}"#,
            #"{"type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","input":"*** Begin Patch\n*** Update File: \#(folder)/deck.md\n@@\n+pricing\n*** Add File: pricing.md\n+x\n*** End Patch"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"update_plan","arguments":"{\"plan\":[{\"step\":\"Draft the slide\",\"status\":\"in_progress\"}]}"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Drafted the pricing slide."}]}}"#,
        ]
        try (rollout.joined(separator: "\n") + "\n").write(to: day.appendingPathComponent("rollout-2026-11-25T01-00-00-c1.jsonl"), atomically: true, encoding: .utf8)

        let codexSession = try XCTUnwrap(HandoffSessions.codex(in: cwd.path, profiles: [codexProfile], paths: paths).first)
        XCTAssertEqual(codexSession.sessionId, "c1")
        XCTAssertEqual(codexSession.profileId, "plus")
        XCTAssertEqual(codexSession.title, "Add a pricing slide")
        let codexDigest = HandoffDigestReader.read(codexSession)
        XCTAssertEqual(codexDigest.firstRequest, "Add a pricing slide")
        XCTAssertEqual(codexDigest.lastAnswer, "Drafted the pricing slide.")
        XCTAssertEqual(codexDigest.filesTouched, ["deck.md", "pricing.md"])
        XCTAssertEqual(codexDigest.todos.first?.text, "Draft the slide")

        // The note quotes the request with the key redacted.
        let record = HandoffRecord(id: "x", createdAt: Date(), title: "Translate the deck", folder: folder, fromTool: .claude,
                                   fromProfileId: "work", fromSessionId: "s1", transcript: nil, toTool: .codex, toProfileId: "plus",
                                   note: .transcript, gitBranch: nil, snapshot: nil, fallbackReason: nil)
        let note = HandoffNote.render(record: record, digest: digest, written: nil, git: nil, store: store)
        XCTAssertFalse(note.contains("sk-ant-abcdefghijklmnopqrstuvwxyz0123"))
        XCTAssertTrue(note.contains("api_key=[redacted]"))
        XCTAssertFalse(note.contains("secret tool output"))
        XCTAssertTrue(note.contains("- [~] Slide 10 table"))
    }

    /// The Agents tab (Pen A01): this week's sessions of both tools, running first, each with the
    /// account it ran on. Left out: sub-agent transcripts, sessions without a request, sessions
    /// whose folder is gone and sessions idle for more than a week.
    func testAgentsListsRunningAndFinishedSessionsWithTheirAccount() throws {
        let fm = FileManager.default
        let now = Date()
        let app = home.appendingPathComponent("code/app", isDirectory: true)
        try fm.createDirectory(at: app.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("docs", isDirectory: true), withIntermediateDirectories: true)
        let folder = ProjectPins.canonicalFolder(app.path, paths: paths)

        // Two Claude accounts that share `projects`, as after `csub setup`, and one ChatGPT account.
        let store = CSubStore(paths: paths)
        let work = try store.registerProfile(rawName: "work", customConfigDir: home.appendingPathComponent(".claude").path)
        let studio = try store.registerProfile(rawName: "studio", customConfigDir: home.appendingPathComponent(".claude-profiles/studio").path)
        let personal = try store.registerProfile(rawName: "personal", customConfigDir: home.appendingPathComponent(".codex").path, provider: .codex)
        let projects = URL(fileURLWithPath: work.configDir).appendingPathComponent("projects", isDirectory: true)
        let project = projects.appendingPathComponent(HandoffSessions.claudeProjectFolderName(folder), isDirectory: true)
        try fm.createDirectory(at: project.appendingPathComponent("s-run/subagents", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: studio.configDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: URL(fileURLWithPath: studio.configDir).appendingPathComponent("projects"), withDestinationURL: projects)
        try #"{"oauthAccount":{"accountUuid":"acct-work","emailAddress":"work@example.com"}}"#.write(to: paths.defaultClaudeJson, atomically: true, encoding: .utf8)
        try #"{"oauthAccount":{"accountUuid":"acct-studio","emailAddress":"studio@example.com"}}"#
            .write(to: URL(fileURLWithPath: studio.configDir).appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        func write(_ lines: [String], to url: URL, minutesAgo: Double) throws {
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-minutesAgo * 60)], ofItemAtPath: url.path)
        }
        func owner(_ account: String) -> String { #"{"type":"session-owner","accountUuid":"\#(account)","sessionId":"x"}"# }
        func request(_ text: String, cwd: String) -> String { #"{"type":"user","cwd":"\#(cwd)","message":{"role":"user","content":"\#(text)"}}"# }

        // Running in a folder inside the repository: started on work, restarted by the launcher on studio.
        try write([owner("acct-work"), request("Translate the deck to Swedish", cwd: folder + "/docs"), #"{"type":"custom-title","customTitle":"Translate the deck"}"#],
                  to: project.appendingPathComponent("s-run.jsonl"), minutesAgo: 10)
        try write([request("Summarise the slides", cwd: folder)], to: project.appendingPathComponent("s-run/subagents/agent-1.jsonl"), minutesAgo: 9)
        // Finished three hours ago; studio wrote to it last.
        try write([owner("acct-work"), request("Fix the invite flow", cwd: folder), owner("acct-studio")], to: project.appendingPathComponent("s-done.jsonl"), minutesAgo: 180)
        // No request (a one-off command), a folder that is gone, and nine days idle.
        try write([owner("acct-work"), #"{"type":"attachment","cwd":"\#(folder)"}"#], to: project.appendingPathComponent("s-probe.jsonl"), minutesAgo: 20)
        try write([request("Clean up", cwd: home.path + "/code/gone")], to: project.appendingPathComponent("s-gone.jsonl"), minutesAgo: 30)
        try write([request("Old work", cwd: folder)], to: project.appendingPathComponent("s-old.jsonl"), minutesAgo: 9 * 24 * 60)
        // Codex, written half a minute ago by a session no launcher noted.
        let dayName = DateFormatter()
        dayName.dateFormat = "yyyy/MM/dd"
        let day = URL(fileURLWithPath: personal.configDir).appendingPathComponent("sessions/\(dayName.string(from: now))", isDirectory: true)
        try fm.createDirectory(at: day, withIntermediateDirectories: true)
        try write([#"{"type":"session_meta","payload":{"id":"c-live","cwd":"\#(folder)"}}"#,
                   #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<recommended_plugins>\nDropbox"}]}}"#,
                   #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Add the term list"}]}}"#],
                  to: day.appendingPathComponent("rollout-c-live.jsonl"), minutesAgo: 0.5)

        let running = [RunningSession(pid: 4242, profileId: "studio", startedAt: now.addingTimeInterval(-7200), cwd: folder + "/docs")]
        var cache = AgentSessions.Cache()
        let agents = AgentSessions.list(profiles: [work, studio, personal], running: running, paths: paths, now: now, cache: &cache)

        XCTAssertEqual(agents.map(\.session.title), ["Add the term list", "Translate the deck", "Fix the invite flow"])
        XCTAssertEqual(agents.map(\.session.tool), [.codex, .claude, .claude])
        XCTAssertEqual(agents.map(\.isActive), [true, true, false])
        XCTAssertEqual(agents.map(\.running?.pid), [nil, 4242, nil])
        XCTAssertEqual(agents.map(\.session.profileId), ["personal", "studio", "studio"])
        XCTAssertEqual(agents.map(\.project), ["app", "app", "app"])
        XCTAssertEqual(agents.map(\.session.sessionId), ["c-live", "s-run", "s-done"])

        // Asked again with nothing changed: the same list from what was kept, without the files.
        try fm.removeItem(at: paths.defaultClaudeJson)
        try "".write(to: project.appendingPathComponent("s-done.jsonl"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-180 * 60)], ofItemAtPath: project.appendingPathComponent("s-done.jsonl").path)
        XCTAssertEqual(AgentSessions.list(profiles: [work, studio, personal], running: running, paths: paths, now: now, cache: &cache), agents)
    }

    func testRedactorRemovesCommonSecrets() {
        let text = """
        export OPENAI_API_KEY=sk-proj-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        token: ghp_abcdefghijklmnopqrstuvwxyz0123456789
        google: AIzaSyD0123456789abcdefghijklmnopqrstuv
        npm: npm_abcdefghijklmnopqrstuvwxyz0123456789
        supabase: sbp_0123456789abcdefghijklmnop
        trigger: tr_prod_0123456789abcdef
        Authorization: Bearer abcdefghijklmnopqrstuvwxyz.0123456789
        -----BEGIN RSA PRIVATE KEY-----
        MIIEow
        -----END RSA PRIVATE KEY-----
        the word token in prose stays
        """
        let out = Redactor.redact(text)
        XCTAssertFalse(out.contains("sk-proj-AAAA"))
        XCTAssertFalse(out.contains("ghp_abcdefghij"))
        XCTAssertFalse(out.contains("AIzaSyD0123456789"))
        XCTAssertFalse(out.contains("npm_abcdefghij"))
        XCTAssertFalse(out.contains("sbp_0123456789"))
        XCTAssertFalse(out.contains("tr_prod_0123456789"))
        XCTAssertFalse(out.contains("abcdefghijklmnopqrstuvwxyz.0123456789"))
        XCTAssertFalse(out.contains("MIIEow"))
        XCTAssertTrue(out.contains("the word token in prose stays"))

        // Secrets that end up in a session title or fallback reason are also redacted in notes.
        let store = CSubStore(paths: paths)
        let record = HandoffRecord(
            id: "test-redaction",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            title: "Fix deploy with sk-ant-abcdefghijklmnopqrstuvwxyz0123",
            folder: home.path,
            fromTool: .claude,
            fromProfileId: nil,
            fromSessionId: nil,
            transcript: nil,
            toTool: .codex,
            toProfileId: "personal",
            note: .transcript,
            gitBranch: nil,
            snapshot: nil,
            fallbackReason: "Bearer abcdefghijklmnopqrstuvwxyz.0123456789 rejected"
        )
        var digest = HandoffDigest()
        digest.title = record.title
        let rendered = HandoffNote.render(record: record, digest: digest, written: nil, git: nil, store: store)
        XCTAssertFalse(rendered.contains("sk-ant-abcdefghijklmnopqrstuvwxyz0123"))
        XCTAssertFalse(rendered.contains("abcdefghijklmnopqrstuvwxyz.0123456789"))
    }
}
