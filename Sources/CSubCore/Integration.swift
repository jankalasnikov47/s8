import Foundation

/// Connects the switcher to the places that start `claude`, so a switch is actually read.
///
/// Writing `~/.config/csub/active` changes nothing by itself: Terminal and T3 Code must start
/// Claude through the shim, and every account folder must see the same sessions and settings,
/// or a resumed session cannot be found after a switch.
public enum Integration {
    public static let pathBlockBegin = "# >>> csub claude shim >>>"
    public static let pathBlockEnd = "# <<< csub claude shim <<<"

    /// Folders every account shares with `~/.claude`. `projects` holds the session transcripts
    /// `claude --resume` and T3 Code read, so it has to be the same folder for all accounts.
    public static let sharedDirectories = [
        "projects", "skills", "plugins", "agents", "commands", "hooks", "plans", "todos", "tasks", "file-history",
    ]
    /// Files every account shares. Account identity stays per folder: `.claude.json` and the
    /// credentials Claude Code keeps for that folder are never linked or copied.
    public static let sharedFiles = ["settings.json", "CLAUDE.md", "keybindings.json", "history.jsonl"]

    /// What every OpenAI account shares with `~/.codex`: settings (with the MCP servers), skills,
    /// plugins, prompts and instructions. Each account keeps its own login (`auth.json`), its own
    /// `sessions` (the logs its usage is read from) and Codex's databases.
    public static let codexSharedDirectories = ["skills", "plugins", "prompts", "rules"]
    public static let codexSharedFiles = ["config.toml", "AGENTS.md", "hooks.json", "history.jsonl"]

    public struct Status: Codable, Equatable, Sendable {
        public let shimInstalled: Bool
        /// Shell startup files without the PATH line, as `~/.zshrc`-style labels.
        public let shellFilesMissingPath: [String]
        /// T3 Code Claude instances that start the real binary directly.
        public let t3CodeInstancesBypassingShim: [String]
        /// Profile ids whose folder does not share sessions and settings with `~/.claude`.
        public let profilesNotSharing: [String]
        /// Claude accounts exist; the Claude checks only count then.
        public let hasClaudeAccounts: Bool
        /// OpenAI accounts exist; the checks below only count then.
        public let hasCodexAccounts: Bool
        public let codexShimInstalled: Bool
        /// T3 Code Codex instances that start the real binary directly.
        public let t3CodexInstancesBypassingShim: [String]
        /// T3 Code Codex instances T3 Code installs and signs in itself: they cannot be switched.
        public let t3CodexManagedInstances: [String]
        /// OpenAI profile ids whose folder does not share settings with `~/.codex`.
        public let codexProfilesNotSharing: [String]

        public var isConnected: Bool {
            isConnected(for: .claude) && isConnected(for: .codex)
        }

        public func isConnected(for provider: Provider) -> Bool {
            problems(for: provider).isEmpty
        }

        public var problems: [String] {
            problems(for: .claude) + problems(for: .codex)
        }

        /// One sentence per thing that keeps a switch from applying.
        public func problems(for provider: Provider) -> [String] {
            // Nothing to connect: a switch signs agy itself in again, for every session.
            if provider == .antigravity {
                return []
            }
            if provider == .codex {
                guard hasCodexAccounts else { return [] }
                var out: [String] = []
                if !codexShimInstalled {
                    out.append("The switcher's codex launcher is not installed.")
                }
                if !shellFilesMissingPath.isEmpty {
                    out.append("Terminal starts Codex directly (no PATH line in \(shellFilesMissingPath.joined(separator: ", "))).")
                }
                if !t3CodexInstancesBypassingShim.isEmpty {
                    out.append("T3 Code starts Codex directly.")
                }
                if !codexProfilesNotSharing.isEmpty {
                    out.append("\(codexProfilesNotSharing.joined(separator: ", ")) does not share settings with ~/.codex.")
                }
                return out
            }
            guard hasClaudeAccounts else { return [] }
            var out: [String] = []
            if !shimInstalled {
                out.append("The switcher's claude launcher is not installed.")
            }
            if !shellFilesMissingPath.isEmpty {
                out.append("Terminal starts Claude directly (no PATH line in \(shellFilesMissingPath.joined(separator: ", "))).")
            }
            if !t3CodeInstancesBypassingShim.isEmpty {
                out.append("T3 Code starts Claude directly.")
            }
            if !profilesNotSharing.isEmpty {
                out.append("\(profilesNotSharing.joined(separator: ", ")) does not share sessions and settings with ~/.claude.")
            }
            return out
        }
    }

