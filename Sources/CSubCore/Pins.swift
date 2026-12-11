import Foundation

/// A folder whose new sessions use one account, whatever account is selected (Pen board G16).
/// "Client work runs on work, side projects on personal": billing and usage stay apart. When the
/// pinned account runs out, the rules apply to its projects as they do to the selected account
/// (`RuleEngine`, `RuleState.pinned`): they use another account until the pinned one has quota again.
public struct ProjectPin: Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue)|\(folder)" }
    /// Absolute path with symlinks resolved, without a trailing slash.
    public let folder: String
    public let profileId: String
    public let provider: Provider
    /// The account's folder, so the launcher needs no lookup.
    public let configDir: String

    public init(folder: String, profileId: String, provider: Provider, configDir: String) {
        self.folder = folder
        self.profileId = profileId
        self.provider = provider
        self.configDir = configDir
    }

    /// The folder's own name: "storefront".
    public var name: String { (folder as NSString).lastPathComponent }
}

/// The pins live in one plain file per tool (`~/.config/csub/pins`, `pins-codex`), the format the
/// launchers read: `<folder>\t<profile id>\t<account folder>` per line, the longest folder first so
/// the first match is the most specific. Folder names only; no secrets.
public enum ProjectPins {
    public static func load(provider: Provider, paths: CSubPaths) -> [ProjectPin] {
        guard let text = try? String(contentsOf: paths.pinsFile(for: provider), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return ProjectPin(folder: parts[0], profileId: parts[1], provider: provider, configDir: parts[2])
        }
    }

    public static func loadAll(paths: CSubPaths) -> [ProjectPin] {
        Provider.allCases.flatMap { load(provider: $0, paths: paths) }
    }

