import Foundation

public struct CSubStore: Sendable {
    public let paths: CSubPaths

    public init(paths: CSubPaths = .live()) {
        self.paths = paths
    }

    // MARK: - Name / ID validation

    public static func normalizeProfileId(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CSubError.invalidProfileName(raw)
        }
        let lowered = trimmed.lowercased()
            .replacingOccurrences(of: " ", with: "-")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard lowered.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let first = lowered.first,
              first.isLetter || first.isNumber,
              !lowered.contains(".."),
              lowered.count <= 64 else {
            throw CSubError.invalidProfileName(raw)
        }
        return lowered
    }

    // MARK: - Profiles

    public func loadProfiles() throws -> ProfilesFile {
        guard FileManager.default.fileExists(atPath: paths.profilesFile.path) else {
            return ProfilesFile()
        }
        let data = try Data(contentsOf: paths.profilesFile)
        if data.isEmpty {
            return ProfilesFile()
        }
        do {
            return try CSubJSON.makeDecoder().decode(ProfilesFile.self, from: data)
        } catch {
            throw CSubError.invalidJSON("Failed to decode \(paths.profilesFile.path): \(error.localizedDescription)")
        }
    }

    public func saveProfiles(_ file: ProfilesFile) throws {
        let data = try CSubJSON.makeEncoder().encode(file)
        try AtomicFile.write(data, to: paths.profilesFile, permissions: 0o644)
    }

    public func profile(matching query: String) throws -> Profile? {
        let file = try loadProfiles()
        if let exact = file.profiles.first(where: { $0.id == query }) {
            return exact
        }
        let lowered = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let byId = file.profiles.first(where: { $0.id.lowercased() == lowered }) {
            return byId
        }
        return file.profiles.first(where: { $0.name.lowercased() == lowered })
    }

    /// The account whose own folder `configDir` is. Antigravity accounts share `~/.gemini`, so
    /// none of them is meant by a folder.
    public func profile(forConfigDir configDir: String) throws -> Profile? {
        let target = CSubPaths.canonicalPath(configDir, home: paths.homeDirectory)
        let file = try loadProfiles()
        return file.profiles.first {
            $0.provider.keepsAccountsInFolders && CSubPaths.canonicalPath($0.configDir, home: paths.homeDirectory) == target
        }
    }

    @discardableResult
    public func registerProfile(
        rawName: String,
        displayName: String? = nil,
        customConfigDir: String? = nil,
        provider: Provider = .claude,
        chainedStatusLineCommand: String? = nil,
        setActiveIfFirst: Bool = true,
        forceSetActive: Bool = false
    ) throws -> Profile {
        let id = try Self.normalizeProfileId(rawName)
        let label = (displayName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedDir: String
        if !provider.keepsAccountsInFolders {
            // Every Antigravity account is `agy` in its one folder, signed in as another account.
            resolvedDir = paths.defaultDir(for: provider).path
        } else if let customConfigDir, !customConfigDir.isEmpty {
            resolvedDir = URL(fileURLWithPath: CSubPaths.expandTilde(customConfigDir, home: paths.homeDirectory)).standardizedFileURL.path
        } else {
            resolvedDir = paths.defaultProfileDir(for: id, provider: provider).path
        }

        let created = try AtomicFile.withFileLock(at: paths.usageLockFile) { () throws -> Profile in
            var file = try loadProfiles()
            if file.profiles.contains(where: { $0.id == id }) {
                throw CSubError.profileAlreadyExists(id)
            }
            let profile = Profile(
                id: id,
                name: label,
                configDir: resolvedDir,
                provider: provider,
                chainedStatusLineCommand: chainedStatusLineCommand,
                createdAt: Date()
            )
            file.profiles.append(profile)
            try saveProfiles(file)

            // The selected Antigravity account is the one `agy` is signed in as (`AntigravitySync`),
            // never one chosen here.
            let currentActive = try loadActiveProfileId(provider: provider)
            if provider.keepsAccountsInFolders,
               forceSetActive || (setActiveIfFirst && (currentActive == nil || currentActive?.isEmpty == true)) {
                try saveActiveProfileId(profile.id)
            }
            return profile
        }
        return created
    }

    public func updateChainedStatusLine(profileId: String, command: String?) throws {
        try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var file = try loadProfiles()
            guard let index = file.profiles.firstIndex(where: { $0.id == profileId }) else {
                throw CSubError.profileNotFound(profileId)
            }
            file.profiles[index].chainedStatusLineCommand = command
            try saveProfiles(file)
        }
    }

    public struct RemoveOutcome: Sendable {
        public let removed: Profile
        public let purgedDirectory: Bool
        public let newActiveProfileId: String?
    }

    public func removeProfile(query: String, purgeDirectory: Bool = false) throws -> RemoveOutcome {
        return try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var file = try loadProfiles()
            let lowered = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let index = file.profiles.firstIndex(where: { $0.id == query || $0.id.lowercased() == lowered || $0.name.lowercased() == lowered }) else {
                throw CSubError.profileNotFound(query)
            }
            let target = file.profiles[index]

            if purgeDirectory, !target.provider.keepsAccountsInFolders {
                throw CSubError.ioError("An Antigravity account has no folder of its own to purge: agy keeps its one sign-in for every account. Remove it without --purge; to sign agy out, run agy logout.")
            }
            if purgeDirectory {
                let managedRoot = CSubPaths.canonicalPath(paths.profilesRoot(for: target.provider).path, home: paths.homeDirectory)
                let targetCanonical = CSubPaths.canonicalPath(target.configDir, home: paths.homeDirectory)
                let prefix = managedRoot.hasSuffix("/") ? managedRoot : managedRoot + "/"
                guard targetCanonical.hasPrefix(prefix), targetCanonical != managedRoot else {
                    throw CSubError.unsafePurgePath(target.configDir)
                }
            }

            file.profiles.remove(at: index)
            try saveProfiles(file)

            // Clean up usage entry
            var usage = try loadUsage()
            if usage.profiles.removeValue(forKey: target.id) != nil {
                try saveUsage(usage)
            }

            ProjectPins.removePins(of: target.id, paths: paths)
            UsageHistory.forget(profileId: target.id, paths: paths)

            var purged = false
            if purgeDirectory, FileManager.default.fileExists(atPath: target.configDir) {
                try FileManager.default.removeItem(atPath: target.configDir)
                purged = true
            }

            if target.provider == .claude, try loadFableProfileId() == target.id {
                try clearFableProfile()
            }

            var newActive = try loadActiveProfileId(provider: target.provider)
            if !target.provider.keepsAccountsInFolders {
                // `agy` stays signed in as it was: no other account becomes the one in use. The
                // usage lock is held already, and it is the one the accounts file is kept under.
                var known = AntigravityAccounts.load(paths: paths)
                if known.accounts.removeValue(forKey: target.id) != nil {
                    try AntigravityAccounts.save(known, paths: paths)
                }
                if newActive == target.id {
                    try clearActiveProfile(provider: target.provider)
                    newActive = nil
                }
            } else if newActive == target.id {
                let sameTool = file.profiles.filter { $0.provider == target.provider }
                if let fallback = ProfileSelector.selectBest(profiles: sameTool, usage: usage, activeProfileId: nil).selectedProfileId ?? sameTool.first?.id {
                    try saveActiveProfileId(fallback)
                    newActive = fallback
                } else {
                    try clearActiveProfile(provider: target.provider)
                    newActive = nil
                }
            }

            return RemoveOutcome(removed: target, purgedDirectory: purged, newActiveProfileId: newActive)
        }
    }

    // MARK: - On and off

    /// csub is off after "Quit S8" or `csub off`: the launchers start `claude` and `codex` as if
    /// csub were not installed (their own default folders, no pins), no rule runs, and the status
    /// line is the user's own again. Nothing else changes, so turning it on (opening S8, or
    /// `csub on`) restores the selection, the pins and the rules.
    public var isOff: Bool {
        FileManager.default.fileExists(atPath: paths.offFile.path)
    }

    public func setOff(_ off: Bool) throws {
        if off {
            try AtomicFile.writeString("", to: paths.offFile, permissions: 0o644)
        } else if isOff {
            try FileManager.default.removeItem(at: paths.offFile)
        }
    }

    // MARK: - Active profile

    /// The account new sessions of `provider` start with. Claude and OpenAI each have one.
    public func loadActiveProfileId(provider: Provider = .claude) throws -> String? {
        let file = paths.activeFile(for: provider)
        guard FileManager.default.fileExists(atPath: file.path) else {
            return nil
        }
        let raw = try String(contentsOf: file, encoding: .utf8)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Writes `active-dir` first, then `active` (or their `-codex` pair, by the profile's provider),
    /// so the launcher never reads a new id with an old folder.
    public func saveActiveProfileId(_ id: String) throws {
        let profile = try loadProfiles().profiles.first(where: { $0.id == id })
        let provider = profile?.provider ?? .claude
        let configDir = profile?.configDir ?? ""
        try AtomicFile.writeString(configDir.isEmpty ? "" : "\(configDir)\n", to: paths.activeDirFile(for: provider), permissions: 0o644)
        try AtomicFile.writeString("\(id)\n", to: paths.activeFile(for: provider), permissions: 0o644)
    }

    public func clearActiveProfile(provider: Provider = .claude) throws {
        try AtomicFile.writeString("", to: paths.activeDirFile(for: provider), permissions: 0o644)
        try AtomicFile.writeString("", to: paths.activeFile(for: provider), permissions: 0o644)
    }

    // MARK: - Fable model route (Claude only)

    /// Optional Claude account used for Fable sessions when the active account is out of Fable
    /// while its regular quota remains. Nil means Fable follows the active Claude account.
    public func loadFableProfileId() throws -> String? {
        let file = paths.activeFableFile
        guard FileManager.default.fileExists(atPath: file.path) else {
            return nil
        }
        let raw = try String(contentsOf: file, encoding: .utf8)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Writes `active-fable-dir` first, then `active-fable`, so the launcher never reads a new id
    /// with an old folder.
    public func saveFableProfileId(_ id: String) throws {
        let profile = try loadProfiles().profiles.first(where: { $0.id == id && $0.provider == .claude })
        let configDir = profile?.configDir ?? ""
        try AtomicFile.writeString(configDir.isEmpty ? "" : "\(configDir)\n", to: paths.activeFableDirFile, permissions: 0o644)
        try AtomicFile.writeString("\(id)\n", to: paths.activeFableFile, permissions: 0o644)
    }

    public func clearFableProfile() throws {
        try AtomicFile.writeString("", to: paths.activeFableDirFile, permissions: 0o644)
        try AtomicFile.writeString("", to: paths.activeFableFile, permissions: 0o644)
    }

    /// Routes new Fable sessions to `query` while leaving regular models on the active account.
    /// If `query` is already the active Claude account, clears the separate Fable route.
    @discardableResult
    public func switchFableToProfile(query: String, reason: String? = nil, byRule: Bool = false) throws -> SwitchOutcome {
        guard let target = try profile(matching: query) else {
            throw CSubError.profileNotFound(query)
        }
        guard target.provider == .claude else {
            throw CSubError.ioError("Fable routing only applies to Claude accounts.")
        }
        let active = try loadActiveProfileId(provider: .claude)
        let previous = (try loadFableProfileId()) ?? active
        if target.id == active {
            try clearFableProfile()
        } else {
            try saveFableProfileId(target.id)
        }
        if !byRule {
            var state = loadRuleState(provider: .claude)
            if state.fableRoutedFrom != nil || state.fableRoutedTo != nil {
                state.fableRoutedFrom = nil
                state.fableRoutedTo = nil
                try? saveRuleState(state, provider: .claude)
            }
        }
        return SwitchOutcome(
            provider: .claude,
            switched: previous != target.id,
            previousProfileId: previous,
            activeProfileId: target.id,
            activeProfileName: target.name,
            configDir: target.configDir,
            reason: reason
        )
    }

    @discardableResult
    public func switchFableToBest(
        now: Date = Date(),
        thresholdPercent: Double = ProfileSelector.defaultCapThreshold
    ) throws -> SwitchOutcome {
        let profiles = try loadProfiles().profiles.filter { $0.provider == .claude }
        guard !profiles.isEmpty else {
            throw CSubError.noProfilesConfigured
        }
        let usage = loadMergedUsage(for: profiles)
        let active = try loadActiveProfileId(provider: .claude)
        let currentFable = (try loadFableProfileId()) ?? active
        let selection = ProfileSelector.selectBest(
            profiles: profiles,
            usage: usage,
            activeProfileId: currentFable,
            now: now,
            thresholdPercent: thresholdPercent,
            scope: .fable
        )
        guard let bestId = selection.selectedProfileId else {
            throw CSubError.noAvailableProfile(selection.reason)
        }
        return try switchFableToProfile(query: bestId, reason: selection.reason)
    }

    public func clearFableRoute(byRule: Bool = false) throws {
        try clearFableProfile()
        if !byRule {
            var state = loadRuleState(provider: .claude)
            if state.fableRoutedFrom != nil || state.fableRoutedTo != nil {
                state.fableRoutedFrom = nil
                state.fableRoutedTo = nil
                try? saveRuleState(state, provider: .claude)
            }
        }
    }

    public struct SwitchOutcome: Codable, Sendable {
        public let provider: Provider
        public let switched: Bool
        public let previousProfileId: String?
        public let activeProfileId: String
        public let activeProfileName: String
        public let configDir: String
        public let reason: String?
    }

    /// `byRule` marks a switch made by the rules; any other switch ends an automatic one, so
    /// "switch back" never undoes a choice the user made by hand.
    @discardableResult
    public func switchToProfile(query: String, reason: String? = nil, byRule: Bool = false) throws -> SwitchOutcome {
        guard let target = try profile(matching: query) else {
            throw CSubError.profileNotFound(query)
        }
        // Writing `active-antigravity` would not sign agy in: it follows the sign-in instead.
        guard target.provider.keepsAccountsInFolders else {
            throw CSubError.needsAntigravitySignIn(target.id)
        }
        let previous = try loadActiveProfileId(provider: target.provider)
        try saveActiveProfileId(target.id)
        if target.provider == .claude {
            let currentFable = try loadFableProfileId()
            // A manual switch resets any separate Fable route; a rule switch clears it when redundant.
            if !byRule || currentFable == target.id {
                try clearFableProfile()
            }
        }
        if !byRule {
            var state = loadRuleState(provider: target.provider)
            var changed = false
            if state.autoSwitchedTo != nil || state.autoSwitchedFrom != nil {
                state.autoSwitchedFrom = nil
                state.autoSwitchedTo = nil
                changed = true
            }
            if target.provider == .claude, state.fableRoutedFrom != nil || state.fableRoutedTo != nil {
                state.fableRoutedFrom = nil
                state.fableRoutedTo = nil
                changed = true
            }
            if changed {
                try? saveRuleState(state, provider: target.provider)
            }
        }
        return SwitchOutcome(
            provider: target.provider,
            switched: previous != target.id,
            previousProfileId: previous,
            activeProfileId: target.id,
            activeProfileName: target.name,
            configDir: target.configDir,
            reason: reason
        )
    }

    @discardableResult
    public func switchToBest(
        provider: Provider = .claude,
        now: Date = Date(),
        thresholdPercent: Double = ProfileSelector.defaultCapThreshold
    ) throws -> SwitchOutcome {
        guard provider.keepsAccountsInFolders else {
            // Moving to another Google account to get around a limit is what Google warns can
            // flag the accounts, and it needs a sign-in in the browser anyway.
            throw CSubError.ioError("Antigravity accounts are not switched to the best one. Pick one yourself: csub switch <name>")
        }
        let profiles = try loadProfiles().profiles.filter { $0.provider == provider }
        guard !profiles.isEmpty else {
            throw CSubError.noProfilesConfigured
        }
        let usage = loadMergedUsage(for: profiles)
        let active = try loadActiveProfileId(provider: provider)
        let selection = ProfileSelector.selectBest(
            profiles: profiles,
            usage: usage,
            activeProfileId: active,
            now: now,
            thresholdPercent: thresholdPercent
        )
        guard let bestId = selection.selectedProfileId else {
            throw CSubError.noAvailableProfile(selection.reason)
        }
        return try switchToProfile(query: bestId, reason: selection.reason)
    }

    // MARK: - Usage

    public func loadUsage() throws -> UsageFile {
        guard FileManager.default.fileExists(atPath: paths.usageFile.path) else {
            return UsageFile()
        }
        let data = try Data(contentsOf: paths.usageFile)
        if data.isEmpty {
            return UsageFile()
        }
        do {
            return try CSubJSON.makeDecoder().decode(UsageFile.self, from: data)
        } catch {
            throw CSubError.invalidJSON("Failed to decode \(paths.usageFile.path): \(error.localizedDescription)")
        }
    }

    /// Merges `usage.json` (from official `statusLine`) with what each tool keeps locally, preferring
    /// whichever reading is fresher: Claude Code's `.claude.json` `cachedUsageUtilization`, and the
    /// rate limits Codex writes into the session logs of each `CODEX_HOME`.
    public func loadMergedUsage(for profiles: [Profile]) -> UsageFile {
        var merged = (try? loadUsage()) ?? UsageFile()
        for profile in profiles {
            let profileURL = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let local: ProfileUsage?
            switch profile.provider {
            case .claude: local = ClaudeSettingsManager.inspectCachedUsage(profileConfigDir: profileURL, paths: paths)
            case .codex: local = CodexUsage.latest(codexHome: profileURL)
            // Read with `agy usage` into usage.json (`AntigravitySync`); agy keeps none on disk.
            case .antigravity: local = nil
            }
            guard let cached = local else {
                continue
            }
            if let existing = merged.profiles[profile.id] {
                // A complete reading lists every limit the account has: a window it leaves out
                // does not apply, so an older reading of that window is not carried over.
                let complete = cached.isComplete == true
                if cached.updatedAt > existing.updatedAt {
                    merged.profiles[profile.id] = ProfileUsage(
                        fiveHour: cached.fiveHour ?? (complete ? nil : existing.fiveHour),
                        sevenDay: cached.sevenDay ?? (complete ? nil : existing.sevenDay),
                        scopedLimits: cached.scopedLimits ?? (complete ? nil : existing.scopedLimits),
                        isComplete: cached.isComplete,
                        updatedAt: cached.updatedAt
                    )
                } else {
                    merged.profiles[profile.id] = ProfileUsage(
                        fiveHour: existing.fiveHour ?? cached.fiveHour,
                        sevenDay: existing.sevenDay ?? cached.sevenDay,
                        scopedLimits: existing.scopedLimits ?? cached.scopedLimits,
                        isComplete: cached.isComplete,
                        updatedAt: existing.updatedAt
                    )
                }
            } else {
                merged.profiles[profile.id] = cached
            }
        }
        return merged
    }

    public func saveUsage(_ usage: UsageFile) throws {
        let data = try CSubJSON.makeEncoder().encode(usage)
        try AtomicFile.write(data, to: paths.usageFile, permissions: 0o644)
    }

    /// Atomically merges new window measurements for `profileId` into `usage.json` under an exclusive file lock.
    @discardableResult
    public func recordUsage(
        profileId: String,
        fiveHour: RateWindow?,
        sevenDay: RateWindow?,
        now: Date = Date()
    ) throws -> ProfileUsage {
        return try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var usage = (try? loadUsage()) ?? UsageFile()
            var entry = usage.profiles[profileId] ?? ProfileUsage(fiveHour: nil, sevenDay: nil, updatedAt: now)

            if let fiveHour {
                entry.fiveHour = fiveHour
            } else if let existing = entry.fiveHour, let resetsAt = existing.resetsAt, now >= resetsAt {
                entry.fiveHour = RateWindow(usedPercentage: 0, resetsAt: nil)
            }

            if let sevenDay {
                entry.sevenDay = sevenDay
            } else if let existing = entry.sevenDay, let resetsAt = existing.resetsAt, now >= resetsAt {
                entry.sevenDay = RateWindow(usedPercentage: 0, resetsAt: nil)
            }

            entry.updatedAt = now
            usage.profiles[profileId] = entry
            try saveUsage(usage)
            UsageHistory.record(entry, profileId: profileId, paths: paths, now: now)
            return entry
        }
    }

    // MARK: - Snapshots

    /// The accounts of one provider, with their limits, and the best one to use next.
    /// `signedOut` names Claude accounts that Claude Code reports signed out (`ClaudeLogin`):
    /// their `.claude.json` still names the account, so that alone would show them signed in.
    public func status(
        provider: Provider = .claude,
        now: Date = Date(),
        thresholdPercent: Double = ProfileSelector.defaultCapThreshold,
        signedOut: Set<String> = []
    ) throws -> (activeProfileId: String?, snapshots: [ProfileSnapshot], selection: SelectionResult) {
        let profiles = try loadProfiles().profiles.filter { $0.provider == provider }
        let usage = loadMergedUsage(for: profiles)
        // Every reading seen is kept for the usage chart; one that adds nothing is skipped.
        for (id, reading) in usage.profiles where profiles.contains(where: { $0.id == id }) {
            UsageHistory.record(reading, profileId: id, paths: paths, now: now)
        }
        let active = try loadActiveProfileId(provider: provider)
        let (rawItems, selection) = ProfileSelector.snapshots(
            profiles: profiles,
            usage: usage,
            activeProfileId: active,
            now: now,
            thresholdPercent: thresholdPercent
        )
        let antigravity = provider == .antigravity ? AntigravityAccounts.load(paths: paths) : AntigravityState()
        let enriched = rawItems.map { item -> ProfileSnapshot in
            let dir = URL(fileURLWithPath: item.profile.configDir, isDirectory: true)
            var copy = item
            switch provider {
            case .antigravity:
                // Signed in once with its Google account; agy holds one of them at a time.
                let info = antigravity.accounts[item.profile.id]
                copy.isSignedIn = info != nil
                copy.accountEmail = info?.email
                copy.plan = info?.plan
                // Never proposed: switching Google accounts to get around a limit is what Google
                // warns can flag them.
                copy.isRecommended = false
            case .claude:
                let acct = ClaudeSettingsManager.inspectAccountStatus(profileConfigDir: dir, paths: paths)
                copy.isSignedIn = acct.isSignedIn && !signedOut.contains(item.profile.id)
                copy.accountEmail = acct.emailAddress
                copy.limitResets = LimitResets.inspect(claudeJson: ClaudeSettingsManager.claudeJsonPath(for: dir, paths: paths))
            case .codex:
                let acct = CodexAccounts.inspect(profile: item.profile, paths: paths)
                copy.isSignedIn = acct.isSignedIn
                copy.accountEmail = acct.email
                copy.plan = acct.plan.map(CodexAccounts.planName)
            }
            return copy
        }
        return (active, enriched, selection)
    }
}
