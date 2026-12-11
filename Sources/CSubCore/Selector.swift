import Foundation

public enum ProfileSelector {
    public static let defaultCapThreshold: Double = 95.0

    private struct CandidateEval {
        let profile: Profile
        let fiveHour: EffectiveWindow
        let sevenDay: EffectiveWindow
        /// Fable's own weekly limit, when reported.
        let fable: EffectiveWindow?
        let scope: UsageScope
        let isAvailable: Bool
        let isConfirmed: Bool

        /// Every window relevant to `scope` with a reading; an unread window is unknown, not 0 %.
        var knownWindows: [EffectiveWindow] {
            let base: [EffectiveWindow]
            switch scope {
            case .regular:
                base = [fiveHour, sevenDay]
            case .fable:
                base = [fiveHour, sevenDay] + (fable.map { [$0] } ?? [])
            }
            return base.filter(\.isKnown)
        }

        /// The weekly reset to spend first for `scope` (Fable's reset when routing Fable, else 7-day).
        var primaryWeeklyReset: Date? {
            switch scope {
            case .regular: return sevenDay.resetsAt
            case .fable: return fable?.resetsAt ?? sevenDay.resetsAt
            }
        }

        var bottleneckRemaining: Double {
            knownWindows.map(\.remainingPercentage).min() ?? 100
        }

        var combinedRemaining: Double {
            knownWindows.map(\.remainingPercentage).reduce(0, +)
        }

        /// For a capped profile, when its blocking window(s) will clear.
        func blockingResetDate(threshold: Double) -> Date? {
            knownWindows
                .filter { $0.usedPercentage >= threshold }
                .compactMap(\.resetsAt)
                .max()
        }
    }

    static func fableWindow(in scoped: [EffectiveScopedWindow]) -> EffectiveWindow? {
        scoped.first { $0.name.lowercased().contains("fable") }?.window
    }

    /// Out when any window relevant to `scope` with a reading is at the threshold.
    /// Regular models check 5-hour and weekly; Fable also checks Fable's own scoped weekly limit.
    static func isAvailable(
        fiveHour: EffectiveWindow,
        sevenDay: EffectiveWindow,
        scoped: [EffectiveScopedWindow],
        scope: UsageScope = .regular,
        threshold: Double
    ) -> Bool {
        let windows: [EffectiveWindow]
        switch scope {
        case .regular:
            windows = [fiveHour, sevenDay]
        case .fable:
            windows = [fiveHour, sevenDay] + (fableWindow(in: scoped).map { [$0] } ?? [])
        }
        return !windows.contains { $0.isKnown && $0.usedPercentage >= threshold }
    }

    /// Every limit the account has is read. A Codex reading lists every window the plan has (Pro
    /// Lite: weekly only), and so does a Claude Code reading with a `limits` list (`isComplete`):
    /// a plan with weekly limits only shows `five_hour: null` there and no 5-hour limit. Without
    /// that list a missing 5-hour window is unread, and the account may be capped there, so it is
    /// not taken for certain.
    static func isConfirmed(_ profile: Profile, fiveHour: EffectiveWindow, sevenDay: EffectiveWindow, isComplete: Bool = false) -> Bool {
        profile.provider == .codex || isComplete ? (fiveHour.isKnown || sevenDay.isKnown) : (fiveHour.isKnown && sevenDay.isKnown)
    }

    static func scopedWindows(_ record: ProfileUsage?, now: Date) -> [EffectiveScopedWindow] {
        (record?.scopedLimits ?? []).map { scoped in
            EffectiveScopedWindow(
                name: scoped.name,
                window: effectiveWindow(RateWindow(usedPercentage: scoped.usedPercentage, resetsAt: scoped.resetsAt), now: now),
                windowMinutes: scoped.windowMinutes
            )
        }
    }

    public static func effectiveWindow(_ window: RateWindow?, now: Date) -> EffectiveWindow {
        guard let window else {
            return EffectiveWindow(usedPercentage: 0.0, resetsAt: nil, isExpired: false, isKnown: false)
        }
        if let resetsAt = window.resetsAt, now >= resetsAt {
            return EffectiveWindow(usedPercentage: 0.0, resetsAt: nil, isExpired: true, isKnown: true)
        }
        return EffectiveWindow(
            usedPercentage: window.usedPercentage,
            resetsAt: window.resetsAt,
            isExpired: false,
            isKnown: true
        )
    }

