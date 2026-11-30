import Foundation

public struct CSubPaths: Equatable, Sendable {
    public let homeDirectory: URL
    public let configDir: URL
    public let profilesRoot: URL
    /// Folders of OpenAI (Codex) accounts other than `~/.codex`.
    public let codexProfilesRoot: URL
    public let shimDir: URL

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        configDir: URL? = nil,
        profilesRoot: URL? = nil,
        codexProfilesRoot: URL? = nil,
        shimDir: URL? = nil
    ) {
        let stdHome = homeDirectory.standardizedFileURL
        self.homeDirectory = stdHome
        self.configDir = (configDir ?? stdHome.appendingPathComponent(".config/csub", isDirectory: true)).standardizedFileURL
        self.profilesRoot = (profilesRoot ?? stdHome.appendingPathComponent(".claude-profiles", isDirectory: true)).standardizedFileURL
        self.codexProfilesRoot = (codexProfilesRoot ?? stdHome.appendingPathComponent(".codex-profiles", isDirectory: true)).standardizedFileURL
        self.shimDir = (shimDir ?? stdHome.appendingPathComponent(".local/share/csub/bin", isDirectory: true)).standardizedFileURL
    }

    public static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> CSubPaths {
        // CSUB_HOME points everything at another home directory: fixtures for tests and design checks.
        let home = environment["CSUB_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let configDir = environment["CSUB_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: expandTilde($0, home: home), isDirectory: true) }
        let profilesRoot = environment["CSUB_PROFILES_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: expandTilde($0, home: home), isDirectory: true) }
        let shimDir = environment["CSUB_SHIM_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: expandTilde($0, home: home), isDirectory: true) }
        return CSubPaths(
            homeDirectory: home,
            configDir: configDir,
            profilesRoot: profilesRoot,
            shimDir: shimDir
        )
    }

    public var profilesFile: URL { configDir.appendingPathComponent("profiles.json") }
    /// The selected Claude account. Each provider has its own file: see `activeFile(for:)`.
    public var activeFile: URL { configDir.appendingPathComponent("active") }
    public var usageFile: URL { configDir.appendingPathComponent("usage.json") }
    public var usageLockFile: URL { configDir.appendingPathComponent(".usage.lock") }
    /// Config dir of the active profile, written next to `active` so the shim needs no lookup.
    public var activeDirFile: URL { configDir.appendingPathComponent("active-dir") }
    /// Optional Claude account override used for Fable sessions when the active account is out of Fable
    /// while its regular quota remains. Empty or absent means Fable uses `active`.
    public var activeFableFile: URL { configDir.appendingPathComponent("active-fable") }
    /// Config dir of `active-fable`, written first so the shim never reads a new id with an old folder.
    public var activeFableDirFile: URL { configDir.appendingPathComponent("active-fable-dir") }
    /// One file per `claude` process the shim started: named by pid, holding the profile id.
    public var sessionsDir: URL { configDir.appendingPathComponent("sessions", isDirectory: true) }
    public var rulesFile: URL { configDir.appendingPathComponent("rules.json") }
    public var ruleStateFile: URL { configDir.appendingPathComponent("rule-state.json") }
    public var rulesLockFile: URL { configDir.appendingPathComponent(".rules.lock") }
    /// Present while csub is off (`CSubStore.isOff`); the launchers check for it.
    public var offFile: URL { configDir.appendingPathComponent("off") }
    /// MCP sign-ins `csub mcp login` completed: `{profileId: {server: date}}`. Names only.
    public var mcpLoginsFile: URL { configDir.appendingPathComponent("mcp-logins.json") }

    /// The OpenAI account details the official `codex app-server` reported: e-mail and plan, no tokens.
    public var codexAccountsFile: URL { configDir.appendingPathComponent("codex-accounts.json") }

    /// Project pins the launcher reads: `<folder>\t<profile id>\t<account folder>` per line.
    public func pinsFile(for provider: Provider) -> URL {
        configDir.appendingPathComponent(provider == .claude ? "pins" : "pins-codex")
    }

    /// Where the rules moved pinned projects whose account ran out, for the launcher:
    /// `<folder>\t<account id>\t<its folder>\t<Fable account id>\t<its folder>` per line.
    public func pinRoutesFile(for provider: Provider) -> URL {
        configDir.appendingPathComponent(provider == .claude ? "pin-routes" : "pin-routes-codex")
    }

    /// One `<profile id>.jsonl` of usage readings per account, kept for two weeks. A folder of its
    /// own: the app watches `configDir`, and appending a reading must not wake it.
    public var historyDir: URL { configDir.appendingPathComponent("history", isDirectory: true) }

    public func activeFile(for provider: Provider) -> URL {
        provider == .claude ? activeFile : configDir.appendingPathComponent("active-codex")
    }

    public func activeDirFile(for provider: Provider) -> URL {
        provider == .claude ? activeDirFile : configDir.appendingPathComponent("active-codex-dir")
    }

    public func ruleStateFile(for provider: Provider) -> URL {
        provider == .claude ? ruleStateFile : configDir.appendingPathComponent("rule-state-codex.json")
    }

    public func shimExecutable(for provider: Provider) -> URL {
        shimDir.appendingPathComponent(provider.binaryName)
    }

    /// The tool's own folder, used as is by the first account: `~/.claude` or `~/.codex`.
    public func defaultDir(for provider: Provider) -> URL {
        provider == .claude ? defaultClaudeDir : defaultCodexDir
    }

    public func profilesRoot(for provider: Provider) -> URL {
        provider == .claude ? profilesRoot : codexProfilesRoot
    }

    public func isDefaultDir(_ dir: String, for provider: Provider) -> Bool {
        CSubPaths.canonicalPath(dir, home: homeDirectory) == CSubPaths.canonicalPath(defaultDir(for: provider).path, home: homeDirectory)
    }

    public var shimExecutable: URL { shimDir.appendingPathComponent("claude") }
    public var defaultCodexDir: URL { homeDirectory.appendingPathComponent(".codex", isDirectory: true) }
    public var defaultClaudeDir: URL { homeDirectory.appendingPathComponent(".claude", isDirectory: true) }
    public var defaultClaudeJson: URL { homeDirectory.appendingPathComponent(".claude.json") }
    public var t3SettingsFile: URL { homeDirectory.appendingPathComponent(".t3/userdata/settings.json") }
    /// zsh startup files that get the PATH line putting the shim ahead of the real `claude`.
    public var shellStartupFiles: [URL] {
        [homeDirectory.appendingPathComponent(".zprofile"), homeDirectory.appendingPathComponent(".zshrc")]
    }

    public func isDefaultClaudeDir(_ dir: String) -> Bool {
        CSubPaths.canonicalPath(dir, home: homeDirectory) == CSubPaths.canonicalPath(defaultClaudeDir.path, home: homeDirectory)
    }

    public func defaultProfileDir(for id: String, provider: Provider = .claude) -> URL {
        profilesRoot(for: provider).appendingPathComponent(id, isDirectory: true)
    }

    public static func expandTilde(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        if path == "~" {
            return home.path
        }
        if path.hasPrefix("~/") {
            return home.path + "/" + String(path.dropFirst(2))
        }
        return path
    }

    public static func canonicalPath(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let expanded = expandTilde(path, home: home)
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        return url.resolvingSymlinksInPath().path
    }
}
