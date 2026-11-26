import Foundation

// MARK: - Skills (Pen board G07)

public struct SkillInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public let name: String
    public let summary: String
    public let path: String
}

public struct PluginSkills: Codable, Equatable, Identifiable, Sendable {
    public var id: String { key }
    /// `name@marketplace`, as in `installed_plugins.json`.
    public let key: String
    public let name: String
    public let enabled: Bool
    public let skills: [SkillInfo]
}

/// The skills Claude Code loads for every account: all accounts share `~/.claude/skills` and
/// the plugins folder (see `Integration.sharedDirectories`). Project skills are not listed.
public struct SkillCatalog: Codable, Equatable, Sendable {
    public let personal: [SkillInfo]
    /// Skills synced from claude.ai into `~/.claude/skills/synced`.
    public let synced: [SkillInfo]
    public let plugins: [PluginSkills]

    public var count: Int {
        personal.count + synced.count + plugins.filter(\.enabled).reduce(0) { $0 + $1.skills.count }
    }

    public static func load(paths: CSubPaths = .live()) -> SkillCatalog {
        let skillsDir = paths.defaultClaudeDir.appendingPathComponent("skills", isDirectory: true)
        let personal = skills(in: skillsDir, skipping: ["synced"])

        var synced: [SkillInfo] = []
        let syncedDir = skillsDir.appendingPathComponent("synced", isDirectory: true)
        for bundle in subdirectories(of: syncedDir) {
            for skill in skills(in: bundle, skipping: []) where !synced.contains(where: { $0.name == skill.name }) {
                synced.append(skill)
            }
        }

        let enabled = ((jsonObject(at: paths.defaultClaudeDir.appendingPathComponent("settings.json"))?["enabledPlugins"]) as? [String: Any]) ?? [:]
        let plugins = installedPlugins(paths: paths).map { plugin in
            PluginSkills(
                key: plugin.key,
                name: plugin.name,
                enabled: (enabled[plugin.key] as? Bool) == true,
                skills: skills(in: plugin.installPath.appendingPathComponent("skills", isDirectory: true), skipping: [])
            )
        }
        .filter { !$0.skills.isEmpty }

        return SkillCatalog(personal: personal, synced: synced.sorted { $0.name < $1.name }, plugins: plugins)
    }

