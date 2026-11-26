import Foundation

/// What the user wants to happen when the selected account runs out (Pen board G06).
/// Stored in `~/.config/csub/rules.json`; no secrets.
public struct Rules: Codable, Equatable, Sendable {
    public enum OnOut: String, Codable, CaseIterable, Sendable {
        /// Switch new sessions to the account with the soonest weekly reset (`csub best`), without asking.
        case switchToBest = "best"
        /// Switch to the first account in `order` that still has quota, without asking.
        case switchInOrder = "order"
        /// Stay on the account and ask: name the best account to switch to; the user switches.
        /// The default: switching accounts on its own is left to an explicit choice.
        case notifyOnly = "notify"
    }

    /// An account counts as out at this share used, on the 5-hour or the weekly window or a model
    /// limit (Fable's own weekly limit, for example).
    public var thresholdPercent: Double
    public var onOut: OnOut
    /// After a rule switched away, return once the account it left has quota again.
    public var switchBack: Bool
    /// Post a notification when a rule switches, or when every account is out.
    public var notify: Bool
    /// Profile ids, first choice first. Accounts missing here follow in `profiles.json` order.
    public var order: [String]
    /// Remind an hour before a weekly or model limit resets, or a 5-hour limit that ran out (Pen G17).
    public var remindResets: Bool

    public init(
        thresholdPercent: Double = ProfileSelector.defaultCapThreshold,
        onOut: OnOut = .notifyOnly,
        switchBack: Bool = true,
        notify: Bool = true,
        order: [String] = [],
        remindResets: Bool = true
    ) {
        self.thresholdPercent = thresholdPercent
        self.onOut = onOut
        self.switchBack = switchBack
        self.notify = notify
        self.order = order
        self.remindResets = remindResets
    }

    public init(from decoder: Decoder) throws {
        let defaults = Rules()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        thresholdPercent = try c.decodeIfPresent(Double.self, forKey: .thresholdPercent) ?? defaults.thresholdPercent
        onOut = (try? c.decodeIfPresent(OnOut.self, forKey: .onOut)) ?? defaults.onOut
        switchBack = try c.decodeIfPresent(Bool.self, forKey: .switchBack) ?? defaults.switchBack
        notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? defaults.notify
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? defaults.order
        remindResets = try c.decodeIfPresent(Bool.self, forKey: .remindResets) ?? defaults.remindResets
    }

    /// `order` resolved against the registered profiles.
    public func resolvedOrder(profiles: [Profile]) -> [String] {
        let known = Set(profiles.map(\.id))
        var out = order.filter { known.contains($0) }
        for profile in profiles where !out.contains(profile.id) {
            out.append(profile.id)
        }
        return out
    }
}

/// What the rules did last, kept in `~/.config/csub/rule-state.json`.
public struct RuleState: Codable, Equatable, Sendable {
    /// Set when a rule switched away from an account; a manual switch clears it.
    public var autoSwitchedFrom: String?
    public var autoSwitchedTo: String?
    /// Accounts already reported as out, so a notice is posted once per run-out.
    public var reportedOut: [String]
    public var allOutReported: Bool
    /// Set when a rule routed Fable sessions away while regular quota remained on `fableRoutedFrom`.
    public var fableRoutedFrom: String?
    public var fableRoutedTo: String?
    /// Accounts already reported as Fable-only-out, so a notice is posted once per run-out.
    public var reportedFableOut: [String]
    public var allFableOutReported: Bool
    public var lastEvent: RuleEvent?

    public init(
        autoSwitchedFrom: String? = nil,
        autoSwitchedTo: String? = nil,
        reportedOut: [String] = [],
        allOutReported: Bool = false,
        fableRoutedFrom: String? = nil,
        fableRoutedTo: String? = nil,
        reportedFableOut: [String] = [],
        allFableOutReported: Bool = false,
        lastEvent: RuleEvent? = nil
    ) {
        self.autoSwitchedFrom = autoSwitchedFrom
        self.autoSwitchedTo = autoSwitchedTo
        self.reportedOut = reportedOut
        self.allOutReported = allOutReported
        self.fableRoutedFrom = fableRoutedFrom
        self.fableRoutedTo = fableRoutedTo
        self.reportedFableOut = reportedFableOut
        self.allFableOutReported = allFableOutReported
        self.lastEvent = lastEvent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoSwitchedFrom = try c.decodeIfPresent(String.self, forKey: .autoSwitchedFrom)
        autoSwitchedTo = try c.decodeIfPresent(String.self, forKey: .autoSwitchedTo)
        reportedOut = try c.decodeIfPresent([String].self, forKey: .reportedOut) ?? []
        allOutReported = try c.decodeIfPresent(Bool.self, forKey: .allOutReported) ?? false
        fableRoutedFrom = try c.decodeIfPresent(String.self, forKey: .fableRoutedFrom)
        fableRoutedTo = try c.decodeIfPresent(String.self, forKey: .fableRoutedTo)
        reportedFableOut = try c.decodeIfPresent([String].self, forKey: .reportedFableOut) ?? []
        allFableOutReported = try c.decodeIfPresent(Bool.self, forKey: .allFableOutReported) ?? false
        lastEvent = try c.decodeIfPresent(RuleEvent.self, forKey: .lastEvent)
    }
}