    public static func selectBest(
        profiles: [Profile],
        usage: UsageFile,
        activeProfileId: String?,
        now: Date = Date(),
        thresholdPercent: Double = defaultCapThreshold,
        excludingProfileIds: Set<String> = [],
        scope: UsageScope = .regular
    ) -> SelectionResult {
        let candidates = profiles.filter { !excludingProfileIds.contains($0.id) }
        guard !candidates.isEmpty else {
            return SelectionResult(
                selectedProfileId: nil,
                selectedProfileName: nil,
                reason: profiles.isEmpty
                    ? "No profiles configured."
                    : "No other profiles available.",
                thresholdPercent: thresholdPercent,
                nextResetProfileId: nil,
                nextResetAt: nil,
                rankedAvailableIds: [],
                cappedIds: []
            )
        }

        let evals: [CandidateEval] = candidates.map { profile in
            let record = usage.profiles[profile.id]
            let eff5 = effectiveWindow(record?.fiveHour, now: now)
            let eff7 = effectiveWindow(record?.sevenDay, now: now)
            let scoped = scopedWindows(record, now: now)
            return CandidateEval(
                profile: profile,
                fiveHour: eff5,
                sevenDay: eff7,
                fable: fableWindow(in: scoped),
                scope: scope,
                isAvailable: isAvailable(fiveHour: eff5, sevenDay: eff7, scoped: scoped, scope: scope, threshold: thresholdPercent),
                isConfirmed: isConfirmed(profile, fiveHour: eff5, sevenDay: eff7, isComplete: record?.isComplete ?? false)
            )
        }

        let available = evals.filter(\.isAvailable)
        let capped = evals.filter { !$0.isAvailable }

        let soonestUnblock: (String, Date)? = capped
            .compactMap { eval -> (String, Date)? in
                guard let reset = eval.blockingResetDate(threshold: thresholdPercent) else { return nil }
                return (eval.profile.id, reset)
            }
            .min(by: { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                return lhs.0 < rhs.0
            })

        let rankedAvailable = available.sorted { a, b in
            // 0. Accounts whose limits are all read first.
            if a.isConfirmed != b.isConfirmed {
                return a.isConfirmed
            }
            // 1. Soonest active weekly reset first (use expiring quota before a fresh window)
            if let cmp = compareOptionalSoonest(a.primaryWeeklyReset, b.primaryWeeklyReset) {
                return cmp
            }
            // 2. Soonest active 5-hour reset next
            if let cmp = compareOptionalSoonest(a.fiveHour.resetsAt, b.fiveHour.resetsAt) {
                return cmp
            }
            // 3. Most remaining headroom (highest bottleneck remaining, then combined remaining)
            if abs(a.bottleneckRemaining - b.bottleneckRemaining) > 0.001 {
                return a.bottleneckRemaining > b.bottleneckRemaining
            }
            if abs(a.combinedRemaining - b.combinedRemaining) > 0.001 {
                return a.combinedRemaining > b.combinedRemaining
            }
            // 4. Prefer currently active profile on exact tie, then alphabetical id
            let aIsActive = a.profile.id == activeProfileId
            let bIsActive = b.profile.id == activeProfileId
            if aIsActive != bIsActive {
                return aIsActive
            }
            return a.profile.id < b.profile.id
        }

        guard let winner = rankedAvailable.first else {
            let scopeNoun = scope == .fable ? "out of Fable" : "at or near cap"
            let reason: String
            if let (resetId, resetAt) = soonestUnblock {
                let countdown = CSubFormatting.formatCountdown(until: resetAt, now: now)
                reason = "All profiles are \(scopeNoun) (>= \(CSubFormatting.formatPercent(thresholdPercent))). Next reset: \(resetId) in \(countdown)."
            } else {
                reason = "All profiles are \(scopeNoun) (>= \(CSubFormatting.formatPercent(thresholdPercent)))."
            }
            return SelectionResult(
                selectedProfileId: nil,
                selectedProfileName: nil,
                reason: reason,
                thresholdPercent: thresholdPercent,
                nextResetProfileId: soonestUnblock?.0,
                nextResetAt: soonestUnblock?.1,
                rankedAvailableIds: [],
                cappedIds: capped.map(\.profile.id)
            )
        }

        let reason = describeWinner(
            winner: winner,
            totalAvailable: rankedAvailable.count,
            cappedCount: capped.count,
            unreadCount: available.filter { !$0.isConfirmed }.count,
            now: now
        )
        return SelectionResult(
            selectedProfileId: winner.profile.id,
            selectedProfileName: winner.profile.name,
            reason: reason,
            thresholdPercent: thresholdPercent,
            nextResetProfileId: soonestUnblock?.0,
            nextResetAt: soonestUnblock?.1,
            rankedAvailableIds: rankedAvailable.map(\.profile.id),
            cappedIds: capped.map(\.profile.id)
        )
    }

