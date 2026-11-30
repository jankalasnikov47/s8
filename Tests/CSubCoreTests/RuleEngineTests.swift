import XCTest
@testable import CSubCore

/// The rules can switch accounts on their own when the user chose that, so the cases that would
/// surprise a user are pinned: asking by default, switching away and back, never undoing a manual
/// choice, never switching blindly into an account without a 5-hour reading, and asking only once.
final class RuleEngineTests: XCTestCase {
    private let automatic = Rules(onOut: .switchToBest)

    private func snap(_ id: String, used: Double, fableUsed: Double? = nil, active: Bool = false, signedIn: Bool = true, confirmed: Bool = true, known: Bool = true) -> ProfileSnapshot {
        let window = EffectiveWindow(usedPercentage: used, resetsAt: nil, isExpired: false, isKnown: known)
        let scoped: [EffectiveScopedWindow] = fableUsed.map {
            [EffectiveScopedWindow(name: "Fable", window: EffectiveWindow(usedPercentage: $0, resetsAt: nil, isExpired: false, isKnown: true))]
        } ?? []
        let regularOk = used < 95
        let fableOk = regularOk && (fableUsed.map { $0 < 95 } ?? true)
        return ProfileSnapshot(
            profile: Profile(id: id, name: id, configDir: "/tmp/\(id)"),
            isActive: active,
            isRecommended: false,
            isAvailable: regularOk,
            isFableAvailable: fableOk,
            isConfirmed: confirmed,
            isSignedIn: signedIn,
            fiveHour: window,
            sevenDay: window,
            scopedLimits: scoped,
            lastUpdatedAt: nil
        )
    }

    func testOutAccountSwitchesToTheBestOneAndBackAfterTheReset() {
        let rules = automatic
        let out = [snap("work", used: 97, active: true), snap("personal", used: 40), snap("spare", used: 10)]
        let (first, state) = RuleEngine.decide(rules: rules, snapshots: out, activeId: "work", rankedAvailableIds: ["personal", "spare"], state: RuleState())
        XCTAssertEqual(first, .switchTo(profileId: "personal", kind: .switched, message: "work ran out. New sessions now use personal."))
        XCTAssertEqual(state.autoSwitchedFrom, "work")

        // Still out: stay on personal.
        let stillOut = [snap("work", used: 97), snap("personal", used: 50, active: true), snap("spare", used: 10)]
        XCTAssertEqual(RuleEngine.decide(rules: rules, snapshots: stillOut, activeId: "personal", rankedAvailableIds: ["personal", "spare"], state: state).action, .none)

        // work's window reset: back to work.
        let reset = [snap("work", used: 0), snap("personal", used: 50, active: true), snap("spare", used: 10)]
        let (back, after) = RuleEngine.decide(rules: rules, snapshots: reset, activeId: "personal", rankedAvailableIds: ["work", "personal", "spare"], state: state)
        XCTAssertEqual(back, .switchTo(profileId: "work", kind: .switchedBack, message: "work has quota again. New sessions use it again."))
        XCTAssertNil(after.autoSwitchedFrom)
    }

    func testAManualSwitchIsNeverUndone() {
        let state = RuleState(autoSwitchedFrom: "work", autoSwitchedTo: "personal")
        // The user picked spare by hand after the rule had moved them to personal.
        let now = [snap("work", used: 0), snap("personal", used: 50), snap("spare", used: 10, active: true)]
        let (action, after) = RuleEngine.decide(rules: automatic, snapshots: now, activeId: "spare", rankedAvailableIds: ["work", "spare", "personal"], state: state)
        XCTAssertEqual(action, .none)
        XCTAssertNil(after.autoSwitchedFrom)
    }

    func testInOrderSkipsAccountsThatAreOutOrSignedOut() {
        let rules = Rules(onOut: .switchInOrder, order: ["work", "spare", "personal"])
        let now = [snap("work", used: 99, active: true), snap("personal", used: 20), snap("spare", used: 10, signedIn: false)]
        let (action, _) = RuleEngine.decide(rules: rules, snapshots: now, activeId: "work", rankedAvailableIds: ["spare", "personal"], state: RuleState())
        XCTAssertEqual(action, .switchTo(profileId: "personal", kind: .switched, message: "work ran out. New sessions now use personal."))
    }

