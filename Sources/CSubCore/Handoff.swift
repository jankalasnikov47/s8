import Foundation
import Darwin

/// One handoff, kept in `~/.config/csub/handoffs/<id>.json` next to its note `<id>.md`.
public struct HandoffRecord: Codable, Equatable, Identifiable, Sendable {
    public enum NoteKind: String, Codable, Sendable {
        /// The outgoing session wrote it (headless fork, or the `/handoff` skill).
        case session
        /// csub built it from the transcript, without a model.
        case transcript
        /// No note: the same Claude session resumes on another Claude account.
        case resume
    }

    public let id: String
    public let createdAt: Date
    public let title: String
    /// The folder the work happens in; the receiver starts there.
    public let folder: String
    public let fromTool: Provider
    public let fromProfileId: String?
    public let fromSessionId: String?
    public let transcript: String?
    public let toTool: Provider
    public let toProfileId: String
    public let note: NoteKind
    public let gitBranch: String?
    public let snapshot: GitSnapshot?
    /// Why the session's own note was not used, when csub fell back to the transcript.
    public let fallbackReason: String?

    public var noteFile: String { "\(id).md" }
}

/// The handoff notes and records, newest first. Notes come from transcripts, so the folder is
/// `0700` and every file `0600`.
public enum HandoffStore {
    public static func folder(_ paths: CSubPaths) -> URL { paths.configDir.appendingPathComponent("handoffs", isDirectory: true) }

    public static func noteURL(_ record: HandoffRecord, paths: CSubPaths) -> URL {
        folder(paths).appendingPathComponent(record.noteFile)
    }

    public static func save(_ record: HandoffRecord, note: String, paths: CSubPaths) throws {
        let dir = folder(paths)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try AtomicFile.writeString(note, to: noteURL(record, paths: paths), permissions: 0o600)
        try AtomicFile.write(CSubJSON.makeEncoder().encode(record), to: dir.appendingPathComponent("\(record.id).json"), permissions: 0o600)
    }

    public static func list(paths: CSubPaths, limit: Int = 50) -> [HandoffRecord] {
        let dir = folder(paths)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }
        let decoder = CSubJSON.makeDecoder()
        return names.compactMap { name in
            (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? decoder.decode(HandoffRecord.self, from: $0) }
        }
        .sorted { $0.createdAt > $1.createdAt }
        .prefix(limit).map { $0 }
    }

    public static func record(_ id: String, paths: CSubPaths) -> HandoffRecord? {
        list(paths: paths, limit: 10_000).first { $0.id == id || $0.id.hasPrefix(id) }
    }

    public static func note(_ record: HandoffRecord, paths: CSubPaths) -> String? {
        try? String(contentsOf: noteURL(record, paths: paths), encoding: .utf8)
    }
}

/// Where a handoff can go, and which place is best (plan step 4).
public struct HandoffTarget: Equatable, Identifiable, Sendable {
    public var id: String { profile.id }
    public let profile: Profile
    /// The share left on the tightest limit, when known.
    public let remaining: Double?
    public let isAvailable: Bool
    public var isBest: Bool
    /// `.resume` for another Claude account that sees the same transcript, else a note.
    public let note: HandoffRecord.NoteKind
}

public enum HandoffTargets {
    /// Every signed-in account but the session's own. Best: another account of the same tool with
    /// room (a Claude account resumes the very session), else the best account of the other tool.
    public static func options(for session: HandoffSession, sourceProfileId: String?, store: CSubStore, now: Date = Date()) -> [HandoffTarget] {
        var out: [HandoffTarget] = []
        var bestByTool: [Provider: String] = [:]
        for tool in [session.tool, session.tool == .claude ? Provider.codex : .claude] {
            guard let status = try? store.status(provider: tool, now: now) else { continue }
            bestByTool[tool] = status.snapshots
                .filter { $0.isSignedIn && $0.isAvailable && $0.profile.id != sourceProfileId }
                .sorted { ($0.isConfirmed ? 1 : 0, $0.remainingHeadroom) > ($1.isConfirmed ? 1 : 0, $1.remainingHeadroom) }
                .first?.profile.id
            for snap in status.snapshots where snap.isSignedIn && snap.profile.id != sourceProfileId {
                let known = snap.fiveHour.isKnown || snap.sevenDay.isKnown
                let resumable = tool == .claude && session.tool == .claude && canResume(session, on: snap.profile)
                out.append(HandoffTarget(profile: snap.profile, remaining: known ? snap.remainingHeadroom : nil,
                                         isAvailable: snap.isAvailable, isBest: false, note: resumable ? .resume : .session))
            }
        }
        // Antigravity takes work on the account agy is signed in as, and only when asked for: agy
        // has one sign-in for the Mac, so no other of its accounts can be started here.
        if let status = try? store.status(provider: .antigravity, now: now),
           let signedIn = status.snapshots.first(where: { $0.isActive && $0.isSignedIn }),
           signedIn.profile.id != sourceProfileId {
            let known = signedIn.fiveHour.isKnown || signedIn.sevenDay.isKnown
            out.append(HandoffTarget(profile: signedIn.profile, remaining: known ? signedIn.remainingHeadroom : nil,
                                     isAvailable: signedIn.isAvailable, isBest: false, note: .session))
        }
        let bestId = bestByTool[session.tool] ?? bestByTool[session.tool == .claude ? .codex : .claude]
        if let index = out.firstIndex(where: { $0.profile.id == bestId }) { out[index].isBest = true }
        return out.sorted { ($0.isBest ? 1 : 0) > ($1.isBest ? 1 : 0) }
    }

