import Foundation

public enum ClaudeSettingsManager {
    public struct WireStatusLineResult: Equatable, Sendable {
        public let settingsPath: String
        public let commandWritten: String
        public let previousChainedCommand: String?
    }

    public struct CopyMCPResult: Equatable, Sendable {
        public let targetPath: String
        public let copiedServerNames: [String]
        public let skippedExistingNames: [String]
        public let strippedAuthFieldsFrom: [String]
    }

    /// Creates `profileConfigDir` if needed and wires `statusLine` in `settings.json` without clobbering existing keys.
    /// If `settings.json` already had a non-csub `statusLine.command`, returns it so `csub` can chain to it.
    public static func wireStatusLine(
        profileId: String,
        profileConfigDir: URL,
        csubExecutablePath: String
    ) throws -> WireStatusLineResult {
        try FileManager.default.createDirectory(at: profileConfigDir, withIntermediateDirectories: true)

        let settingsURL = profileConfigDir.appendingPathComponent("settings.json")
        var root: [String: Any] = [:]

        if FileManager.default.fileExists(atPath: settingsURL.path) {
            let data = try Data(contentsOf: settingsURL)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CSubError.invalidJSON("Expected JSON object in \(settingsURL.path)")
                }
                root = parsed
            }
        }

        // Accounts share one settings.json, so the command names no profile: `csub statusline`
        // finds it from CLAUDE_CONFIG_DIR (unset means the profile that uses ~/.claude).
        let isSymlink = (try? FileManager.default.attributesOfItem(atPath: settingsURL.path)[.type] as? FileAttributeType) == .typeSymbolicLink
        let command = "\(shellQuoteIfNeeded(csubExecutablePath)) statusline"

        var previousChained: String?
        if let existingSL = root["statusLine"] as? [String: Any],
           let existingCmd = existingSL["command"] as? String {
            let trimmed = existingCmd.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !isCSubStatusLineCommand(trimmed) {
                previousChained = trimmed
            }
        }

        var statusLineObj = (root["statusLine"] as? [String: Any]) ?? [:]
        statusLineObj["type"] = "command"
        statusLineObj["command"] = command
        root["statusLine"] = statusLineObj

        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let targetWriteURL = isSymlink ? settingsURL.resolvingSymlinksInPath() : settingsURL
        try AtomicFile.write(outData + Data("\n".utf8), to: targetWriteURL, permissions: 0o600)

        return WireStatusLineResult(
            settingsPath: targetWriteURL.path,
            commandWritten: command,
            previousChainedCommand: previousChained
        )
    }

    public struct AccountStatus: Equatable, Sendable {
        public let isSignedIn: Bool
        public let emailAddress: String?
        public let accountUuid: String?

        public init(isSignedIn: Bool, emailAddress: String?, accountUuid: String? = nil) {
            self.isSignedIn = isSignedIn
            self.emailAddress = emailAddress
            self.accountUuid = accountUuid
        }
    }

    /// Reads only non-secret account presence (`oauthAccount.emailAddress`, `accountUuid`) from the profile's
    /// official `.claude.json` file (never touches Keychain or OAuth tokens).
    public static func inspectAccountStatus(
        profileConfigDir: URL,
        paths: CSubPaths = .live()
    ) -> AccountStatus {
        let claudeJsonURL = claudeJsonPath(for: profileConfigDir, paths: paths)

        guard FileManager.default.fileExists(atPath: claudeJsonURL.path),
              let data = try? Data(contentsOf: claudeJsonURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauthAccount = root["oauthAccount"] as? [String: Any] else {
            return AccountStatus(isSignedIn: false, emailAddress: nil, accountUuid: nil)
        }

        let email = (oauthAccount["emailAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uuid = (oauthAccount["accountUuid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let signedIn = (uuid?.isEmpty == false) || (email?.isEmpty == false)
        return AccountStatus(
            isSignedIn: signedIn,
            emailAddress: email?.isEmpty == false ? email : nil,
            accountUuid: uuid?.isEmpty == false ? uuid : nil
        )
    }

    /// Reads Claude Code's own local `cachedUsageUtilization` cache from `.claude.json`
    /// (written by Claude Code itself in both interactive and headless/SDK sessions).
    /// Also checks `~/.claude.json` if its `cachedUsageUtilization.accountUuid` matches this profile's `accountUuid`
    /// and is newer. Zero network calls, zero Keychain access, zero token reads.
    public static func inspectCachedUsage(
        profileConfigDir: URL,
        paths: CSubPaths = .live()
    ) -> ProfileUsage? {
        let ownURL = claudeJsonPath(for: profileConfigDir, paths: paths)
        let ownAccount = inspectAccountStatus(profileConfigDir: profileConfigDir, paths: paths)

        var best: ProfileUsage? = parseCachedUsageFile(at: ownURL, requiredAccountUuid: nil)

        // If default ~/.claude.json has a cached utilization for the exact same accountUuid and is newer, use it.
        if ownURL.standardizedFileURL.path != paths.defaultClaudeJson.standardizedFileURL.path,
           let uuid = ownAccount.accountUuid, !uuid.isEmpty {
            if let defaultCached = parseCachedUsageFile(at: paths.defaultClaudeJson, requiredAccountUuid: uuid) {
                if best == nil || defaultCached.updatedAt > best!.updatedAt {
                    best = defaultCached
                }
            }
        }

        return best
    }

    /// The account's `.claude.json`: `~/.claude.json` for `~/.claude`, else inside the account's folder.
    static func claudeJsonPath(for profileConfigDir: URL, paths: CSubPaths) -> URL {
        let isDefaultClaude = CSubPaths.canonicalPath(profileConfigDir.path, home: paths.homeDirectory)
            == CSubPaths.canonicalPath(paths.defaultClaudeDir.path, home: paths.homeDirectory)
        return isDefaultClaude
            ? paths.defaultClaudeJson
            : profileConfigDir.appendingPathComponent(".claude.json")
    }

    private static func parseCachedUsageFile(at url: URL, requiredAccountUuid: String?) -> ProfileUsage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cached = root["cachedUsageUtilization"] as? [String: Any],
              let utilization = cached["utilization"] as? [String: Any] else {
            return nil
        }

        if let required = requiredAccountUuid {
            let cachedUuid = (cached["accountUuid"] as? String)
                ?? ((root["oauthAccount"] as? [String: Any])?["accountUuid"] as? String)
            guard cachedUuid == required else {
                return nil
            }
        }

        let updatedAt: Date = {
            if let ms = doubleValue(cached["fetchedAtMs"]), ms > 0 {
                return Date(timeIntervalSince1970: ms / 1000.0)
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let mod = attrs[.modificationDate] as? Date {
                return mod
            }
            return Date()
        }()

        var fiveHour = parseCachedWindow(utilization["five_hour"] as? [String: Any])
        var sevenDay = parseCachedWindow(utilization["seven_day"] as? [String: Any])
        var scopedLimits: [ScopedRateWindow] = []

        // `limits` is Claude Code's list of every limit the account has: with it, a window that is
        // missing (a plan with weekly limits only has `five_hour: null`) does not apply.
        let limitsListed = (utilization["limits"] as? [[String: Any]])?.isEmpty == false

        // Inspect `limits` array for fallbacks and scoped model limits (e.g., Fable)
        if let limits = utilization["limits"] as? [[String: Any]] {
            for limit in limits {
                let kind = (limit["kind"] as? String)?.lowercased() ?? ""
                let group = (limit["group"] as? String)?.lowercased() ?? ""
                guard let pct = doubleValue(limit["percent"]) else { continue }
                let resetsAt = parseISODate(limit["resets_at"] as? String)
                if fiveHour == nil && (kind.contains("five_hour") || kind.contains("5h") || group == "five_hour" || group == "session") {
                    fiveHour = RateWindow(usedPercentage: pct, resetsAt: resetsAt)
                } else if sevenDay == nil && (kind == "weekly_all" || (group == "weekly" && limit["scope"] is NSNull)) {
                    sevenDay = RateWindow(usedPercentage: pct, resetsAt: resetsAt)
                } else if let scope = limit["scope"] as? [String: Any],
                          let model = scope["model"] as? [String: Any],
                          let displayName = (model["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !displayName.isEmpty {
                    if !scopedLimits.contains(where: { $0.name.caseInsensitiveCompare(displayName) == .orderedSame }) {
                        scopedLimits.append(ScopedRateWindow(name: displayName, usedPercentage: pct, resetsAt: resetsAt))
                    }
                }
            }
        }

        // Also check legacy top-level model-specific weekly windows if not already present
        for (key, label) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")] {
            if let win = parseCachedWindow(utilization[key] as? [String: Any]),
               !scopedLimits.contains(where: { $0.name.caseInsensitiveCompare(label) == .orderedSame }) {
                scopedLimits.append(ScopedRateWindow(name: label, usedPercentage: win.usedPercentage, resetsAt: win.resetsAt))
            }
        }

        guard fiveHour != nil || sevenDay != nil || !scopedLimits.isEmpty else {
            return nil
        }
        return ProfileUsage(
            fiveHour: fiveHour,
            sevenDay: sevenDay,
            scopedLimits: scopedLimits.isEmpty ? nil : scopedLimits,
            isComplete: limitsListed ? true : nil,
            updatedAt: updatedAt
        )
    }

    private static func parseCachedWindow(_ dict: [String: Any]?) -> RateWindow? {
        guard let dict else { return nil }
        guard let pct = doubleValue(dict["utilization"]) ?? doubleValue(dict["used_percentage"]) ?? doubleValue(dict["percent"]) else {
            return nil
        }
        let resetsAt = parseISODate(dict["resets_at"] as? String)
        return RateWindow(usedPercentage: pct, resetsAt: resetsAt)
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private static func parseISODate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: raw) { return d }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    public static func inspectStatusLine(profileConfigDir: URL) -> String? {
        let settingsURL = profileConfigDir.appendingPathComponent("settings.json")
        guard FileManager.default.fileExists(atPath: settingsURL.path),
              let data = try? Data(contentsOf: settingsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sl = root["statusLine"] as? [String: Any],
              let cmd = sl["command"] as? String else {
            return nil
        }
        return cmd
    }

    public static func isCSubStatusLineCommand(_ command: String) -> Bool {
        command.contains("csub statusline") || command.contains("csub\" statusline") || command.contains("csub' statusline")
    }

    /// Copies ONLY non-auth MCP server definitions (`type`, `url`, `command`, `args`) from `sourceClaudeJson`
    /// (typically `~/.claude.json`) into `<profileConfigDir>/.claude.json`.
    /// Never copies `env`, `headers`, `oauth`, `auth`, `oauthAccount`, or any tokens.
    public static func copyNonAuthMCPServers(
        from sourceClaudeJson: URL,
        toProfileConfigDir profileConfigDir: URL
    ) throws -> CopyMCPResult {
        try FileManager.default.createDirectory(at: profileConfigDir, withIntermediateDirectories: true)
        let targetURL = profileConfigDir.appendingPathComponent(".claude.json")

        guard FileManager.default.fileExists(atPath: sourceClaudeJson.path) else {
            return CopyMCPResult(
                targetPath: targetURL.path,
                copiedServerNames: [],
                skippedExistingNames: [],
                strippedAuthFieldsFrom: []
            )
        }

        let sourceData = try Data(contentsOf: sourceClaudeJson)
        guard let sourceRoot = try JSONSerialization.jsonObject(with: sourceData) as? [String: Any],
              let sourceServers = sourceRoot["mcpServers"] as? [String: Any],
              !sourceServers.isEmpty else {
            return CopyMCPResult(
                targetPath: targetURL.path,
                copiedServerNames: [],
                skippedExistingNames: [],
                strippedAuthFieldsFrom: []
            )
        }

        var targetRoot: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: targetURL.path) {
            let targetData = try Data(contentsOf: targetURL)
            if !targetData.isEmpty,
               let parsed = try JSONSerialization.jsonObject(with: targetData) as? [String: Any] {
                targetRoot = parsed
            }
        }

        var targetServers = (targetRoot["mcpServers"] as? [String: Any]) ?? [:]
        var copied: [String] = []
        var skipped: [String] = []
        var stripped: [String] = []

        let safeKeys: Set<String> = ["type", "url", "command", "args"]

        for name in sourceServers.keys.sorted() {
            if targetServers[name] != nil {
                skipped.append(name)
                continue
            }
            guard let serverDict = sourceServers[name] as? [String: Any] else { continue }
            var sanitized: [String: Any] = [:]
            var hadStrippedFields = false
            for (k, v) in serverDict {
                if safeKeys.contains(k) {
                    sanitized[k] = v
                } else {
                    hadStrippedFields = true
                }
            }
            guard !sanitized.isEmpty else { continue }
            targetServers[name] = sanitized
            copied.append(name)
            if hadStrippedFields {
                stripped.append(name)
            }
        }

        if !copied.isEmpty {
            targetRoot["mcpServers"] = targetServers
            let outData = try JSONSerialization.data(withJSONObject: targetRoot, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try AtomicFile.write(outData + Data("\n".utf8), to: targetURL, permissions: 0o600)
        }

        return CopyMCPResult(
            targetPath: targetURL.path,
            copiedServerNames: copied,
            skippedExistingNames: skipped,
            strippedAuthFieldsFrom: stripped
        )
    }

    private static func shellQuoteIfNeeded(_ value: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-~")
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