    func testByDefaultItAsksOnceAndNamesTheBestAccount() {
        XCTAssertEqual(Rules().onOut, .notifyOnly, "switching on its own is an explicit choice")
        let out = [snap("work", used: 99, active: true), snap("personal", used: 20)]
        let (first, state) = RuleEngine.decide(rules: Rules(), snapshots: out, activeId: "work", rankedAvailableIds: ["personal"], state: RuleState())
        XCTAssertEqual(first, .notice(kind: .ranOut, message: "work ran out. Switch new sessions to personal?", suggestedProfileId: "personal"))
        XCTAssertNil(state.autoSwitchedTo, "asking switches nothing")
        XCTAssertEqual(RuleEngine.decide(rules: Rules(), snapshots: out, activeId: "work", rankedAvailableIds: ["personal"], state: state).action, .none)

        let allOut = [snap("work", used: 99, active: true), snap("personal", used: 98)]
        let (none, allState) = RuleEngine.decide(rules: Rules(), snapshots: allOut, activeId: "work", rankedAvailableIds: [], state: RuleState())
        XCTAssertEqual(none, .notice(kind: .allOut, message: "Every account is out. New sessions stay on work until a limit resets."))
        XCTAssertEqual(RuleEngine.decide(rules: Rules(), snapshots: allOut, activeId: "work", rankedAvailableIds: [], state: allState).action, .none)
    }

    /// Claude Code can report `five_hour: null`: such an account may be capped there.
    func testAutomaticModeNeverSwitchesIntoAnAccountWithoutAFiveHourReading() {
        let out = [snap("work", used: 99, active: true), snap("personal", used: 20, confirmed: false)]
        let (action, state) = RuleEngine.decide(rules: automatic, snapshots: out, activeId: "work", rankedAvailableIds: ["personal"], state: RuleState())
        XCTAssertEqual(action, .notice(kind: .ranOut, message: "work ran out. Switch new sessions to personal (its 5-hour window has no reading)?", suggestedProfileId: "personal"))
        XCTAssertNil(state.autoSwitchedTo)
    }

    /// When only Fable runs out while regular quota remains, keep regular models on the active
    /// account, route Fable to another account, and return Fable once the original resets.
    func testFableOnlyOutRoutesFableAwayAndReturnsAfterReset() {
        let rules = automatic
        let fableOut = [
            snap("primary", used: 60, fableUsed: 98, active: true),
            snap("backup", used: 30, fableUsed: 25),
        ]
        let (route, state) = RuleEngine.decide(
            rules: rules,
            snapshots: fableOut,
            activeId: "primary",
            fableRouteId: nil,
            rankedAvailableIds: ["primary", "backup"],
            state: RuleState()
        )
        XCTAssertEqual(
            route,
            .routeFableTo(
                profileId: "backup",
                kind: .fableRouted,
                message: "primary ran out of Fable. Fable sessions now use backup; other models stay on primary."
            )
        )
        XCTAssertEqual(state.fableRoutedFrom, "primary")
        XCTAssertEqual(state.fableRoutedTo, "backup")
        XCTAssertNil(state.autoSwitchedTo, "regular account must stay on primary")

        // While primary is still out of Fable and backup still has Fable: stay split-routed.
        let (steady, _) = RuleEngine.decide(
            rules: rules,
            snapshots: fableOut,
            activeId: "primary",
            fableRouteId: "backup",
            rankedAvailableIds: ["primary", "backup"],
            state: state
        )
        XCTAssertEqual(steady, .none)

        // Primary's Fable limit resets: clear the separate Fable route so Fable returns to primary.
        let reset = [
            snap("primary", used: 60, fableUsed: 0, active: true),
            snap("backup", used: 30, fableUsed: 40),
        ]
        let (back, after) = RuleEngine.decide(
            rules: rules,
            snapshots: reset,
            activeId: "primary",
            fableRouteId: "backup",
            rankedAvailableIds: ["primary", "backup"],
            state: state
        )
        XCTAssertEqual(
            back,
            .clearFableRoute(
                kind: .fableSwitchedBack,
                message: "primary has Fable quota again. Fable sessions use it again."
            )
        )
        XCTAssertNil(after.fableRoutedFrom)
        XCTAssertNil(after.fableRoutedTo)
    }