    // MARK: - Status

    /// `profiles`: every account, of both providers.
    public static func status(paths: CSubPaths = .live(), profiles: [Profile]) -> Status {
        func installed(_ url: URL) -> Bool {
            FileManager.default.isExecutableFile(atPath: url.path) && ShimInstaller.isShimFile(at: url.path)
        }
        let missing = paths.shellStartupFiles.filter { !shellFileHasPathLine($0, paths: paths) }.map { label($0, paths: paths) }

        func notSharing(_ provider: Provider) -> [String] {
            profiles
                .filter { $0.provider == provider }
                .filter { !isSharing(profileConfigDir: URL(fileURLWithPath: $0.configDir, isDirectory: true), provider: provider, paths: paths) }
                .map(\.id)
        }
        let codex = t3CodexInstances(paths: paths)
        let codexShim = CSubPaths.canonicalPath(paths.shimExecutable(for: .codex).path, home: paths.homeDirectory)

        return Status(
            shimInstalled: installed(paths.shimExecutable),
            shellFilesMissingPath: missing,
            t3CodeInstancesBypassingShim: t3InstancesBypassingShim(paths: paths),
            profilesNotSharing: notSharing(.claude),
            hasClaudeAccounts: profiles.contains { $0.provider == .claude },
            hasCodexAccounts: profiles.contains { $0.provider == .codex },
            codexShimInstalled: installed(paths.shimExecutable(for: .codex)),
            t3CodexInstancesBypassingShim: codex
                .filter { !$0.managed && !$0.pinned && $0.binaryPath.map { CSubPaths.canonicalPath($0, home: paths.homeDirectory) } != codexShim }
                .map(\.key),
            t3CodexManagedInstances: codex.filter(\.managed).map(\.key),
            codexProfilesNotSharing: notSharing(.codex)
        )
    }

    // MARK: - Connect

    /// Does everything `status` checks for and returns one line per step, for the CLI and the app.
    @discardableResult
    public static func connect(store: CSubStore, csubExecutablePath: String) throws -> [String] {
        let paths = store.paths
        var steps: [String] = []

        try ShimInstaller.installShim(paths: paths, csubExecutablePath: csubExecutablePath)
        steps.append("Launcher installed at \(paths.shimExecutable.path)")
        try ShimInstaller.installCodexShim(paths: paths)
        steps.append("Codex launcher installed at \(paths.shimExecutable(for: .codex).path)")

        let profiles = try store.loadProfiles().profiles
        for profile in profiles where profile.provider.keepsAccountsInFolders {
            let dir = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let report = try linkSharedItems(profileConfigDir: dir, provider: profile.provider, paths: paths)
            let home = profile.provider == .claude ? "~/.claude" : "~/.codex"
            if !report.linked.isEmpty {
                steps.append("\(profile.id): now shares \(report.linked.joined(separator: ", ")) with \(home)")
            }
            if !report.setAside.isEmpty {
                steps.append("\(profile.id): kept its old \(report.setAside.joined(separator: ", ")) as *.before-csub")
            }
            if !report.kept.isEmpty {
                steps.append("\(profile.id): left its own \(report.kept.joined(separator: ", ")) in place (not empty)")
            }

            guard profile.provider == .claude else { continue }
            let wired = try ClaudeSettingsManager.wireStatusLine(
                profileId: profile.id,
                profileConfigDir: dir,
                csubExecutablePath: csubExecutablePath
            )
            if let chained = wired.previousChainedCommand {
                try store.updateChainedStatusLine(profileId: profile.id, command: chained)
            }
        }

        // Older versions wrote only `active`; the launcher reads the folder from `active-dir`.
        for provider in Provider.allCases where provider.keepsAccountsInFolders {
            if let active = try store.loadActiveProfileId(provider: provider), profiles.contains(where: { $0.id == active }) {
                try store.saveActiveProfileId(active)
            }
        }

        for file in paths.shellStartupFiles {
            let changed = try ensureShellPathLine(in: file, paths: paths)
            steps.append("\(label(file, paths: paths)): PATH line \(changed ? "added" : "already there")")
        }

        // T3 Code reloads its settings the moment the file changes, so this edit comes last:
        // by now every account folder is linked and the launcher knows the active one.
        let t3Changed = try pointT3CodeAtShim(paths: paths)
        if !t3Changed.isEmpty {
            steps.append("T3 Code now starts Claude through the launcher (\(t3Changed.joined(separator: ", "))); restart T3 Code if a new thread still uses the old account")
        } else if FileManager.default.fileExists(atPath: paths.t3SettingsFile.path) {
            steps.append("T3 Code: already uses the launcher")
        }
        if profiles.contains(where: { $0.provider == .codex }) {
            let codexChanged = try pointT3CodexAtShim(paths: paths)
            if !codexChanged.isEmpty {
                steps.append("T3 Code now starts Codex through the launcher (\(codexChanged.joined(separator: ", ")))")
            }
            let managed = t3CodexInstances(paths: paths).filter(\.managed).map(\.key)
            if !managed.isEmpty {
                steps.append("T3 Code: Codex (\(managed.joined(separator: ", "))) is installed and signed in by T3 Code itself, so it keeps its own account")
            }
        }
        return steps
    }

