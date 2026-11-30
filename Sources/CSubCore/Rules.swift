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
        thresholdPercent = Self.clampedThreshold(try c.decodeIfPresent(Double.self, forKey: .thresholdPercent) ?? defaults.thresholdPercent)
        onOut = (try? c.decodeIfPresent(OnOut.self, forKey: .onOut)) ?? defaults.onOut
        switchBack = try c.decodeIfPresent(Bool.self, forKey: .switchBack) ?? defaults.switchBack
        notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? defaults.notify
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? defaults.order
        remindResets = try c.decodeIfPresent(Bool.self, forKey: .remindResets) ?? defaults.remindResets
    }

    /// The share used at which an account counts as out is kept between 50 and 100: a hand-edited
    /// 0 would call every account out.
    public static func clampedThreshold(_ percent: Double) -> Double {
        min(100, max(50, percent))
    }

    /// `order` resolved against the registered profiles: each one once, unknown ids dropped.
    public func resolvedOrder(profiles: [Profile]) -> [String] {
        let known = Set(profiles.map(\.id))
        var out: [String] = []
        for id in order where known.contains(id) && !out.contains(id) {
            out.append(id)
        }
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

        // An account with quota again may be reported the next time it runs out, and a removed one
        // is forgotten. After "every account is out", the first account back is asked about again.
        state.reportedOut.removeAll { usable($0) || byId[$0] == nil }
        if snapshots.contains(where: { usable($0.profile.id) }) {
            if state.allOutReported { state.reportedOut.removeAll() }
            state.allOutReported = false
        }
        state.reportedFableOut.removeAll { usableFable($0) || byId[$0] == nil }
        if snapshots.contains(where: { usableFable($0.profile.id) }) {
            if state.allFableOutReported { state.reportedFableOut.removeAll() }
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
        if let fTo = state.fableRoutedTo, fTo != effectiveFableRoute {
            state.fableRoutedFrom = nil
            state.fableRoutedTo = nil
        }

        guard let activeId, let activeSnap = byId[activeId] else {
            return (.none, state)
        }

        // 1. Regular quota (5h + 7d): affects all models. A signed-out account is as unusable as
        // one that ran out, and is named for what it is.
        if !usable(activeId) {
            let why = activeSnap.isSignedIn ? "ran out" : "is signed out"
            // Accounts with quota, best first (ranked: fully read accounts come first).
            let pool = rules.onOut == .switchInOrder ? rules.resolvedOrder(profiles: snapshots.map(\.profile)) : rankedAvailableIds
            let options = pool.filter { $0 != activeId && usable($0) }

            // A rule switches on its own only when the user chose that, and only to an account
            // whose limits it can see: one without a 5-hour reading may be capped there.
            if rules.onOut != .notifyOnly, let target = options.first(where: confirmed) {
                if target == state.autoSwitchedFrom {
                    // Back on the account the user chose: the automatic switch is over.
                    state.autoSwitchedFrom = nil
                    state.autoSwitchedTo = nil
                } else {
                    state.autoSwitchedFrom = state.autoSwitchedFrom ?? activeId
                    state.autoSwitchedTo = target
                }
                return (.switchTo(profileId: target, kind: .switched, message: "\(name(activeId)) \(why). New sessions now use \(name(target))."), state)
            }
            // Otherwise ask, once per run-out, naming the best account to switch to.
            if let suggestion = options.first {
                guard !state.reportedOut.contains(activeId) else { return (.none, state) }
                state.reportedOut.append(activeId)
                let caveat = confirmed(suggestion) ? "" : " (its 5-hour window has no reading)"
                return (.notice(kind: .ranOut, message: "\(name(activeId)) \(why). Switch new sessions to \(name(suggestion))\(caveat)?", suggestedProfileId: suggestion), state)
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

        // A route the rules made (not a Fable account the user picked by hand).
        let ruleMadeRoute = effectiveFableRoute != nil && state.fableRoutedTo == effectiveFableRoute

        // It ends once the selected account has Fable: after its Fable limit reset when "switch
        // back" is on, and always when it was made for another selected account.
        if ruleMadeRoute, usableFable(activeId), rules.switchBack || state.fableRoutedFrom != activeId {
            state.fableRoutedFrom = nil
            state.fableRoutedTo = nil
            return (.clearFableRoute(kind: .fableSwitchedBack, message: "\(name(activeId)) has Fable quota again. Fable sessions use it again."), state)
        }
        if ruleMadeRoute {
            state.fableRoutedFrom = activeId
        }

        // Fable follows the user's order in every mode: the first account in the order, other than
        // the selected one, that has Fable left. An account counts once its Fable or weekly limit
        // has a reading, also when its 5-hour window has none.
        let fableOrder = rules.resolvedOrder(profiles: snapshots.map(\.profile)).filter { $0 != activeId }
        let fableReadable = { (id: String) -> Bool in
            guard let s = byId[id] else { return false }
            return s.isConfirmed || s.sevenDay.isKnown || s.fableWindow?.window.isKnown == true
        }

        // A route the rules made moves up to an account earlier in the order once that one has
        // Fable again. A Fable account the user picked by hand is left alone.
        if rules.onOut != .notifyOnly,
           ruleMadeRoute,
           let routeId = effectiveFableRoute,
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

        let currentFableId = effectiveFableRoute ?? activeId
        guard !usableFable(currentFableId) else {
            return (.none, state)
        }

        // The separate Fable account ran out while the selected one has Fable: Fable returns to
        // it. "Ask before switching" asks about this too.
        if effectiveFableRoute != nil, usableFable(activeId) {
            if rules.onOut == .notifyOnly {
                guard !state.reportedFableOut.contains(currentFableId) else { return (.none, state) }
                state.reportedFableOut.append(currentFableId)
                return (.notice(
                    kind: .fableRanOut,
                    message: "\(name(currentFableId)) ran out of Fable. Use \(name(activeId)) for Fable sessions again?",
                    suggestedProfileId: activeId
                ), state)
            }
            state.fableRoutedFrom = nil
            state.fableRoutedTo = nil
            return (.clearFableRoute(kind: .fableSwitchedBack, message: "\(name(currentFableId)) ran out of Fable. Fable sessions return to \(name(activeId))."), state)
        }

        let fableOptions = fableOrder.filter { $0 != currentFableId && usableFable($0) }

        if rules.onOut != .notifyOnly, let target = fableOptions.first(where: fableReadable) {
            state.fableRoutedFrom = activeId
            state.fableRoutedTo = target
            return (.routeFableTo(
                profileId: target,
                kind: .fableRouted,
                message: "\(name(currentFableId)) ran out of Fable. Fable sessions now use \(name(target)); other models stay on \(name(activeId))."
            ), state)
        }
        // Otherwise ask once, naming the first account in the order whose limits have a reading.
        if let suggestion = fableOptions.first(where: fableReadable) ?? fableOptions.first {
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

    /// Loads the state, decides and performs the switch. Returns the event, if anything happened.
    /// Each provider is decided on its own: an OpenAI account only switches to another OpenAI account.
    /// Called after every Claude Code turn (status line, Claude only) and by the menu bar app.
    /// `signedOut` names Claude accounts whose login Claude Code reports gone (the app asks it):
    /// the rules never switch into one, and move new sessions off the selected one.
    @discardableResult
    public static func apply(store: CSubStore, provider: Provider = .claude, now: Date = Date(), signedOut: Set<String> = []) throws -> RuleEvent? {
        try AtomicFile.withFileLock(at: store.paths.rulesLockFile) {
            let rules = store.loadRules()
            let (activeId, snapshots, selection) = try store.status(provider: provider, now: now, thresholdPercent: rules.thresholdPercent, signedOut: signedOut)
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
                event = RuleEvent(kind: kind, profileId: profileId, message: message, at: now)
                if provider == .claude {
                    // A Fable route the rules made was for the account they just left, so it is
                    // decided again for the new one: no route when that one has Fable, else the
                    // first account in the order that does. A Fable account picked by hand stays.
                    if state.fableRoutedTo != nil {
                        try store.clearFableRoute(byRule: true)
                        state.fableRoutedFrom = nil
                        state.fableRoutedTo = nil
                    }
                    let (fableAction, postState) = decide(
                        rules: rules,
                        snapshots: snapshots,
                        activeId: profileId,
                        fableRouteId: try store.loadFableProfileId(),
                        rankedAvailableIds: selection.rankedAvailableIds,
                        state: state
                    )
                    switch fableAction {
                    case let .routeFableTo(fableTarget, _, fableMsg):
                        try store.switchFableToProfile(query: fableTarget, reason: fableMsg, byRule: true)
                        state = postState
                    case .clearFableRoute:
                        try store.clearFableRoute(byRule: true)
                        state = postState
                    case .none:
                        state = postState
                    case .switchTo, .notice:
                        // Left for the next check, which reports it; this one reports the switch.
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
        clamped.thresholdPercent = Rules.clampedThreshold(rules.thresholdPercent)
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