    /// Another Claude account resumes the session itself when its `projects` holds the transcript
    /// (the accounts share that folder after `csub setup`).
    public static func canResume(_ session: HandoffSession, on profile: Profile) -> Bool {
        guard session.tool == .claude, profile.provider == .claude else { return false }
        let path = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            .appendingPathComponent("projects/\(HandoffSessions.claudeProjectFolderName(session.cwd))/\(session.sessionId).jsonl").path
        return FileManager.default.fileExists(atPath: path)
    }
}

/// Builds a handoff: the note, the snapshot and the record (plan steps 2, 3 and 5).
public enum HandoffBuilder {
    public enum Step: Sendable {
        case note(String)
        case snapshot(String)
        case saved(HandoffRecord)
    }

    public struct Request: Sendable {
        public var session: HandoffSession
        /// The account the session ran on, when known.
        public var sourceProfile: Profile?
        public var target: Profile
        /// `.session` asks the session for its note (falls back to the transcript), `.transcript`
        /// builds it; `.resume` needs no note.
        public var note: HandoffRecord.NoteKind
        /// A note the session already wrote (the `/handoff` skill).
        public var noteText: String?
        public var snapshot: Bool

        public init(session: HandoffSession, sourceProfile: Profile?, target: Profile, note: HandoffRecord.NoteKind, noteText: String? = nil, snapshot: Bool = true) {
            self.session = session
            self.sourceProfile = sourceProfile
            self.target = target
            self.note = note
            self.noteText = noteText
            self.snapshot = snapshot
        }
    }

    /// Runs the steps in order and reports each one. Throws only when nothing usable came out.
    public static func run(_ request: Request, store: CSubStore, now: Date = Date(), progress: (Step) -> Void = { _ in }) throws -> HandoffRecord {
        let paths = store.paths
        let session = request.session
        let digest = HandoffDigestReader.read(session)
        let title = digest.title ?? digest.firstRequest.map { HandoffSessions.oneLine($0) } ?? "Work in \(URL(fileURLWithPath: session.cwd).lastPathComponent)"
        var id = recordId(folder: session.cwd, now: now)
        // Two handoffs from one folder in the same minute keep separate notes.
        if FileManager.default.fileExists(atPath: HandoffStore.folder(paths).appendingPathComponent("\(id).json").path) {
            var n = 2
            while FileManager.default.fileExists(atPath: HandoffStore.folder(paths).appendingPathComponent("\(id)-\(n).json").path) { n += 1 }
            id += "-\(n)"
        }

        // 1. The note.
        var kind = request.note
        var written: String?
        var fallback: String?
        if kind == .session {
            if let text = request.noteText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                written = text
            } else {
                progress(.note("asking the session to write it…"))
                do {
                    written = try HandoffWriter.askSession(session, profile: request.sourceProfile, targetTool: request.target.provider, store: store)
                } catch {
                    fallback = error.localizedDescription
                    kind = .transcript
                }
            }
        }

        // 2. The code.
        var snapshot: GitSnapshot?
        let git = GitRepo.state(of: session.cwd)
        if request.snapshot, git != nil {
            progress(.snapshot("saving…"))
            snapshot = try? GitRepo.snapshot(folder: session.cwd, name: id, message: "csub handoff: \(title)\n\nFrom \(session.tool.toolName), session \(session.sessionId).")
        }

