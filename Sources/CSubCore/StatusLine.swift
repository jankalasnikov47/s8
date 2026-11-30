import Foundation

public struct StatusLinePayload: Sendable {
    public struct WindowData: Sendable {
        public let usedPercentage: Double
        public let resetsAt: Date?
    }

    public let modelDisplayName: String?
    public let contextUsedPercentage: Double?
    public let fiveHour: WindowData?
    public let sevenDay: WindowData?

    public var hasRateLimits: Bool {
        fiveHour != nil || sevenDay != nil
    }
}

public enum StatusLineParser {
    public static func parse(_ data: Data) -> StatusLinePayload? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let modelDict = root["model"] as? [String: Any]
        let modelDisplayName = (modelDict?["display_name"] as? String)
            ?? (modelDict?["id"] as? String)
            ?? (root["model"] as? String)

        let contextDict = root["context_window"] as? [String: Any]
        let contextUsed = doubleValue(contextDict?["used_percentage"])

        let rateLimits = root["rate_limits"] as? [String: Any]
        let fiveHour = parseWindow(rateLimits?["five_hour"] as? [String: Any])
        let sevenDay = parseWindow(rateLimits?["seven_day"] as? [String: Any])

        return StatusLinePayload(
            modelDisplayName: modelDisplayName,
            contextUsedPercentage: contextUsed,
            fiveHour: fiveHour,
            sevenDay: sevenDay
        )
    }

    private static func parseWindow(_ dict: [String: Any]?) -> StatusLinePayload.WindowData? {
        guard let dict, let used = doubleValue(dict["used_percentage"]) else {
            return nil
        }
        let resetsAt = parseTimestamp(dict["resets_at"])
        return StatusLinePayload.WindowData(usedPercentage: used, resetsAt: resetsAt)
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private static func parseTimestamp(_ raw: Any?) -> Date? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let num = doubleValue(raw) {
            if num <= 0 { return nil }
            // Claude Code sends Unix epoch seconds; tolerate milliseconds defensively.
            let seconds = num > 10_000_000_000 ? num / 1000.0 : num
            return Date(timeIntervalSince1970: seconds)
        }
        if let str = raw as? String, !str.isEmpty {
            let isoWithFrac = ISO8601DateFormatter()
            isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = isoWithFrac.date(from: str) { return d }

            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: str) { return d }
        }
        return nil
    }
}

public enum StatusLineProcessor {
    public struct Result: Equatable, Sendable {
        public let profileId: String?
        public let updatedUsage: Bool
        public let output: String
    }