    /// Fable follows the user's order in every mode: the first account in the order with Fable
    /// left, also when its 5-hour window has not started; an account with no reading at all is
    /// only suggested, and notify-only mode asks once, naming the first account in the order.
    func testFableRoutingFollowsTheOrderInEveryMode() {
        let order = ["primary", "second", "third"]
        let snaps = [
            snap("primary", used: 50, fableUsed: 98, active: true),
            snap("second", used: 0, fableUsed: 0, confirmed: false),
            snap("third", used: 30, fableUsed: 45),
        ]
        for mode in [Rules.OnOut.switchToBest, .switchInOrder] {
            let (action, state) = RuleEngine.decide(
                rules: Rules(onOut: mode, order: order),
                snapshots: snaps,
                activeId: "primary",
                fableRouteId: nil,
                rankedAvailableIds: ["third", "primary", "second"],
                state: RuleState()
            )
            XCTAssertEqual(
                action,
                .routeFableTo(
                    profileId: "second",
                    kind: .fableRouted,
                    message: "primary ran out of Fable. Fable sessions now use second; other models stay on primary."
                ),
                "mode \(mode)"
            )
            XCTAssertEqual(state.fableRoutedTo, "second")
        }

        // An account with no reading at all is skipped by an automatic route.
        let unread = [snaps[0], snap("second", used: 0, confirmed: false, known: false), snaps[2]]
        XCTAssertEqual(
            RuleEngine.decide(
                rules: Rules(onOut: .switchToBest, order: order),
                snapshots: unread,
                activeId: "primary",
                fableRouteId: nil,
                rankedAvailableIds: ["third", "primary", "second"],
                state: RuleState()
            ).action,
            .routeFableTo(
                profileId: "third",
                kind: .fableRouted,
                message: "primary ran out of Fable. Fable sessions now use third; other models stay on primary."
            )
        )

        // Notify-only mode asks once instead of routing automatically.
        let (notice, afterNotice) = RuleEngine.decide(
            rules: Rules(onOut: .notifyOnly, order: order),
            snapshots: snaps,
            activeId: "primary",
            fableRouteId: nil,
            rankedAvailableIds: ["third", "primary", "second"],
            state: RuleState()
        )
        XCTAssertEqual(
            notice,
            .notice(
                kind: .fableRanOut,
                message: "primary ran out of Fable. Route Fable sessions to second? Other models stay on primary.",
                suggestedProfileId: "second"
            )
        )
        XCTAssertNil(afterNotice.fableRoutedTo)
        XCTAssertEqual(
            RuleEngine.decide(
                rules: Rules(onOut: .notifyOnly, order: order),
                snapshots: snaps,
                activeId: "primary",
                fableRouteId: nil,
                rankedAvailableIds: ["third", "primary", "second"],
                state: afterNotice
            ).action,
            .none
        )
    }

    /// A Fable route the rules made moves up the order once an earlier account has Fable again;
    /// a Fable account the user picked by hand stays.
    func testFableRouteMovesUpTheOrderOnlyWhenTheRulesMadeIt() {
        let rules = Rules(onOut: .switchToBest, order: ["primary", "second", "third"])
        let snaps = [
            snap("primary", used: 50, fableUsed: 98, active: true),
            snap("second", used: 0, fableUsed: 0, confirmed: false),
            snap("third", used: 30, fableUsed: 67),
        ]
        let byRule = RuleState(fableRoutedFrom: "primary", fableRoutedTo: "third")
        let (action, state) = RuleEngine.decide(
            rules: rules,
            snapshots: snaps,
            activeId: "primary",
            fableRouteId: "third",
            rankedAvailableIds: ["third", "primary", "second"],
            state: byRule
        )
        XCTAssertEqual(
            action,
            .routeFableTo(
                profileId: "second",
                kind: .fableRouted,
                message: "second comes first in your order and has Fable left. Fable sessions now use second; other models stay on primary."
            )
        )
        XCTAssertEqual(state.fableRoutedFrom, "primary")
        XCTAssertEqual(state.fableRoutedTo, "second")

        XCTAssertEqual(
            RuleEngine.decide(
                rules: rules,
                snapshots: snaps,
                activeId: "primary",
                fableRouteId: "third",
                rankedAvailableIds: ["third", "primary", "second"],
                state: RuleState()
            ).action,
            .none,
            "a Fable account picked by hand is not moved"
        )
    }