    static func skills(in dir: URL, skipping: Set<String>) -> [SkillInfo] {
        subdirectories(of: dir)
            .filter { !skipping.contains($0.lastPathComponent) }
            .compactMap { folder -> SkillInfo? in
                let file = folder.appendingPathComponent("SKILL.md")
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
                let front = frontmatter(text)
                let name = front["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
                let summary = front["summary"].flatMap { $0.isEmpty ? nil : $0 } ?? firstSentence(front["description"] ?? "")
                return SkillInfo(name: name, summary: summary, path: file.path)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// `key: value` pairs of a `---` block, with folded (`>`, `|`) values joined into one line.
    static func frontmatter(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var out: [String: String] = [:]
        var currentKey: String?
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let first = line.first, first == " " || first == "\t" {
                if let key = currentKey {
                    let piece = line.trimmingCharacters(in: .whitespaces)
                    out[key] = [out[key] ?? "", piece].filter { !$0.isEmpty }.joined(separator: " ")
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { currentKey = nil; continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if [">", "|", ">-", "|-"].contains(value) { value = "" }
            if value.count >= 2, let q = value.first, (q == "\"" || q == "'"), value.last == q {
                value = String(value.dropFirst().dropLast())
            }
            out[key] = value
            currentKey = key
        }
        return out
    }

    static func firstSentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = trimmed.range(of: ". ") {
            return String(trimmed[..<end.lowerBound])
        }
        return trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
    }
}

// MARK: - MCP servers (Pen boards G08, G09)

public enum MCPAccountState: String, Codable, Sendable {
    /// Claude Code has not asked this account to sign in to the server.
    case signedIn
    /// Claude Code's own `mcp-needs-auth-cache.json` lists the server for this account.
    case needsSignIn
    /// The account does not have the server (user scope); `csub mcp add` copies it over.
    case notAdded
    /// A local (stdio) server: nothing to sign in to.
    case local
}

public struct MCPServerInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String { loginName }
    /// The name shown to the user.
    public let name: String
    /// The name Claude Code uses: `plugin:<plugin>:<server>` for plugin servers.
    public let loginName: String
    /// `http`, `sse`, `stdio`, …
    public let transport: String
    /// The plugin that provides it, or nil for a server in the account's own config.
    public let plugin: String?
    /// One entry per profile id, in profile order.
    public let states: [String: MCPAccountState]

    public var isLocal: Bool { transport == "stdio" }

    public func profilesNeedingSignIn(order: [String]) -> [String] {
        order.filter { states[$0] == .needsSignIn }
    }

    public func profilesWithout(order: [String]) -> [String] {
        order.filter { states[$0] == .notAdded }
    }
}

public struct MCPConnectors: Codable, Equatable, Sendable {
    /// claude.ai connectors an account has used, by profile id (from `claudeAiMcpEverConnected`).
    public let byProfile: [String: [String]]
    /// Connectors Claude Code says need a sign-in, by profile id.
    public let needsSignIn: [String: [String]]
}

/// Read only from files Claude Code writes without secrets: each account's `mcpServers`,
/// `claudeAiMcpEverConnected` and `mcp-needs-auth-cache.json`, and the plugins' `.mcp.json`.
/// Sign-ins themselves stay where Claude Code keeps them and are never read or copied.
public struct MCPCatalog: Codable, Equatable, Sendable {
    public let profileIds: [String]
    public let servers: [MCPServerInfo]
    public let connectors: MCPConnectors

    public func needingSignIn(profileId: String) -> [MCPServerInfo] {
        servers.filter { $0.states[profileId] == .needsSignIn }
    }

    public static func load(paths: CSubPaths = .live(), profiles: [Profile]) -> MCPCatalog {
        let logins = MCPLogins.load(paths: paths)

        struct Account {
            let id: String
            let servers: [String: String]
            let needsAuth: [String: Date]
            let connectors: [String]
        }
        let accounts: [Account] = profiles.map { profile in
            let dir = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let claudeJson = paths.isDefaultClaudeDir(profile.configDir) ? paths.defaultClaudeJson : dir.appendingPathComponent(".claude.json")
            let root = jsonObject(at: claudeJson) ?? [:]
            let servers = ((root["mcpServers"] as? [String: Any]) ?? [:]).mapValues { transport(of: $0) }
            let cache = (jsonObject(at: dir.appendingPathComponent("mcp-needs-auth-cache.json")) ?? [:])
                .compactMapValues { value -> Date in
                    let ms = ((value as? [String: Any])?["timestamp"] as? NSNumber)?.doubleValue ?? 0
                    return Date(timeIntervalSince1970: ms / 1000)
                }
            // A sign-in csub ran after Claude Code made the note overrides it until Claude Code
            // checks again on its next start.
            let needsAuth = cache.filter { name, noted in
                guard let signedIn = logins.date(profileId: profile.id, server: name) else { return true }
                return signedIn < noted
            }
            return Account(id: profile.id, servers: servers, needsAuth: needsAuth, connectors: (root["claudeAiMcpEverConnected"] as? [String]) ?? [])
        }

        var servers: [MCPServerInfo] = []
        let userServerNames = Set(accounts.flatMap { $0.servers.keys })
        for name in userServerNames.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let transport = accounts.lazy.compactMap { $0.servers[name] }.first ?? "http"
            var states: [String: MCPAccountState] = [:]
            for account in accounts {
                if account.servers[name] == nil {
                    states[account.id] = .notAdded
                } else if transport == "stdio" {
                    states[account.id] = .local
                } else {
                    states[account.id] = account.needsAuth[name] == nil ? .signedIn : .needsSignIn
                }
            }
            servers.append(MCPServerInfo(name: name, loginName: name, transport: transport, plugin: nil, states: states))
        }

        let enabled = ((jsonObject(at: paths.defaultClaudeDir.appendingPathComponent("settings.json"))?["enabledPlugins"]) as? [String: Any]) ?? [:]
        for plugin in installedPlugins(paths: paths) where (enabled[plugin.key] as? Bool) == true {
            let defs = (jsonObject(at: plugin.installPath.appendingPathComponent(".mcp.json"))?["mcpServers"] as? [String: Any]) ?? [:]
            for name in defs.keys.sorted() {
                let transport = transport(of: defs[name] ?? [:])
                let loginName = "plugin:\(plugin.name):\(name)"
                var states: [String: MCPAccountState] = [:]
                for account in accounts {
                    states[account.id] = transport == "stdio" ? .local : (account.needsAuth[loginName] == nil ? .signedIn : .needsSignIn)
                }
                servers.append(MCPServerInfo(name: name, loginName: loginName, transport: transport, plugin: plugin.name, states: states))
            }
        }

        let connectors = MCPConnectors(
            byProfile: Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.connectors.map(connectorName)) }),
            needsSignIn: Dictionary(uniqueKeysWithValues: accounts.map { account in
                (account.id, account.needsAuth.keys.filter { $0.hasPrefix("claude.ai ") }.map(connectorName).sorted())
            })
        )
        return MCPCatalog(profileIds: profiles.map(\.id), servers: servers, connectors: connectors)
    }

    static func transport(of definition: Any) -> String {
        guard let def = definition as? [String: Any] else { return "http" }
        if let type = def["type"] as? String, !type.isEmpty { return type }
        return def["command"] != nil ? "stdio" : "http"
    }

    static func connectorName(_ raw: String) -> String {
        raw.hasPrefix("claude.ai ") ? String(raw.dropFirst("claude.ai ".count)) : raw
    }
}