    public static func snapshots(
        profiles: [Profile],
        usage: UsageFile,
        activeProfileId: String?,
        now: Date = Date(),
        thresholdPercent: Double = defaultCapThreshold
    ) -> (snapshots: [ProfileSnapshot], selection: SelectionResult) {
        let selection = selectBest(
            profiles: profiles,
            usage: usage,
            activeProfileId: activeProfileId,
            now: now,
            thresholdPercent: thresholdPercent
        )

        let items: [ProfileSnapshot] = profiles.map { profile in
            let record = usage.profiles[profile.id]
            let eff5 = effectiveWindow(record?.fiveHour, now: now)
            let eff7 = effectiveWindow(record?.sevenDay, now: now)
            let effScoped = scopedWindows(record, now: now)
            var snapshot = ProfileSnapshot(
                profile: profile,
                isActive: profile.id == activeProfileId,
                isRecommended: profile.id == selection.selectedProfileId,
                isAvailable: isAvailable(fiveHour: eff5, sevenDay: eff7, scoped: effScoped, scope: .regular, threshold: thresholdPercent),
                isFableAvailable: isAvailable(fiveHour: eff5, sevenDay: eff7, scoped: effScoped, scope: .fable, threshold: thresholdPercent),
                isConfirmed: isConfirmed(profile, fiveHour: eff5, sevenDay: eff7, isComplete: record?.isComplete ?? false),
                fiveHour: eff5,
                sevenDay: eff7,
                scopedLimits: effScoped,
                lastUpdatedAt: record?.updatedAt
            )
            snapshot.windowsLabel = record?.windowsLabel
            return snapshot
        }

        return (items, selection)
    }

    /// Returns `true` if `a` should rank ahead of `b`, `false` if `b` ahead of `a`, or `nil` if tied.
    /// An active reset timestamp (non-nil) ranks ahead of no active reset (nil);
    /// among two non-nil timestamps, the earlier timestamp ranks first.
    private static func compareOptionalSoonest(_ a: Date?, _ b: Date?) -> Bool? {
        switch (a, b) {
        case let (da?, db?):
            if abs(da.timeIntervalSince(db)) < 1.0 {
                return nil
            }
            return da < db
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return nil
        }
    }

    private static func describeWinner(
        winner: CandidateEval,
        totalAvailable: Int,
        cappedCount: Int,
        unreadCount: Int,
        now: Date
    ) -> String {
        // An account with no 5-hour limit (a complete reading that lists none) names only its week.
        let five = winner.fiveHour.isKnown ? "5h \(CSubFormatting.formatPercent(winner.fiveHour.usedPercentage)), "
            : winner.isConfirmed ? "" : "5h no reading, "
        let seven = winner.sevenDay.isKnown ? CSubFormatting.formatPercent(winner.sevenDay.usedPercentage) : "no reading"
        let fablePart = winner.scope == .fable ? winner.fable.flatMap { $0.isKnown ? ", Fable \(CSubFormatting.formatPercent($0.usedPercentage))" : nil } ?? "" : ""
        let usageSummary = "\(five)7d \(seven)\(fablePart)"
        if !winner.fiveHour.isKnown && !winner.sevenDay.isKnown {
            return "No usage reading yet: it may be at a limit"
        }
        if !winner.isConfirmed {
            return "Best known, but its 5-hour window has no reading (\(usageSummary))"
        }
        if totalAvailable == 1 && cappedCount > 0 {
            return winner.scope == .fable
                ? "Only profile with Fable quota (\(usageSummary))"
                : "Only profile under cap (\(usageSummary))"
        }
        if let reset7 = winner.primaryWeeklyReset {
            let cd = CSubFormatting.formatCountdown(until: reset7, now: now)
            // Ranked first for having every limit read, not for the reset alone.
            let among = unreadCount > 0 ? " of the accounts with every limit read" : ""
            let kind = winner.scope == .fable ? "Fable" : "weekly"
            return "Soonest active \(kind) reset\(among) (in \(cd); \(usageSummary))"
        }
        if let reset5 = winner.fiveHour.resetsAt {
            let cd = CSubFormatting.formatCountdown(until: reset5, now: now)
            return "Soonest active 5h reset (in \(cd); \(usageSummary))"
        }
        return "Most remaining headroom (\(CSubFormatting.formatPercent(winner.bottleneckRemaining)) free; \(usageSummary))"
    }
}