public struct RuleEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case switched, switchedBack, ranOut, allOut
        case fableRouted, fableSwitchedBack, fableRanOut, allFableOut
    }

    public let id: String
    public let kind: Kind
    /// The account new sessions use after the event (or the Fable account for `fableRouted`).
    public let profileId: String?
    /// The account a notice proposes to switch or route to; the user approves the switch.
    public let suggestedProfileId: String?
    public let message: String
    public let at: Date

    public init(kind: Kind, profileId: String?, suggestedProfileId: String? = nil, message: String, at: Date) {
        self.id = UUID().uuidString
        self.kind = kind
        self.profileId = profileId
        self.suggestedProfileId = suggestedProfileId
        self.message = message
        self.at = at
    }
}

public enum RuleEngine {
    public enum Action: Equatable, Sendable {
        case none
        case switchTo(profileId: String, kind: RuleEvent.Kind, message: String)
        case routeFableTo(profileId: String, kind: RuleEvent.Kind, message: String)
        case clearFableRoute(kind: RuleEvent.Kind, message: String)
        case notice(kind: RuleEvent.Kind, message: String, suggestedProfileId: String? = nil)
    }

    /// Decides what the rules do in this state. Pure: `apply` performs the result.
    /// Regular limits (5-hour + weekly) switch the whole account; when only Fable runs out while
    /// regular quota remains, only Fable sessions are routed to another account.
    public static func decide(
        rules: Rules,
        snapshots: [ProfileSnapshot],
        activeId: String?,
        fableRouteId: String? = nil,
        rankedAvailableIds: [String],
        state: RuleState
    ) -> (action: Action, state: RuleState) {
        var state = state
        let byId = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.profile.id, $0) })
        let usable = { (id: String) -> Bool in byId[id].map { $0.isAvailable && $0.isSignedIn } ?? false }
        let usableFable = { (id: String) -> Bool in byId[id].map { $0.isFableAvailable && $0.isSignedIn } ?? false }
        let name = { (id: String) -> String in byId[id]?.profile.name ?? id }
        let confirmed = { (id: String) -> Bool in byId[id]?.isConfirmed ?? false }

        // Accounts with quota again may be reported again the next time they run out.
        state.reportedOut.removeAll { usable($0) }
        if snapshots.contains(where: { usable($0.profile.id) }) {
            state.allOutReported = false
        }
        state.reportedFableOut.removeAll { usableFable($0) }
        if snapshots.contains(where: { usableFable($0.profile.id) }) {
            state.allFableOutReported = false
        }

        // A manual switch, or a removed account, ends the automatic switch.
        if let to = state.autoSwitchedTo, to != activeId || byId[to] == nil {
            state.autoSwitchedFrom = nil
            state.autoSwitchedTo = nil
        }

        let effectiveFableRoute: String? = {
            guard let id = fableRouteId, id != activeId, byId[id] != nil else { return nil }
            return id
        }()
        if let fTo = state.fableRoutedTo, fTo != effectiveFableRoute || byId[fTo] == nil {
            state.fableRoutedFrom = nil
            state.fableRoutedTo = nil
        }

        guard let activeId, let activeSnap = byId[activeId] else {
            return (.none, state)
        }

        // 1. Regular quota (5h + 7d): affects all models.
        if !usable(activeId) {
            // Accounts with quota, best first (ranked: both windows with a reading come first).
            let pool = rules.onOut == .switchInOrder ? rules.resolvedOrder(profiles: snapshots.map(\.profile)) : rankedAvailableIds
            let options = pool.filter { $0 != activeId && usable($0) }

            // A rule switches on its own only when the user chose that, and only to an account
            // whose limits it can see: one without a 5-hour reading may be capped there.
            if rules.onOut != .notifyOnly, let target = options.first(where: confirmed) {
                state.autoSwitchedFrom = state.autoSwitchedFrom ?? activeId
                state.autoSwitchedTo = target
                return (.switchTo(profileId: target, kind: .switched, message: "\(name(activeId)) ran out. New sessions now use \(name(target))."), state)
            }
            // Otherwise ask, once per run-out, naming the best account to switch to.
            if let suggestion = options.first {
                guard !state.reportedOut.contains(activeId) else { return (.none, state) }
                state.reportedOut.append(activeId)
                let caveat = confirmed(suggestion) ? "" : " (its 5-hour window has no reading)"
                return (.notice(kind: .ranOut, message: "\(name(activeId)) ran out. Switch new sessions to \(name(suggestion))\(caveat)?", suggestedProfileId: suggestion), state)
            }
            guard !state.allOutReported else { return (.none, state) }
            state.allOutReported = true
            return (.notice(kind: .allOut, message: "Every account is out. New sessions stay on \(name(activeId)) until a limit resets."), state)
        }

        // 2. Switch back regular sessions once the account we left has regular quota again.
        if rules.switchBack, let from = state.autoSwitchedFrom, state.autoSwitchedTo == activeId, from != activeId, usable(from) {
            state.autoSwitchedFrom = nil
            state.autoSwitchedTo = nil
            return (.switchTo(profileId: from, kind: .switchedBack, message: "\(name(from)) has quota again. New sessions use it again."), state)
        }

        // 3. Model-aware Fable routing (Claude only): active account still has regular quota.
        guard activeSnap.profile.provider == .claude else {
            return (.none, state)
        }

        // Return Fable to the active account once its Fable limit resets.
        if rules.switchBack,
           let routeId = effectiveFableRoute,
           let from = state.fableRoutedFrom,
           state.fableRoutedTo == routeId,
           from == activeId,
           usableFable(activeId) {
            state.fableRoutedFrom = nil
            state.fableRoutedTo = nil
            return (.clearFableRoute(kind: .fableSwitchedBack, message: "\(name(activeId)) has Fable quota again. Fable sessions use it again."), state)
        }

        // Fable follows the user's order in every mode: the first account in the order, other than
        // the selected one, that has Fable left. An account counts once its Fable or weekly limit
        // has a reading; a missing 5-hour reading only means that window has not started.
        let fableOrder = rules.resolvedOrder(profiles: snapshots.map(\.profile)).filter { $0 != activeId }
        let fableReadable = { (id: String) -> Bool in
            guard let s = byId[id] else { return false }
            return s.isConfirmed || s.sevenDay.isKnown || s.scopedLimits.contains { $0.name.caseInsensitiveCompare("Fable") == .orderedSame && $0.window.isKnown }
        }

        let currentFableId = effectiveFableRoute ?? activeId

        // A route the rules made moves up to an account earlier in the order once that one has
        // Fable again. A Fable account the user picked by hand is left alone.
        if rules.onOut != .notifyOnly,
           let routeId = effectiveFableRoute,
           state.fableRoutedTo == routeId,
           usableFable(routeId),
           let routeIndex = fableOrder.firstIndex(of: routeId),
           let earlier = fableOrder.prefix(routeIndex).first(where: { usableFable($0) && fableReadable($0) }) {
            state.fableRoutedTo = earlier
            return (.routeFableTo(
                profileId: earlier,
                kind: .fableRouted,
                message: "\(name(earlier)) comes first in your order and has Fable left. Fable sessions now use \(name(earlier)); other models stay on \(name(activeId))."
            ), state)
        }

        if !usableFable(currentFableId) {
            // If we were routed to another account that just ran out of Fable, and the main account has Fable again, return home.
            if effectiveFableRoute != nil && usableFable(activeId) {
                state.fableRoutedFrom = nil
                state.fableRoutedTo = nil
                return (.clearFableRoute(kind: .fableSwitchedBack, message: "\(name(currentFableId)) ran out of Fable. Fable sessions return to \(name(activeId))."), state)
            }

            let fableOptions = fableOrder.filter { $0 != currentFableId && usableFable($0) }

            if rules.onOut != .notifyOnly, let target = fableOptions.first(where: fableReadable) {
                state.fableRoutedFrom = state.fableRoutedFrom ?? activeId
                state.fableRoutedTo = target
                return (.routeFableTo(
                    profileId: target,
                    kind: .fableRouted,
                    message: "\(name(currentFableId)) ran out of Fable. Fable sessions now use \(name(target)); other models stay on \(name(activeId))."
                ), state)
            }
            if let suggestion = fableOptions.first {
                guard !state.reportedFableOut.contains(currentFableId) else { return (.none, state) }
                state.reportedFableOut.append(currentFableId)
                let caveat = fableReadable(suggestion) ? "" : " (its limits have no reading yet)"
                return (.notice(
                    kind: .fableRanOut,
                    message: "\(name(currentFableId)) ran out of Fable. Route Fable sessions to \(name(suggestion))\(caveat)? Other models stay on \(name(activeId)).",
                    suggestedProfileId: suggestion
                ), state)
            }
            guard !state.allFableOutReported else { return (.none, state) }
            state.allFableOutReported = true
            return (.notice(
                kind: .allFableOut,
                message: "Every account is out of Fable. Other models stay on \(name(activeId)) until Fable resets."
            ), state)
        }

        return (.none, state)
    }

    /// Loads the state, decides and performs the switch. Returns the event, if anything happened.
    /// Each provider is decided on its own: an OpenAI account only switches to another OpenAI account.
    /// Called after every Claude Code turn (status line, Claude only) and by the menu bar app.
    @discardableResult
    public static func apply(store: CSubStore, provider: Provider = .claude, now: Date = Date()) throws -> RuleEvent? {
        try AtomicFile.withFileLock(at: store.paths.rulesLockFile) {
            let rules = store.loadRules()
            let (activeId, snapshots, selection) = try store.status(provider: provider, now: now, thresholdPercent: rules.thresholdPercent)
            var fableRouteId: String? = nil
            if provider == .claude {
                let profiles = snapshots.map(\.profile)
                let rawFable = try store.loadFableProfileId()
                if let rawFable, rawFable == activeId || !profiles.contains(where: { $0.id == rawFable }) {
                    // Clean up redundant or dangling Fable override quietly.
                    try store.clearFableProfile()
                } else {
                    fableRouteId = rawFable
                }
            }

            let before = store.loadRuleState(provider: provider)
            let (action, after) = decide(
                rules: rules,
                snapshots: snapshots,
                activeId: activeId,
                fableRouteId: fableRouteId,
                rankedAvailableIds: selection.rankedAvailableIds,
                state: before
            )

            var state = after
            var event: RuleEvent?
            switch action {
            case .none:
                break
            case let .switchTo(profileId, kind, message):
                try store.switchToProfile(query: profileId, reason: message, byRule: true)
                if provider == .claude, state.fableRoutedTo == profileId {
                    state.fableRoutedFrom = nil
                    state.fableRoutedTo = nil
                }
                event = RuleEvent(kind: kind, profileId: profileId, message: message, at: now)
                // If we just switched (or switched back) to a Claude account that has regular quota
                // but is out of Fable, keep `active-fable` in sync immediately.
                if provider == .claude {
                    let postFable = try store.loadFableProfileId()
                    let (fableAction, postState) = decide(
                        rules: rules,
                        snapshots: snapshots,
                        activeId: profileId,
                        fableRouteId: postFable,
                        rankedAvailableIds: selection.rankedAvailableIds,
                        state: state
                    )
                    state = postState
                    switch fableAction {
                    case let .routeFableTo(fableTarget, _, fableMsg):
                        try store.switchFableToProfile(query: fableTarget, reason: fableMsg, byRule: true)
                    case .clearFableRoute:
                        try store.clearFableRoute(byRule: true)
                    case .none, .switchTo, .notice:
                        break
                    }
                }
            case let .routeFableTo(profileId, kind, message):
                try store.switchFableToProfile(query: profileId, reason: message, byRule: true)
                event = RuleEvent(kind: kind, profileId: profileId, message: message, at: now)
            case let .clearFableRoute(kind, message):
                try store.clearFableRoute(byRule: true)
                event = RuleEvent(kind: kind, profileId: activeId, message: message, at: now)
            case let .notice(kind, message, suggestedProfileId):
                event = RuleEvent(kind: kind, profileId: activeId, suggestedProfileId: suggestedProfileId, message: message, at: now)
            }
            if let event {
                state.lastEvent = event
            }
            if state != before {
                try store.saveRuleState(state, provider: provider)
            }
            return event
        }
    }
}

extension CSubStore {
    public func loadRules() -> Rules {
        guard let data = try? Data(contentsOf: paths.rulesFile), !data.isEmpty,
              let rules = try? CSubJSON.makeDecoder().decode(Rules.self, from: data) else {
            return Rules()
        }
        return rules
    }

    public func saveRules(_ rules: Rules) throws {
        var clamped = rules
        clamped.thresholdPercent = min(100, max(50, rules.thresholdPercent))
        try AtomicFile.write(CSubJSON.makeEncoder().encode(clamped), to: paths.rulesFile, permissions: 0o644)
    }

    public func loadRuleState(provider: Provider = .claude) -> RuleState {
        guard let data = try? Data(contentsOf: paths.ruleStateFile(for: provider)), !data.isEmpty,
              let state = try? CSubJSON.makeDecoder().decode(RuleState.self, from: data) else {
            return RuleState()
        }
        return state
    }

    public func saveRuleState(_ state: RuleState, provider: Provider = .claude) throws {
        try AtomicFile.write(CSubJSON.makeEncoder().encode(state), to: paths.ruleStateFile(for: provider), permissions: 0o644)
    }
}