    /// "Every account is out" is not the last word: the first account with quota again is asked
    /// about, also when the selected account was reported before.
    func testAfterEveryAccountWasOutTheFirstOneBackIsAskedAbout() {
        let workOut = [snap("work", used: 99, active: true), snap("personal", used: 20)]
        let asked = RuleEngine.decide(rules: Rules(), snapshots: workOut, activeId: "work", rankedAvailableIds: ["personal"], state: RuleState()).state
        XCTAssertEqual(asked.reportedOut, ["work"])

        let allOut = [snap("work", used: 99, active: true), snap("personal", used: 98)]
        let (everyOut, afterAll) = RuleEngine.decide(rules: Rules(), snapshots: allOut, activeId: "work", rankedAvailableIds: [], state: asked)
        XCTAssertEqual(everyOut, .notice(kind: .allOut, message: "Every account is out. New sessions stay on work until a limit resets."))

        let (again, afterAgain) = RuleEngine.decide(rules: Rules(), snapshots: workOut, activeId: "work", rankedAvailableIds: ["personal"], state: afterAll)
        XCTAssertEqual(again, .notice(kind: .ranOut, message: "work ran out. Switch new sessions to personal?", suggestedProfileId: "personal"))
        XCTAssertEqual(RuleEngine.decide(rules: Rules(), snapshots: workOut, activeId: "work", rankedAvailableIds: ["personal"], state: afterAgain).action, .none, "asked once")
    }

    /// A signed-out account is unusable like one that ran out, but is named for what it is, and
    /// the rules never switch into one.
    func testASignedOutAccountIsNamedAsSignedOutAndNeverSwitchedInto() {
        let now = [snap("work", used: 10, active: true, signedIn: false), snap("personal", used: 20), snap("spare", used: 5, signedIn: false)]
        let (action, _) = RuleEngine.decide(rules: automatic, snapshots: now, activeId: "work", rankedAvailableIds: ["spare", "personal", "work"], state: RuleState())
        XCTAssertEqual(action, .switchTo(profileId: "personal", kind: .switched, message: "work is signed out. New sessions now use personal."))
    }

    /// With "switch back" off the rules can still land on the account the user chose, when the
    /// one they moved to runs out. That ends the automatic switch: nothing is left to return to.
    func testLandingOnTheChosenAccountEndsTheAutomaticSwitch() {
        let rules = Rules(onOut: .switchToBest, switchBack: false)
        let moved = RuleState(autoSwitchedFrom: "work", autoSwitchedTo: "personal")
        let now = [snap("work", used: 0), snap("personal", used: 99, active: true)]
        let (action, after) = RuleEngine.decide(rules: rules, snapshots: now, activeId: "personal", rankedAvailableIds: ["work"], state: moved)
        XCTAssertEqual(action, .switchTo(profileId: "work", kind: .switched, message: "personal ran out. New sessions now use work."))
        XCTAssertNil(after.autoSwitchedFrom)
        XCTAssertNil(after.autoSwitchedTo)
    }

    /// A separate Fable account that runs out while the selected one has Fable: Fable returns to
    /// the selected account, and "Ask before switching" asks about that too.
    func testAFableAccountThatRanOutReturnsFableToTheSelectedOne() {
        let snaps = [snap("primary", used: 40, fableUsed: 10, active: true), snap("backup", used: 30, fableUsed: 99)]
        XCTAssertEqual(
            RuleEngine.decide(rules: automatic, snapshots: snaps, activeId: "primary", fableRouteId: "backup", rankedAvailableIds: ["primary", "backup"], state: RuleState()).action,
            .clearFableRoute(kind: .fableSwitchedBack, message: "backup ran out of Fable. Fable sessions return to primary.")
        )
        let (ask, asked) = RuleEngine.decide(rules: Rules(), snapshots: snaps, activeId: "primary", fableRouteId: "backup", rankedAvailableIds: ["primary", "backup"], state: RuleState())
        XCTAssertEqual(ask, .notice(kind: .fableRanOut, message: "backup ran out of Fable. Use primary for Fable sessions again?", suggestedProfileId: "primary"))
        XCTAssertEqual(
            RuleEngine.decide(rules: Rules(), snapshots: snaps, activeId: "primary", fableRouteId: "backup", rankedAvailableIds: ["primary", "backup"], state: asked).action,
            .none,
            "asked once"
        )
    }

    /// A Fable route the rules made for one selected account ends when another account is
    /// selected that has Fable itself, whatever "switch back" says.
    func testAFableRouteMadeForAnotherSelectedAccountEnds() {
        let rules = Rules(onOut: .switchToBest, switchBack: false)
        let snaps = [snap("primary", used: 40, fableUsed: 10, active: true), snap("backup", used: 30, fableUsed: 20), snap("old", used: 99)]
        let (action, after) = RuleEngine.decide(
            rules: rules,
            snapshots: snaps,
            activeId: "primary",
            fableRouteId: "backup",
            rankedAvailableIds: ["primary", "backup"],
            state: RuleState(fableRoutedFrom: "old", fableRoutedTo: "backup")
        )
        XCTAssertEqual(action, .clearFableRoute(kind: .fableSwitchedBack, message: "primary has Fable quota again. Fable sessions use it again."))
        XCTAssertNil(after.fableRoutedTo)
    }