/// Sign-ins that `csub mcp login` saw succeed: server names and times only, never tokens.
public struct MCPLogins: Codable, Equatable, Sendable {
    public var byProfile: [String: [String: Date]]

    public init(byProfile: [String: [String: Date]] = [:]) {
        self.byProfile = byProfile
    }

    public func date(profileId: String, server: String) -> Date? {
        byProfile[profileId]?[server]
    }

    public static func load(paths: CSubPaths) -> MCPLogins {
        guard let data = try? Data(contentsOf: paths.mcpLoginsFile),
              let logins = try? CSubJSON.makeDecoder().decode(MCPLogins.self, from: data) else {
            return MCPLogins()
        }
        return logins
    }

    public static func record(paths: CSubPaths, profileId: String, server: String, at date: Date = Date()) throws {
        try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var logins = load(paths: paths)
            logins.byProfile[profileId, default: [:]][server] = date
            try AtomicFile.write(CSubJSON.makeEncoder().encode(logins), to: paths.mcpLoginsFile, permissions: 0o644)
        }
    }
}

// MARK: - Shared file helpers

struct InstalledPlugin {
    let key: String
    let name: String
    let installPath: URL
}

func installedPlugins(paths: CSubPaths) -> [InstalledPlugin] {
    let file = paths.defaultClaudeDir.appendingPathComponent("plugins/installed_plugins.json")
    guard let plugins = jsonObject(at: file)?["plugins"] as? [String: Any] else { return [] }
    return plugins.keys.sorted().compactMap { key in
        guard let installs = plugins[key] as? [[String: Any]],
              let path = installs.last?["installPath"] as? String else { return nil }
        let name = key.split(separator: "@").first.map(String.init) ?? key
        return InstalledPlugin(key: key, name: name, installPath: URL(fileURLWithPath: path, isDirectory: true))
    }
}

func jsonObject(at url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func subdirectories(of dir: URL) -> [URL] {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
    return names.filter { !$0.hasPrefix(".") }.map { dir.appendingPathComponent($0, isDirectory: true) }.filter { url in
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