    // MARK: - Shell PATH

    static func pathLine(paths: CSubPaths) -> String {
        let home = paths.homeDirectory.path
        let shimDir = paths.shimDir.path
        let shown = shimDir.hasPrefix(home + "/") ? "$HOME" + shimDir.dropFirst(home.count) : shimDir
        return "export PATH=\"\(shown):$PATH\""
    }

    static func shellFileHasPathLine(_ file: URL, paths: CSubPaths) -> Bool {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return text.contains(pathBlockBegin) && text.contains(pathLine(paths: paths))
    }

    /// Appends the PATH block at the end of the file, where it wins over earlier PATH lines.
    /// Returns false when the block is already there.
    @discardableResult
    static func ensureShellPathLine(in file: URL, paths: CSubPaths) throws -> Bool {
        if shellFileHasPathLine(file, paths: paths) { return false }

        // A dotfile may be a symlink into a dotfiles repo: write through it, never over it.
        let target = file.resolvingSymlinksInPath()
        var text = (try? String(contentsOf: target, encoding: .utf8)) ?? ""

        // A block for another shim location: replace it instead of stacking a second one.
        if let begin = text.range(of: pathBlockBegin), let end = text.range(of: pathBlockEnd, range: begin.upperBound..<text.endIndex) {
            var upper = end.upperBound
            if upper < text.endIndex, text[upper] == "\n" { upper = text.index(after: upper) }
            text.removeSubrange(begin.lowerBound..<upper)
        }

        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        if !text.isEmpty { text += "\n" }
        text += "\(pathBlockBegin)\n# Start `claude` through csub so the selected subscription applies.\n\(pathLine(paths: paths))\n\(pathBlockEnd)\n"

        try AtomicFile.writeString(text, to: target, permissions: existingPermissions(of: target) ?? 0o644)
        return true
    }

    // MARK: - T3 Code