    /// Pins `folder` to `profile`, replacing the folder's earlier pin for the same tool.
    @discardableResult
    public static func pin(folder: String, to profile: Profile, paths: CSubPaths) throws -> ProjectPin {
        guard profile.provider.keepsAccountsInFolders else {
            throw CSubError.ioError("\(profile.name) is an Antigravity account: agy has one sign-in for every project, so a project cannot be pinned to it.")
        }
        let canonical = canonicalFolder(folder, paths: paths)
        guard canonical != "/",
              !canonical.contains("\t"), !canonical.contains("\n"), !canonical.contains("\r"),
              !profile.configDir.contains("\t"), !profile.configDir.contains("\n"), !profile.configDir.contains("\r") else {
            throw CSubError.ioError("Cannot pin '\(folder)'.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else {
            throw CSubError.ioError("'\(folder)' is not a folder.")
        }
        let pin = ProjectPin(folder: canonical, profileId: profile.id, provider: profile.provider, configDir: profile.configDir)
        try AtomicFile.withFileLock(at: paths.rulesLockFile) {
            var pins = load(provider: profile.provider, paths: paths).filter { $0.folder != canonical }
            pins.append(pin)
            try save(pins, provider: profile.provider, paths: paths)
            syncRoutes(provider: profile.provider, paths: paths)
        }
        return pin
    }

    /// Removes the pins of `folder` (both tools unless `provider` is given) and returns them.
    @discardableResult
    public static func unpin(folder: String, provider: Provider? = nil, paths: CSubPaths) throws -> [ProjectPin] {
        let canonical = canonicalFolder(folder, paths: paths)
        var removed: [ProjectPin] = []
        try AtomicFile.withFileLock(at: paths.rulesLockFile) {
            for tool in provider.map({ [$0] }) ?? Provider.allCases {
                let pins = load(provider: tool, paths: paths)
                let kept = pins.filter { $0.folder != canonical }
                guard kept.count != pins.count else { continue }
                removed += pins.filter { $0.folder == canonical }
                try save(kept, provider: tool, paths: paths)
                syncRoutes(provider: tool, paths: paths)
            }
        }
        return removed
    }

    /// Drops the pins of an account that is removed, and stops other pinned projects using it.
    public static func removePins(of profileId: String, paths: CSubPaths) {
        try? AtomicFile.withFileLock(at: paths.rulesLockFile) {
            for tool in Provider.allCases {
                let pins = load(provider: tool, paths: paths)
                let kept = pins.filter { $0.profileId != profileId }
                if kept.count != pins.count { try save(kept, provider: tool, paths: paths) }
                syncRoutes(provider: tool, paths: paths)
            }
        }
    }

    // MARK: - Where the rules moved pinned projects

    /// "storefront", "storefront and api", "storefront, api and 2 more": the projects in a rule's message.
    public static func label(_ pins: [ProjectPin]) -> String {
        let names = pins.map(\.name).sorted()
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    /// Writes `pin-routes` for the launcher from the rule state: one line per pinned folder whose
    /// sessions use another account than the pinned one right now, or whose Fable sessions do.
    /// Written only when it changes: the app watches the folder. The caller holds the rules lock.
    static func saveRoutes(pins: [ProjectPin], pinned: [String: RuleState], profiles: [Profile], provider: Provider, paths: CSubPaths) throws {
        let dirs = Dictionary(profiles.filter { $0.provider == provider }.map { ($0.id, $0.configDir) }, uniquingKeysWith: { first, _ in first })
        let clean = { (dir: String?) -> String? in
            guard let dir, !dir.isEmpty, !dir.contains("\t"), !dir.contains("\n"), !dir.contains("\r") else { return nil }
            return dir
        }
        var lines: [String] = []
        for pin in pins.sorted(by: { $0.folder < $1.folder }) {
            let route = RuleState(pinned: pinned).pinRoute(for: pin.profileId)
            // An account that is gone is not used: the project stays on its own.
            let use = clean(dirs[route.useId]).map { (route.useId, $0) } ?? (pin.profileId, pin.configDir)
            let fable = route.fableId.flatMap { id in clean(dirs[id]).map { (id, $0) } } ?? use
            guard use.0 != pin.profileId || fable.0 != use.0 else { continue }
            lines.append("\(pin.folder)\t\(use.0)\t\(use.1)\t\(fable.0)\t\(fable.1)\n")
        }
        let text = lines.joined()
        let file = paths.pinRoutesFile(for: provider)
        let current = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if text != current {
            try AtomicFile.writeString(text, to: file, permissions: 0o644)
        }
    }

    /// The same from what is on disk, after the pins or the accounts changed.
    static func syncRoutes(provider: Provider, paths: CSubPaths) {
        let store = CSubStore(paths: paths)
        try? saveRoutes(
            pins: load(provider: provider, paths: paths),
            pinned: store.loadRuleState(provider: provider).pinned,
            profiles: (try? store.loadProfiles().profiles) ?? [],
            provider: provider,
            paths: paths
        )
    }

    /// The pin a session started in `folder` uses: the most specific pinned folder that contains it,
    /// else the one containing the main checkout when `folder` is a git worktree. The launcher
    /// (`ShimInstaller`) does the same in shell.
    public static func match(folder: String, provider: Provider, paths: CSubPaths) -> ProjectPin? {
        let pins = load(provider: provider, paths: paths)
        guard !pins.isEmpty else { return nil }
        let here = canonicalFolder(folder, paths: paths)
        if let direct = longestMatch(here, in: pins) { return direct }
        if let main = mainCheckout(ofWorktreeAt: here) { return longestMatch(main, in: pins) }
        return nil
    }

    /// What `csub pin` pins when no folder is named: the main checkout of the git repository
    /// `folder` is in (worktrees included), else `folder` itself.
    public static func projectRoot(of folder: String, paths: CSubPaths) -> String {
        let here = canonicalFolder(folder, paths: paths)
        if let main = mainCheckout(ofWorktreeAt: here) { return main }
        var dir = here
        while !dir.isEmpty, dir != "/" {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir + "/.git", isDirectory: &isDir), isDir.boolValue { return dir }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return here
    }

    /// For a git worktree: the main checkout, read from the worktree's `.git` file
    /// (`gitdir: <main>/.git/worktrees/<name>`). Nil for a main checkout or no repository.
    static func mainCheckout(ofWorktreeAt folder: String) -> String? {
        var dir = folder
        while !dir.isEmpty, dir != "/" {
            let dotGit = dir + "/.git"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDir) {
                guard !isDir.boolValue,
                      let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
                      let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir: ") }),
                      let range = line.range(of: "/.git/worktrees/") else {
                    return nil
                }
                let main = String(line.dropFirst("gitdir: ".count)[..<range.lowerBound])
                let absolute = main.hasPrefix("/") ? main : dir + "/" + main
                return realPath(absolute) ?? URL(fileURLWithPath: absolute).standardizedFileURL.path
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `folder` with `~` expanded, symlinks resolved and no trailing slash, as pins store it.
    /// `realpath(3)`, the same path the launcher's `pwd -P` gives (Foundation would turn
    /// `/private/tmp` into `/tmp`).
    public static func canonicalFolder(_ folder: String, paths: CSubPaths) -> String {
        let expanded = CSubPaths.expandTilde(folder, home: paths.homeDirectory)
        let absolute = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        let path = realPath(absolute) ?? URL(fileURLWithPath: absolute).standardizedFileURL.path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    public static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func longestMatch(_ folder: String, in pins: [ProjectPin]) -> ProjectPin? {
        pins.filter { folder == $0.folder || folder.hasPrefix($0.folder + "/") }
            .max { $0.folder.count < $1.folder.count }
    }

    private static func save(_ pins: [ProjectPin], provider: Provider, paths: CSubPaths) throws {
        let sorted = pins.sorted { $0.folder.count != $1.folder.count ? $0.folder.count > $1.folder.count : $0.folder < $1.folder }
        let text = sorted.map { "\($0.folder)\t\($0.profileId)\t\($0.configDir)\n" }.joined()
        try AtomicFile.writeString(text, to: paths.pinsFile(for: provider), permissions: 0o644)
    }
}
