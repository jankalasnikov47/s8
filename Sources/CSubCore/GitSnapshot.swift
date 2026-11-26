import Foundation

/// The repository at the moment of a handoff (plan: docs/plans/handoff.md, step 3).
public struct GitState: Codable, Equatable, Sendable {
    /// The top folder of the working tree.
    public var root: String
    /// The checked-out branch; nil on a detached HEAD.
    public var branch: String?
    /// Short commit id of HEAD; nil before the first commit.
    public var head: String?
    /// `git status --short`, at most 40 lines.
    public var status: [String]
}

/// The working tree saved as a commit on `handoff/<name>`, without touching it.
public struct GitSnapshot: Codable, Equatable, Sendable {
    public var branch: String
    public var commit: String
    /// The commit the snapshot sits on (HEAD at the time); nil before the first commit.
    public var base: String?
    /// `git diff --shortstat` from HEAD to the snapshot: "3 files changed, 40 insertions(+)".
    public var summary: String
    /// Untracked files were over the size limit and left out.
    public var skippedUntracked: Bool
}

public enum GitRepo {
    /// Untracked files above this total are left out of a snapshot.
    public static let untrackedLimit = 20 * 1024 * 1024

    struct Output {
        let status: Int32
        let out: String
        let err: String
        var ok: Bool { status == 0 }
        var line: String { out.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Runs git with hooks switched off (`core.hooksPath=/dev/null`): a handoff never runs the
    /// repository's hooks.
    @discardableResult
    static func git(_ arguments: [String], in folder: String, environment extra: [String: String] = [:]) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-c", "core.hooksPath=/dev/null"] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        for (key, value) in extra { env[key] = value }
        process.environment = env
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Output(status: -1, out: "", err: error.localizedDescription)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, out: String(decoding: outData, as: UTF8.self), err: String(decoding: errData, as: UTF8.self))
    }

    /// Nil when `folder` is not inside a git working tree.
    public static func state(of folder: String) -> GitState? {
        let top = git(["rev-parse", "--show-toplevel"], in: folder)
        guard top.ok, !top.line.isEmpty else { return nil }
        let branch = git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: folder)
        let head = git(["rev-parse", "--verify", "--quiet", "--short", "HEAD"], in: folder)
        let status = git(["status", "--short", "--untracked-files=normal"], in: folder)
        return GitState(
            root: top.line,
            branch: branch.ok && !branch.line.isEmpty ? branch.line : nil,
            head: head.ok && !head.line.isEmpty ? head.line : nil,
            status: Array(status.out.split(separator: "\n").map(String.init).prefix(40))
        )
    }

    /// Saves the working tree, untracked files included (`.gitignore` respected), as a commit on
    /// `refs/heads/handoff/<name>`. A temporary index is used, so the user's index, working tree,
    /// HEAD and stash stay exactly as they were; `commit-tree` runs no hooks; nothing is pushed.
    public static func snapshot(folder: String, name: String, message: String) throws -> GitSnapshot {
        let top = git(["rev-parse", "--show-toplevel"], in: folder)
        guard top.ok, !top.line.isEmpty else { throw CSubError.ioError("\(folder) is not in a git repository.") }
        let root = top.line
        let headOut = git(["rev-parse", "--verify", "--quiet", "HEAD"], in: root)
        let head = headOut.ok && !headOut.line.isEmpty ? headOut.line : nil

        let index = FileManager.default.temporaryDirectory.appendingPathComponent("csub-handoff-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        let env = ["GIT_INDEX_FILE": index.path]

        if let head {
            let read = git(["read-tree", head], in: root, environment: env)
            guard read.ok else { throw CSubError.ioError("git read-tree failed: \(read.err)") }
        }
        // Untracked files count only up to a size: a stray build folder should not end up in the snapshot.
        let untracked = git(["ls-files", "--others", "--exclude-standard", "-z"], in: root)
        let untrackedBytes = untracked.out.split(separator: "\0").reduce(0) { total, path in
            let size = (try? FileManager.default.attributesOfItem(atPath: root + "/" + path))?[.size] as? Int ?? 0
            return total + size
        }
        let skip = untrackedBytes > untrackedLimit
        let add = git(["add", skip ? "-u" : "-A", "--", "."], in: root, environment: env)
        guard add.ok else { throw CSubError.ioError("git add failed: \(add.err)") }
        let tree = git(["write-tree"], in: root, environment: env)
        guard tree.ok, !tree.line.isEmpty else { throw CSubError.ioError("git write-tree failed: \(tree.err)") }

        var commitArgs = ["commit-tree", tree.line, "-m", message]
        if let head { commitArgs += ["-p", head] }
        var commit = git(commitArgs, in: root, environment: env)
        if !commit.ok {
            // No user.name / user.email configured: sign the snapshot as csub.
            commit = git(commitArgs, in: root, environment: env.merging([
                "GIT_AUTHOR_NAME": "csub handoff", "GIT_AUTHOR_EMAIL": "csub@localhost",
                "GIT_COMMITTER_NAME": "csub handoff", "GIT_COMMITTER_EMAIL": "csub@localhost",
            ]) { _, new in new })
        }
        guard commit.ok, !commit.line.isEmpty else { throw CSubError.ioError("git commit-tree failed: \(commit.err)") }

        var branch = "handoff/\(name)"
        var suffix = 2
        while git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: root).ok {
            branch = "handoff/\(name)-\(suffix)"
            suffix += 1
        }
        let ref = git(["update-ref", "refs/heads/\(branch)", commit.line], in: root)
        guard ref.ok else { throw CSubError.ioError("git update-ref failed: \(ref.err)") }

        let stat = head.map { git(["diff", "--shortstat", $0, commit.line], in: root).line } ?? "first commit"
        return GitSnapshot(
            branch: branch,
            commit: String(commit.line.prefix(12)),
            base: head.map { String($0.prefix(7)) },
            summary: stat.isEmpty ? "no changes since \(head.map { String($0.prefix(7)) } ?? "HEAD")" : stat,
            skippedUntracked: skip
        )
    }
}