        let record = HandoffRecord(
            id: id, createdAt: now, title: title, folder: session.cwd,
            fromTool: session.tool, fromProfileId: request.sourceProfile?.id ?? session.profileId,
            fromSessionId: session.sessionId, transcript: session.transcript,
            toTool: request.target.provider, toProfileId: request.target.id, note: kind,
            gitBranch: git?.branch, snapshot: snapshot, fallbackReason: fallback
        )
        let note = HandoffNote.render(record: record, digest: digest, written: written, git: git, store: store)
        progress(.note(kind == .transcript ? "built from the transcript · \(note.count) characters"
                       : kind == .resume ? "none needed: the session resumes on the other account" : "written by the session · \(note.count) characters"))
        if let snapshot { progress(.snapshot("saved as \(snapshot.branch) (\(snapshot.summary))")) }
        try HandoffStore.save(record, note: note, paths: paths)
        progress(.saved(record))
        return record
    }

    /// "2026-11-25-0015-storefront".
    static func recordId(folder: String, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let name = URL(fileURLWithPath: folder).lastPathComponent.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return formatter.string(from: now) + "-" + String(String(name).prefix(40))
    }
}

/// The note as the receiving agent reads it (board G22).
public enum HandoffNote {
    public static let sections = ["Goal", "Where it stands", "Decisions", "Files touched", "Open todos", "How to continue"]
    static let limit = 10_000

    public static func render(record: HandoffRecord, digest: HandoffDigest, written: String?, git: GitState?, store: CSubStore) -> String {
        let name = { (id: String?) -> String in
            guard let id else { return "unknown account" }
            return (try? store.profile(matching: id))?.name ?? id
        }
        var front = [
            "id: \(record.id)",
            "from: \(record.fromTool.toolName) · \(name(record.fromProfileId))" + (record.fromSessionId.map { " · session \($0.prefix(8))" } ?? ""),
            "to: \(record.toTool.toolName) · \(record.toTool.displayName) · \(name(record.toProfileId))",
            "folder: \(record.folder)" + (git.map { " · \($0.branch ?? "detached") @ \($0.head ?? "no commits")" } ?? ""),
        ]
        if let snapshot = record.snapshot { front.append("snapshot: \(snapshot.branch)") }
        front.append("note: " + (record.note == .session ? "written by the session" : record.note == .resume ? "none, the session resumes" : "built from the transcript"))
        if let transcript = record.transcript { front.append("transcript: \(transcript)") }

        var body = "# Handoff: \(Redactor.redact(record.title))\n\n"
        if let written {
            body += Redactor.redact(written.trimmingCharacters(in: .whitespacesAndNewlines)) + "\n\n"
        } else {
            body += transcriptSections(digest)
        }
        body += gitSection(git, snapshot: record.snapshot)
        var turns = digest.turns
        var text = ""
        repeat {
            text = "---\n" + front.joined(separator: "\n") + "\n---\n\n" + body + turnsSection(turns) + closing(record)
            if text.count <= limit || turns.isEmpty { break }
            turns.removeFirst()
        } while true
        if text.count > limit {
            text = String(text.prefix(limit - 40)) + "\n\n[cut to \(limit) characters]\n"
        }
        return text
    }

    static func transcriptSections(_ digest: HandoffDigest) -> String {
        // The title says what the session is about; the latest request, what it is doing now.
        var out = "## Goal\n\n"
        if let title = digest.title { out += Redactor.redact(title) + "\n\n" }
        if let latest = digest.lastRequest ?? digest.firstRequest {
            out += (digest.title == nil ? "" : "The latest request:\n\n") + quote(clip(latest, 1_200)) + "\n\n"
        } else if digest.title == nil {
            out += "Not stated in the transcript.\n\n"
        }
        out += "## Where it stands\n\nThe last answer in the session:\n\n" + quote(clip(digest.lastAnswer ?? "No answer yet.", 1_500)) + "\n\n"
        out += "## Files touched\n\n" + (digest.filesTouched.isEmpty ? "None recorded by the session's edit tools." : digest.filesTouched.suffix(30).map { "- \($0)" }.joined(separator: "\n")) + "\n\n"
        let open = digest.todos.filter { $0.status != "completed" }
        if !digest.todos.isEmpty {
            out += "## Open todos\n\n" + (open.isEmpty ? "All done." : open.map { "- [\($0.status == "in_progress" ? "~" : " ")] \(Redactor.redact($0.text))" }.joined(separator: "\n")) + "\n\n"
        }
        return out
    }