    /// Claude instances in T3 Code's settings: `(key, binaryPath, pinnedHome)`.
    private static func t3ClaudeInstances(paths: CSubPaths) -> [(key: String, binaryPath: String?, pinned: Bool)] {
        guard let data = try? Data(contentsOf: paths.t3SettingsFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = root["providerInstances"] as? [String: Any] else {
            return []
        }
        return instances.keys.sorted().compactMap { key in
            guard let instance = instances[key] as? [String: Any],
                  instance["driver"] as? String == "claudeAgent" else {
                return nil
            }
            let config = instance["config"] as? [String: Any]
            let home = (config?["homePath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (key, config?["binaryPath"] as? String, !home.isEmpty)
        }
    }

    /// An instance with its own `homePath` is pinned to one account on purpose and is left alone.
    static func t3InstancesBypassingShim(paths: CSubPaths) -> [String] {
        let shim = CSubPaths.canonicalPath(paths.shimExecutable.path, home: paths.homeDirectory)
        return t3ClaudeInstances(paths: paths)
            .filter { !$0.pinned && $0.binaryPath.map { CSubPaths.canonicalPath($0, home: paths.homeDirectory) } != shim }
            .map(\.key)
    }

    /// Codex instances in T3 Code's settings. `managed`: T3 Code installs Codex and signs it in
    /// itself (`setupMode: "managed"`); `pinned`: the instance has its own `CODEX_HOME`.
    private static func t3CodexInstances(paths: CSubPaths) -> [(key: String, binaryPath: String?, managed: Bool, pinned: Bool)] {
        guard let data = try? Data(contentsOf: paths.t3SettingsFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = root["providerInstances"] as? [String: Any] else {
            return []
        }
        return instances.keys.sorted().compactMap { key in
            guard let instance = instances[key] as? [String: Any],
                  instance["driver"] as? String == "codex" else {
                return nil
            }
            let config = instance["config"] as? [String: Any]
            let set = { (field: String) -> Bool in !((config?[field] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty }
            return (key, config?["binaryPath"] as? String, config?["setupMode"] as? String == "managed", set("homePath") || set("shadowHomePath"))
        }
    }

    /// Sets `binaryPath` of every Codex instance that runs the user's own Codex (not T3-managed,
    /// no own `CODEX_HOME`) to the codex launcher. Returns the changed keys.
    @discardableResult
    static func pointT3CodexAtShim(paths: CSubPaths) throws -> [String] {
        let shim = CSubPaths.canonicalPath(paths.shimExecutable(for: .codex).path, home: paths.homeDirectory)
        let bypassing = t3CodexInstances(paths: paths)
            .filter { !$0.managed && !$0.pinned && $0.binaryPath.map { CSubPaths.canonicalPath($0, home: paths.homeDirectory) } != shim }
            .map(\.key)
        return try setT3BinaryPath(paths.shimExecutable(for: .codex).path, for: bypassing, paths: paths)
    }

    /// Sets `binaryPath` of every unpinned Claude instance to the shim. Returns the changed keys.
    @discardableResult
    static func pointT3CodeAtShim(paths: CSubPaths) throws -> [String] {
        try setT3BinaryPath(paths.shimExecutable.path, for: t3InstancesBypassingShim(paths: paths), paths: paths)
    }

    private static func setT3BinaryPath(_ binaryPath: String, for keys: [String], paths: CSubPaths) throws -> [String] {
        let bypassing = keys
        guard !bypassing.isEmpty else { return [] }

        let target = paths.t3SettingsFile.resolvingSymlinksInPath()
        let data = try Data(contentsOf: target)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var instances = root["providerInstances"] as? [String: Any] else {
            throw CSubError.invalidJSON("Expected a JSON object with providerInstances in \(target.path)")
        }
        for key in bypassing {
            guard var instance = instances[key] as? [String: Any] else { continue }
            var config = (instance["config"] as? [String: Any]) ?? [:]
            config["binaryPath"] = binaryPath
            instance["config"] = config
            instances[key] = instance
        }
        root["providerInstances"] = instances

        let backup = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".before-csub")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.copyItem(at: target, to: backup)
        }
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes])
        try AtomicFile.write(out + Data("\n".utf8), to: target, permissions: existingPermissions(of: target) ?? 0o644)
        return bypassing
    }

    // MARK: - Shared folders

    public struct LinkReport: Equatable, Sendable {
        public var linked: [String] = []
        /// Real files moved to `<name>.before-csub` to make room for the link.
        public var setAside: [String] = []
        /// Non-empty real folders left untouched.
        public var kept: [String] = []
    }

    static func isSharing(profileConfigDir: URL, provider: Provider = .claude, paths: CSubPaths) -> Bool {
        if !provider.keepsAccountsInFolders || paths.isDefaultDir(profileConfigDir.path, for: provider) { return true }
        let markers = provider == .claude ? ["projects", "settings.json"] : ["config.toml", "skills"]
        return markers.allSatisfy { name in
            CSubPaths.canonicalPath(profileConfigDir.appendingPathComponent(name).path, home: paths.homeDirectory)
                == CSubPaths.canonicalPath(paths.defaultDir(for: provider).appendingPathComponent(name).path, home: paths.homeDirectory)
        }
    }

    /// Symlinks the shared folders and files of `profileConfigDir` to `~/.claude` (or `~/.codex`).
    /// Never deletes content: a real file is set aside, a non-empty real folder is left in place.
    @discardableResult
    public static func linkSharedItems(profileConfigDir: URL, provider: Provider = .claude, paths: CSubPaths = .live()) throws -> LinkReport {
        var report = LinkReport()
        if !provider.keepsAccountsInFolders || paths.isDefaultDir(profileConfigDir.path, for: provider) { return report }
        let sourceRoot = paths.defaultDir(for: provider)

        let fm = FileManager.default
        try fm.createDirectory(at: profileConfigDir, withIntermediateDirectories: true)

        func link(_ name: String, isDirectory: Bool) throws {
            let source = sourceRoot.appendingPathComponent(name)
            let dest = profileConfigDir.appendingPathComponent(name)

            if (try? fm.destinationOfSymbolicLink(atPath: dest.path)) != nil {
                return // already a link (ours, or one the user made on purpose)
            }
            if fm.fileExists(atPath: dest.path) {
                if isDirectory {
                    guard ((try? fm.contentsOfDirectory(atPath: dest.path)) ?? []).isEmpty else {
                        report.kept.append(name)
                        return
                    }
                    try fm.removeItem(at: dest)
                } else {
                    var aside = profileConfigDir.appendingPathComponent("\(name).before-csub")
                    if fm.fileExists(atPath: aside.path) {
                        aside = profileConfigDir.appendingPathComponent("\(name).before-csub.\(Int(Date().timeIntervalSince1970))")
                    }
                    try fm.moveItem(at: dest, to: aside)
                    report.setAside.append(name)
                }
            }
            // Claude Code cannot create a folder through a dangling link; a missing file is fine.
            if isDirectory {
                try fm.createDirectory(at: source, withIntermediateDirectories: true)
            }
            try fm.createSymbolicLink(at: dest, withDestinationURL: source)
            report.linked.append(name)
        }

        switch provider {
        case .claude:
            for name in sharedDirectories { try link(name, isDirectory: true) }
            for name in sharedFiles { try link(name, isDirectory: false) }
        case .codex:
            for name in codexSharedDirectories { try link(name, isDirectory: true) }
            // Instruction files next to AGENTS.md (an `@RTK.md` include, for example) come along.
            let extraNotes = ((try? fm.contentsOfDirectory(atPath: sourceRoot.path)) ?? [])
                .filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") && !codexSharedFiles.contains($0) }
                .sorted()
            for name in codexSharedFiles + extraNotes { try link(name, isDirectory: false) }
        case .antigravity:
            break
        }
        return report
    }

    // MARK: - Login shell check

    /// What `claude` resolves to in a fresh login shell: the only honest PATH check, because the
    /// caller's own PATH predates any change to the startup files. Used by `csub doctor`.
    public static func claudeResolvedInLoginShell(timeout: TimeInterval = 10) -> String? {
        resolvedInLoginShell("claude", timeout: timeout)
    }

    public static func resolvedInLoginShell(_ command: String, timeout: TimeInterval = 10) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "command -v -- \"$1\"", "--", command]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return nil }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Helpers

    private static func label(_ file: URL, paths: CSubPaths) -> String {
        let home = paths.homeDirectory.path
        return file.path.hasPrefix(home + "/") ? "~" + file.path.dropFirst(home.count) : file.path
    }

    private static func existingPermissions(of url: URL) -> mode_t? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber).map { mode_t($0.uint16Value) }
    }
}
