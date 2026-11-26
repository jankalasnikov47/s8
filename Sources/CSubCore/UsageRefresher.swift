import Foundation

/// Keeps an account's reading from going stale while it works.
///
/// csub only reads what the tools save. Claude Code saves a usage reading in the account's
/// `.claude.json`, and a session in T3 Code does not always refresh it: once a pinned
/// session ran for 35 minutes on an account whose saved reading stayed 4.5 hours old. For such an
/// account csub runs the official `claude -p /usage`, exactly what typing `/usage` does: Claude
/// Code asks for the account's usage and saves it, and csub reads the saved reading as before.
/// No token is touched, nothing is parsed from the output, and it uses no model quota.
public enum UsageRefresher {
    /// A reading older than this is refreshed while a session runs on the account.
    public static let staleAfter: TimeInterval = 10 * 60
    /// Pressing Refresh asks again after this long.
    public static let manualInterval: TimeInterval = 60

    /// The Claude accounts to refresh now: with `everyAccount` (the Refresh button) all signed-in
    /// ones whose reading is older than a minute; otherwise only those with a session running and
    /// a reading older than `staleAfter`. `lastAttempt` keeps a failing account from being asked
    /// in a loop. ChatGPT accounts need none of this: Codex logs its limits with every turn.
    public static func due(
        snapshots: [ProfileSnapshot],
        runningByProfile: [String: Int],
        lastAttempt: [String: Date],
        now: Date,
        everyAccount: Bool = false
    ) -> [Profile] {
        let interval = everyAccount ? manualInterval : staleAfter
        return snapshots.filter { snapshot in
            guard snapshot.profile.provider == .claude, snapshot.isSignedIn else { return false }
            guard everyAccount || (runningByProfile[snapshot.profile.id] ?? 0) > 0 else { return false }
            if let read = snapshot.lastUpdatedAt, now.timeIntervalSince(read) < interval { return false }
            if let asked = lastAttempt[snapshot.profile.id], now.timeIntervalSince(asked) < interval { return false }
            return true
        }.map(\.profile)
    }

    /// Runs the official `claude -p /usage` for the account and reports whether Claude Code saved
    /// a newer reading. It starts no MCP servers, loads no settings (so no hooks) and saves no
    /// session; it runs in the home folder, which Claude Code already knows as a project.
    @discardableResult
    public static func refresh(_ profile: Profile, paths: CSubPaths, timeout: TimeInterval = 90) -> Bool {
        guard profile.provider == .claude, let binary = ShimInstaller.findRealClaudeBinary(paths: paths) else { return false }
        let folder = URL(fileURLWithPath: profile.configDir, isDirectory: true)
        let before = ClaudeSettingsManager.inspectCachedUsage(profileConfigDir: folder, paths: paths)?.updatedAt

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-p", "/usage", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"]
        var env = HandoffLauncher.cleanEnvironment()
        if !paths.isDefaultDir(profile.configDir, for: .claude) { env["CLAUDE_CONFIG_DIR"] = profile.configDir }
        process.environment = env
        process.currentDirectoryURL = paths.homeDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(200_000) }
        if process.isRunning { process.terminate() }

        let after = ClaudeSettingsManager.inspectCachedUsage(profileConfigDir: folder, paths: paths)?.updatedAt
        guard let after else { return false }
        return before.map { after > $0 } ?? true
    }
}