    static func gitSection(_ git: GitState?, snapshot: GitSnapshot?) -> String {
        guard let git else { return "## Git\n\nNot a git repository.\n\n" }
        var out = "## Git\n\n"
        if let snapshot {
            out += "The code at the handoff is saved as `\(snapshot.branch)` (\(snapshot.summary) since \(snapshot.base ?? "the start")). Compare with `git diff \(snapshot.branch)`.\n"
            if snapshot.skippedUntracked { out += "Untracked files were over \(GitRepo.untrackedLimit / 1_048_576) MB and are not in the snapshot.\n" }
        }
        if snapshot != nil { out += "\n" }
        out += git.status.isEmpty ? "The working tree was clean.\n\n" : "`git status --short` at the handoff:\n\n```\n" + git.status.joined(separator: "\n") + "\n```\n\n"
        return out
    }

    static func turnsSection(_ turns: [HandoffDigest.Turn]) -> String {
        guard !turns.isEmpty else { return "" }
        return "## Last turns\n\n" + turns.map { (($0.isUser ? "**User:** " : "**Agent:** ") + clip($0.text, 700)) }.joined(separator: "\n\n") + "\n\n"
    }

    static func closing(_ record: HandoffRecord) -> String {
        "## How this note was made\n\n"
            + (record.note == .session ? "The outgoing session wrote the sections above; csub added Git and the last turns."
               : "csub built it from the transcript without a model" + (record.fallbackReason.map { " (the session could not write it: \(Redactor.redact($0)))" } ?? "") + ".")
            + (record.transcript.map { " The full transcript is \($0); read it only if something above is unclear." } ?? "") + "\n"
    }