    public static func process(
        stdinData: Data,
        explicitProfileId: String? = nil,
        explicitChainCommand: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        store: CSubStore = CSubStore(),
        now: Date = Date()
    ) -> Result {
        let payload = StatusLineParser.parse(stdinData)
        let resolvedProfile = resolveProfile(
            explicitProfileId: explicitProfileId,
            environment: environment,
            store: store
        )

        // Off: the user's own status line, or none; nothing is recorded and no rule runs.
        if store.isOff {
            let own = (explicitChainCommand ?? resolvedProfile?.chainedStatusLineCommand)
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                .flatMap { runChainedCommand($0, stdinData: stdinData, environment: environment) }
            return Result(profileId: resolvedProfile?.id ?? explicitProfileId, updatedUsage: false, output: own ?? "")
        }

        var updatedUsage = false
        if let payload, payload.hasRateLimits, let profileId = resolvedProfile?.id ?? explicitProfileId ?? (try? store.loadActiveProfileId()) {
            let five = payload.fiveHour.map { RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt) }
            let seven = payload.sevenDay.map { RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt) }
            if (try? store.recordUsage(profileId: profileId, fiveHour: five, sevenDay: seven, now: now)) != nil {
                updatedUsage = true
            }
        }

        // Rules run after every turn, so they work while the menu bar app is closed.
        if updatedUsage {
            _ = try? RuleEngine.apply(store: store, now: now)
        }

        // If user already had a statusLine command configured, chain to it with original stdin
        let chainCmd = explicitChainCommand ?? resolvedProfile?.chainedStatusLineCommand
        if let chainCmd, !chainCmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let chainedOutput = runChainedCommand(chainCmd, stdinData: stdinData, environment: environment) {
                return Result(
                    profileId: resolvedProfile?.id ?? explicitProfileId,
                    updatedUsage: updatedUsage,
                    output: chainedOutput
                )
            }
        }

        let displayLabel = resolvedProfile?.name ?? resolvedProfile?.id ?? explicitProfileId ?? (try? store.loadActiveProfileId())
        var formatted = formatDefaultLine(
            profileLabel: displayLabel,
            payload: payload,
            cachedUsage: resolvedProfile.flatMap { (try? store.loadUsage())?.profiles[$0.id] },
            now: now
        )
        // For ten minutes after a rule acted, the running session says so.
        if let event = store.loadRuleState().lastEvent, now.timeIntervalSince(event.at) < 600 {
            let target = event.profileId.flatMap { try? store.profile(matching: $0) }?.name ?? event.profileId ?? ""
            if let projects = event.projects {
                // About pinned projects: every session shows this, so it names them.
                switch event.kind {
                case .switched, .switchedBack: formatted += " · ⇄ \(projects): \(target)"
                case .ranOut: formatted += " · \(target) ran out (\(projects))"
                case .fableRouted, .fableSwitchedBack: formatted += " · ⇄ Fable in \(projects): \(target)"
                case .fableRanOut: formatted += " · Fable out in \(projects)"
                case .allOut, .allFableOut: break
                }
            } else {
                switch event.kind {
                case .switched, .switchedBack: formatted += " · ⇄ new sessions: \(target)"
                case .ranOut:
                    formatted += event.suggestedProfileId.map { " · \(target) ran out: csub switch \($0)" } ?? " · \(target) ran out"
                case .allOut: formatted += " · every account is out"
                case .fableRouted, .fableSwitchedBack: formatted += " · ⇄ Fable: \(target)"
                case .fableRanOut:
                    formatted += event.suggestedProfileId.map { " · Fable out: csub switch \($0) --fable" } ?? " · Fable out"
                case .allFableOut: formatted += " · every account is out of Fable"
                }
            }
        }

        return Result(
            profileId: resolvedProfile?.id ?? explicitProfileId,
            updatedUsage: updatedUsage,
            output: formatted
        )
    }

    public static func resolveProfile(
        explicitProfileId: String?,
        environment: [String: String],
        store: CSubStore
    ) -> Profile? {
        if let explicitProfileId, !explicitProfileId.isEmpty,
           let matched = try? store.profile(matching: explicitProfileId) {
            return matched
        }
        if let envDir = environment["CLAUDE_CONFIG_DIR"], !envDir.isEmpty {
            if let matched = try? store.profile(forConfigDir: envDir) {
                return matched
            }
        } else {
            // Default `~/.claude` profile when CLAUDE_CONFIG_DIR is unset
            if let matched = try? store.profile(forConfigDir: store.paths.defaultClaudeDir.path) {
                return matched
            }
        }
        if let activeId = try? store.loadActiveProfileId(),
           let matched = try? store.profile(matching: activeId) {
            return matched
        }
        return nil
    }

    public static func formatDefaultLine(
        profileLabel: String?,
        payload: StatusLinePayload?,
        cachedUsage: ProfileUsage?,
        now: Date
    ) -> String {
        var segments: [String] = []

        if let label = profileLabel, !label.isEmpty {
            segments.append("[\(label)]")
        }

        if let model = payload?.modelDisplayName, !model.isEmpty {
            segments.append(model)
        }

        let eff5: EffectiveWindow? = {
            if let live5 = payload?.fiveHour {
                return ProfileSelector.effectiveWindow(RateWindow(usedPercentage: live5.usedPercentage, resetsAt: live5.resetsAt), now: now)
            }
            if let cached5 = cachedUsage?.fiveHour {
                return ProfileSelector.effectiveWindow(cached5, now: now)
            }
            return nil
        }()

        let eff7: EffectiveWindow? = {
            if let live7 = payload?.sevenDay {
                return ProfileSelector.effectiveWindow(RateWindow(usedPercentage: live7.usedPercentage, resetsAt: live7.resetsAt), now: now)
            }
            if let cached7 = cachedUsage?.sevenDay {
                return ProfileSelector.effectiveWindow(cached7, now: now)
            }
            return nil
        }()

        if let eff5 {
            let pct = CSubFormatting.formatPercent(eff5.usedPercentage)
            if let reset = eff5.resetsAt {
                segments.append("5h \(pct) (\(CSubFormatting.formatCountdown(until: reset, now: now)))")
            } else {
                segments.append("5h \(pct)")
            }
        }

        if let eff7 {
            let pct = CSubFormatting.formatPercent(eff7.usedPercentage)
            if let reset = eff7.resetsAt {
                segments.append("7d \(pct) (\(CSubFormatting.formatCountdown(until: reset, now: now)))")
            } else {
                segments.append("7d \(pct)")
            }
        }

        if let ctx = payload?.contextUsedPercentage {
            segments.append("ctx \(CSubFormatting.formatPercent(ctx))")
        }

        if segments.isEmpty {
            return "csub"
        }
        if segments.count == 1 {
            return segments[0]
        }
        if segments[0].hasPrefix("[") {
            let prefix = segments[0]
            let rest = segments.dropFirst().joined(separator: " · ")
            return "\(prefix) \(rest)"
        }
        return segments.joined(separator: " · ")
    }

    private static func runChainedCommand(
        _ command: String,
        stdinData: Data,
        environment: [String: String]
    ) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment

        let inPipe = Pipe()
        let outPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            if !stdinData.isEmpty {
                inPipe.fileHandleForWriting.write(stdinData)
            }
            try? inPipe.fileHandleForWriting.close()
            process.waitUntilExit()
            let outputData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: outputData, encoding: .utf8)?.trimmingCharacters(in: .newlines) ?? ""
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }
}
