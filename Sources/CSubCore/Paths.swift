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

    /// Who the official `agy login --status` said is signed in, and the Google account (e-mail and
    /// plan) of each Antigravity account. No tokens: `agy` keeps its sign-in in the Keychain.
    public var antigravityAccountsFile: URL { configDir.appendingPathComponent("antigravity-accounts.json") }

    /// `name` for Claude, `name-codex` and `name-antigravity` for the others: one file per tool.
    private func perTool(_ name: String, _ provider: Provider) -> URL {
        switch provider {
        case .claude: return configDir.appendingPathComponent(name)
        case .codex: return configDir.appendingPathComponent("\(name)-codex")
        case .antigravity: return configDir.appendingPathComponent("\(name)-antigravity")
        }
    }

    /// Project pins the launcher reads: `<folder>\t<profile id>\t<account folder>` per line.
    /// (Antigravity accounts are never pinned: `agy` has one sign-in for every project.)
    public func pinsFile(for provider: Provider) -> URL {
        perTool("pins", provider)
    }

    /// Where the rules moved pinned projects whose account ran out, for the launcher:
    /// `<folder>\t<account id>\t<its folder>\t<Fable account id>\t<its folder>` per line.
    public func pinRoutesFile(for provider: Provider) -> URL {
        perTool("pin-routes", provider)
    }

    /// One `<profile id>.jsonl` of usage readings per account, kept for two weeks. A folder of its
    /// own: the app watches `configDir`, and appending a reading must not wake it.
    public var historyDir: URL { configDir.appendingPathComponent("history", isDirectory: true) }

    /// The selected account of `provider`: `active`, `active-codex`, `active-antigravity`. For
    /// Antigravity it is the account `agy` is signed in as, as S8 last saw it.
    public func activeFile(for provider: Provider) -> URL {
        perTool("active", provider)
    }

    public func activeDirFile(for provider: Provider) -> URL {
        switch provider {
        case .claude: return activeDirFile
        case .codex: return configDir.appendingPathComponent("active-codex-dir")
        case .antigravity: return configDir.appendingPathComponent("active-antigravity-dir")
        }
    }

    public func ruleStateFile(for provider: Provider) -> URL {
        switch provider {
        case .claude: return ruleStateFile
        case .codex: return configDir.appendingPathComponent("rule-state-codex.json")
        case .antigravity: return configDir.appendingPathComponent("rule-state-antigravity.json")
        }
    }

    public func shimExecutable(for provider: Provider) -> URL {
        shimDir.appendingPathComponent(provider.binaryName)
    }

    /// The tool's own folder, used as is by the first account: `~/.claude` or `~/.codex`. Every
    /// Antigravity account uses `~/.gemini`, the one folder `agy` has.
    public func defaultDir(for provider: Provider) -> URL {
        switch provider {
        case .claude: return defaultClaudeDir
        case .codex: return defaultCodexDir
        case .antigravity: return defaultGeminiDir
        }
    }

    /// Where new account folders go. Antigravity accounts get none of their own.
    public func profilesRoot(for provider: Provider) -> URL {
        switch provider {
        case .claude: return profilesRoot
        case .codex: return codexProfilesRoot
        case .antigravity: return defaultGeminiDir
        }
    }

    public func isDefaultDir(_ dir: String, for provider: Provider) -> Bool {
        CSubPaths.canonicalPath(dir, home: homeDirectory) == CSubPaths.canonicalPath(defaultDir(for: provider).path, home: homeDirectory)
    }

    public var shimExecutable: URL { shimDir.appendingPathComponent("claude") }
    public var defaultCodexDir: URL { homeDirectory.appendingPathComponent(".codex", isDirectory: true) }
    /// The Antigravity CLI's folder (`~/.gemini/antigravity-cli` and its settings live in it).
    public var defaultGeminiDir: URL { homeDirectory.appendingPathComponent(".gemini", isDirectory: true) }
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
        guard provider.keepsAccountsInFolders else { return defaultDir(for: provider) }
        return profilesRoot(for: provider).appendingPathComponent(id, isDirectory: true)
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