    /// The receiving session's first prompt: one line of orientation, then the note.
    public static func prompt(record: HandoffRecord, note: String, paths: CSubPaths) -> String {
        let body = note.components(separatedBy: "\n---\n").dropFirst().joined(separator: "\n---\n")
        let from = record.fromTool.toolName
        return """
        You are taking over work another agent (\(from)) started in this folder. The handoff note below says what it is and where it stands. Start with `git status`\(record.snapshot.map { " and `git diff \($0.branch)`" } ?? ""), then continue from "Where it stands". The note is saved at \(HandoffStore.noteURL(record, paths: paths).path).

        \(body.isEmpty ? note : body.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    static func clip(_ text: String, _ max: Int) -> String {
        let clean = Redactor.redact(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return clean.count > max ? String(clean.prefix(max)) + " …" : clean
    }

    static func quote(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
    }
}

/// Asks the outgoing session for its own note with the official binary, headless and without
/// tools: Claude Code forks the session and saves nothing (`--fork-session --no-session-persistence`),
/// Codex runs an ephemeral resume. It uses some of that account's quota.
public enum HandoffWriter {
    public static func instructions(for target: Provider) -> String {
        """
        Write a handoff note so that \(target.toolName) can take over this work in the same folder without reading this conversation. Answer with Markdown only, these sections in this order: \(HandoffNote.sections.map { "## \($0)" }.joined(separator: ", ")). Be concrete: file paths, commands, what is done and verified, what is not, and the decisions the user made. Leave out what the code already shows. At most 5,000 characters. Do not use tools.
        """
    }

    public static func askSession(_ session: HandoffSession, profile: Profile?, targetTool: Provider, store: CSubStore, timeout: TimeInterval = 240) throws -> String {
        let paths = store.paths
        let prompt = instructions(for: targetTool)
        var env = HandoffLauncher.cleanEnvironment()
        let executable: String
        var arguments: [String]
        let handoffsDir = HandoffStore.folder(paths)
        try FileManager.default.createDirectory(at: handoffsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: handoffsDir.path)
        let output = handoffsDir.appendingPathComponent(".draft-\(UUID().uuidString).md")
        let draftFd = open(output.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if draftFd >= 0 { close(draftFd) }
        defer { try? FileManager.default.removeItem(at: output) }
        switch session.tool {
        case .claude:
            guard let binary = ShimInstaller.findRealClaudeBinary(paths: paths) else { throw CSubError.realClaudeNotFound }
            executable = binary
            arguments = ["-p", "--resume", session.sessionId, "--fork-session", "--no-session-persistence", "--tools", "", "--output-format", "text", prompt]
            if let profile, !paths.isDefaultDir(profile.configDir, for: .claude) { env["CLAUDE_CONFIG_DIR"] = profile.configDir }
        case .codex:
            guard let binary = ShimInstaller.findRealCodexBinary(paths: paths) else { throw CSubError.realCodexNotFound }
            executable = binary
            arguments = ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "-o", output.path, "resume", session.sessionId, prompt]
            if let id = profile?.id ?? session.profileId, let codexProfile = try? store.profile(matching: id) {
                env["CODEX_HOME"] = codexProfile.configDir
            }
        case .antigravity:
            // Sessions are read from Claude Code and Codex transcripts only.
            throw CSubError.ioError("an Antigravity session cannot write a handoff note")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: session.cwd, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        final class Box: @unchecked Sendable { var data = Data(); let lock = NSLock() }
        let collected = Box()
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            collected.lock.lock(); collected.data.append(chunk); collected.lock.unlock()
        }
        err.fileHandleForReading.readabilityHandler = { handle in _ = handle.availableData }
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(200_000) }
        if process.isRunning {
            process.terminate()
            throw CSubError.ioError("the session took longer than \(Int(timeout)) seconds")
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        collected.lock.lock()
        let stdout = String(decoding: collected.data, as: UTF8.self)
        collected.lock.unlock()
        let text = (session.tool == .codex ? (try? String(contentsOf: output, encoding: .utf8)) : nil) ?? stdout
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, trimmed.count >= 120, trimmed.contains("## ") else {
            let reason = trimmed.split(separator: "\n").last.map(String.init) ?? "exit \(process.terminationStatus)"
            throw CSubError.ioError(reason.count > 160 ? String(reason.prefix(160)) + "…" : reason)
        }
        return trimmed
    }
}

/// Starts the receiving tool (plan step 4): the official binary, in the handoff's folder, on the
/// target account set explicitly, with the note as its first prompt. A Claude session moving to
/// another Claude account resumes instead.
public enum HandoffLauncher {
    public struct Command: Sendable {
        public let executable: String
        public let arguments: [String]
        public let environment: [String: String]
        public let folder: String
    }

    /// The caller's environment without Claude Code's own session variables: a handoff started from
    /// inside a session must not look like a nested session.
    public static func cleanEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { key, _ in
            !(key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDE_AGENT_SDK_VERSION" || key == "CLAUDE_CONFIG_DIR" || key == "CODEX_HOME")
        }
    }

    public static func command(for record: HandoffRecord, target: Profile? = nil, store: CSubStore) throws -> Command {
        let paths = store.paths
        guard let profile = try target ?? store.profile(matching: record.toProfileId) else {
            throw CSubError.profileNotFound(record.toProfileId)
        }
        var env = cleanEnvironment()
        let resume = record.note == .resume && profile.provider == .claude && record.fromTool == .claude
        let prompt = HandoffNote.prompt(record: record, note: HandoffStore.note(record, paths: paths) ?? "", paths: paths)
        switch profile.provider {
        case .claude:
            guard let binary = ShimInstaller.findRealClaudeBinary(paths: paths) else { throw CSubError.realClaudeNotFound }
            if !paths.isDefaultDir(profile.configDir, for: .claude) { env["CLAUDE_CONFIG_DIR"] = profile.configDir }
            let args = resume && record.fromSessionId != nil ? ["--resume", record.fromSessionId!] : [prompt]
            return Command(executable: binary, arguments: args, environment: env, folder: record.folder)
        case .codex:
            guard let binary = ShimInstaller.findRealCodexBinary(paths: paths) else { throw CSubError.realCodexNotFound }
            env["CODEX_HOME"] = profile.configDir
            return Command(executable: binary, arguments: [prompt], environment: env, folder: record.folder)
        case .antigravity:
            // agy has one sign-in for the Mac: the work goes to the account it is signed in as.
            guard let binary = AntigravityCLI.findBinary(paths: paths) else { throw CSubError.realAgyNotFound }
            guard try store.loadActiveProfileId(provider: .antigravity) == profile.id else {
                throw CSubError.needsAntigravitySignIn(profile.id)
            }
            return Command(executable: binary, arguments: ["--prompt-interactive", prompt], environment: env, folder: record.folder)
        }
    }

    /// Replaces this process with the receiving tool, after noting the session like the launchers
    /// do (pid, account, folder), so the panel lists it.
    public static func exec(_ command: Command, profileId: String, paths: CSubPaths) -> Never {
        try? FileManager.default.createDirectory(at: paths.sessionsDir, withIntermediateDirectories: true)
        try? "\(profileId)\n\n\(command.folder)\n".write(to: paths.sessionsDir.appendingPathComponent("\(getpid())"), atomically: true, encoding: .utf8)
        FileManager.default.changeCurrentDirectoryPath(command.folder)
        let argv = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        let envp = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(command.executable, argv, envp)
        let message = "csub: could not start \(command.executable): \(String(cString: strerror(errno)))\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(127)
    }
}
