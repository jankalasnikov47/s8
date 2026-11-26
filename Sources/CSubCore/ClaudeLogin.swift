import Foundation

/// Whether an account's Claude Code login still works, as the official `claude auth status`
/// reports it.
///
/// `.claude.json` keeps naming the account after its login is gone: when Anthropic refuses the
/// refresh token, Claude Code blanks the stored token but leaves the account record, and every
/// session on that folder then fails with "OAuth session expired and could not be refreshed".
/// Only Claude Code can tell, so csub asks it; csub reads its answer
/// (`loggedIn`), never the login itself.
public enum ClaudeLogin {
    /// `loggedIn` as `claude auth status` reports it for the account's folder; nil when it could
    /// not be asked or did not answer.
    public static func isLoggedIn(_ profile: Profile, paths: CSubPaths, timeout: TimeInterval = 20) -> Bool? {
        guard profile.provider == .claude, let binary = ShimInstaller.findRealClaudeBinary(paths: paths) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["auth", "status"]
        // A csub run inside a session inherits that session's CLAUDE_CONFIG_DIR; cleanEnvironment
        // drops it, so ~/.claude is asked as itself.
        var env = HandoffLauncher.cleanEnvironment()
        if !paths.isDefaultDir(profile.configDir, for: .claude) { env["CLAUDE_CONFIG_DIR"] = profile.configDir }
        process.environment = env
        process.currentDirectoryURL = paths.homeDirectory
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return loggedIn(fromStatusOutput: data)
    }

    /// The `loggedIn` field of `claude auth status` output (JSON unless `--text` is given).
    static func loggedIn(fromStatusOutput data: Data) -> Bool? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return root["loggedIn"] as? Bool
    }

    /// The ids of the Claude accounts Claude Code reports signed out, asked side by side.
    public static func signedOut(_ profiles: [Profile], paths: CSubPaths) -> Set<String> {
        let claude = profiles.filter { $0.provider == .claude }
        guard !claude.isEmpty else { return [] }
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var ids: Set<String> = []
            func insert(_ id: String) {
                lock.lock()
                ids.insert(id)
                lock.unlock()
            }
        }
        let collector = Collector()
        DispatchQueue.concurrentPerform(iterations: claude.count) { i in
            if isLoggedIn(claude[i], paths: paths) == false {
                collector.insert(claude[i].id)
            }
        }
        return collector.ids
    }
}