    /// `rules.json` can be edited by hand: a threshold of 0 would call every account out, and an
    /// id listed twice or since removed must not upset the order.
    func testRulesFileIsReadForgivingly() throws {
        let rules = try CSubJSON.makeDecoder().decode(Rules.self, from: Data(#"{"thresholdPercent": 0, "order": ["b", "a", "b", "gone"]}"#.utf8))
        XCTAssertEqual(rules.thresholdPercent, 50)
        let profiles = ["a", "b", "c"].map { Profile(id: $0, name: $0, configDir: "/tmp/\($0)") }
        XCTAssertEqual(rules.resolvedOrder(profiles: profiles), ["b", "a", "c"])
    }

    // MARK: - End to end, on files

    private func makeStore() throws -> (CSubStore, URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("csub-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return (CSubStore(paths: CSubPaths(homeDirectory: home)), home)
    }

    /// Writes the account's `.claude.json`: signed in, with the usage Claude Code saved, if any.
    private func writeClaudeJson(_ profile: Profile, usage: String? = nil) throws {
        try FileManager.default.createDirectory(atPath: profile.configDir, withIntermediateDirectories: true)
        let cached = usage.map { #", "cachedUsageUtilization": \#($0)"# } ?? ""
        let json = #"{"oauthAccount": {"accountUuid": "uuid-\#(profile.id)", "emailAddress": "\#(profile.id)@example.com"}\#(cached)}"#
        try Data(json.utf8).write(to: URL(fileURLWithPath: profile.configDir).appendingPathComponent(".claude.json"))
    }

    /// Some Claude plans have weekly limits only: Claude Code's reading lists every limit the
    /// account has and no 5-hour one (`five_hour: null`). Such an account is fully read, so the
    /// rules switch to it on their own, and an old 5-hour reading of it is not carried along.
    func testAPlanWithWeeklyLimitsOnlyIsFullyReadAndSwitchedToAutomatically() throws {
        let (store, home) = try makeStore()
        defer { try? FileManager.default.removeItem(at: home) }
        let work = try store.registerProfile(rawName: "work")
        let personal = try store.registerProfile(rawName: "personal")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let soon = iso.string(from: now.addingTimeInterval(3600)), week = iso.string(from: now.addingTimeInterval(4 * 86_400))
        let fetched = Int(now.timeIntervalSince1970 * 1000)

        try writeClaudeJson(work, usage: #"""
        {"fetchedAtMs": \#(fetched), "utilization": {
          "five_hour": {"utilization": 100, "resets_at": "\#(soon)"},
          "seven_day": {"utilization": 40, "resets_at": "\#(week)"},
          "limits": [{"kind": "session", "group": "session", "percent": 100, "resets_at": "\#(soon)", "scope": null},
                     {"kind": "weekly_all", "group": "weekly", "percent": 40, "resets_at": "\#(week)", "scope": null}]}}
        """#)
        try writeClaudeJson(personal, usage: #"""
        {"fetchedAtMs": \#(fetched), "utilization": {
          "five_hour": null,
          "seven_day": {"utilization": 5, "resets_at": "\#(week)"},
          "limits": [{"kind": "weekly_all", "group": "weekly", "percent": 5, "resets_at": "\#(week)", "scope": null},
                     {"kind": "weekly_scoped", "group": "weekly", "percent": 9, "resets_at": "\#(week)", "scope": {"model": {"display_name": "Fable"}}}]}}
        """#)
        // An older reading still names a 5-hour window for personal; the plan has none now.
        try store.saveUsage(UsageFile(profiles: [
            "personal": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 50, resetsAt: now.addingTimeInterval(7200)),
                sevenDay: RateWindow(usedPercentage: 4, resetsAt: now.addingTimeInterval(4 * 86_400)),
                updatedAt: now.addingTimeInterval(-3600)
            ),
        ]))

        let snapshot = try XCTUnwrap(store.status(now: now).snapshots.first { $0.profile.id == "personal" })
        XCTAssertFalse(snapshot.fiveHour.isKnown)
        XCTAssertTrue(snapshot.hasNoFiveHourLimit)
        XCTAssertTrue(snapshot.isConfirmed)
        XCTAssertEqual(snapshot.fableWindow?.window.usedPercentage, 9)

        try store.saveRules(Rules(onOut: .switchToBest))
        let event = try RuleEngine.apply(store: store, now: now)
        XCTAssertEqual(event?.kind, .switched)
        XCTAssertEqual(event?.message, "work ran out. New sessions now use personal.")
        XCTAssertEqual(try store.loadActiveProfileId(), "personal")
    }

    /// When a rule switches the account, a Fable route it made earlier was for the account it
    /// just left: the new account has Fable itself, so Fable sessions follow it again.
    func testARuleSwitchDecidesTheFableRouteAgainForTheNewAccount() throws {
        let (store, home) = try makeStore()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for id in ["first", "second", "third"] {
            try writeClaudeJson(try store.registerProfile(rawName: id))
        }
        func reading(fiveHour: Double, fable: Double) -> ProfileUsage {
            ProfileUsage(
                fiveHour: RateWindow(usedPercentage: fiveHour, resetsAt: now.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 50, resetsAt: now.addingTimeInterval(86_400)),
                scopedLimits: [ScopedRateWindow(name: "Fable", usedPercentage: fable, resetsAt: now.addingTimeInterval(86_400))],
                updatedAt: now
            )
        }
        try store.saveUsage(UsageFile(profiles: [
            "first": reading(fiveHour: 100, fable: 98),
            "second": reading(fiveHour: 10, fable: 30),
            "third": reading(fiveHour: 10, fable: 30),
        ]))
        try store.saveRules(Rules(onOut: .switchInOrder, order: ["first", "second", "third"]))
        // Earlier, with only Fable out on "first", the rules sent Fable sessions to "third".
        try store.saveFableProfileId("third")
        try store.saveRuleState(RuleState(fableRoutedFrom: "first", fableRoutedTo: "third"))

        let event = try RuleEngine.apply(store: store, now: now)
        XCTAssertEqual(event?.message, "first ran out. New sessions now use second.")
        XCTAssertEqual(try store.loadActiveProfileId(), "second")
        XCTAssertNil(try store.loadFableProfileId(), "second has Fable itself")
        let state = store.loadRuleState()
        XCTAssertNil(state.fableRoutedTo)
        XCTAssertEqual(state.autoSwitchedFrom, "first")
    }

    func testApplyWritesAndClearsActiveFableFilesEndToEnd() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("csub-fable-rules-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)

        let paths = CSubPaths(homeDirectory: tempHome)
        let store = CSubStore(paths: paths)
        let primary = try store.registerProfile(rawName: "primary")
        let backup = try store.registerProfile(rawName: "backup")

        // Mark both accounts as signed in via .claude.json metadata.
        for (profile, email) in [(primary, "a@example.com"), (backup, "b@example.com")] {
            try FileManager.default.createDirectory(atPath: profile.configDir, withIntermediateDirectories: true)
            let json = #"{"oauthAccount":{"accountUuid":"uuid-\#(profile.id)","emailAddress":"\#(email)"}}"#
            try Data(json.utf8).write(to: URL(fileURLWithPath: profile.configDir).appendingPathComponent(".claude.json"))
        }

        try store.saveRules(Rules(onOut: .switchToBest, switchBack: true))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.saveUsage(UsageFile(profiles: [
            "primary": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 20, resetsAt: now.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 60, resetsAt: now.addingTimeInterval(86_400)),
                scopedLimits: [ScopedRateWindow(name: "Fable", usedPercentage: 98, resetsAt: now.addingTimeInterval(86_400))],
                updatedAt: now
            ),
            "backup": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 10, resetsAt: now.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 25, resetsAt: now.addingTimeInterval(2 * 86_400)),
                scopedLimits: [ScopedRateWindow(name: "Fable", usedPercentage: 30, resetsAt: now.addingTimeInterval(2 * 86_400))],
                updatedAt: now
            ),
        ]))

        let event = try RuleEngine.apply(store: store, provider: .claude, now: now)
        XCTAssertEqual(event?.kind, .fableRouted)
        XCTAssertEqual(try store.loadActiveProfileId(), "primary")
        XCTAssertEqual(try store.loadFableProfileId(), "backup")
        let fableDir = try String(contentsOf: paths.activeFableDirFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(fableDir, backup.configDir)

        // Manual switch to backup clears the separate Fable route.
        try store.switchToProfile(query: "backup")
        XCTAssertEqual(try store.loadActiveProfileId(), "backup")
        XCTAssertNil(try store.loadFableProfileId())
    }
}
