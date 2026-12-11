import XCTest
@testable import CSubCore

/// Antigravity (agy) accounts: agy keeps one sign-in for the Mac, so S8 follows that sign-in,
/// reads the signed-in account's quota, and never writes a selection, pin or rule that could not
/// reach agy. Nothing here may touch the Claude or Codex selections.
final class AntigravityTests: XCTestCase {
    private var home: URL!
    private var paths: CSubPaths!
    private var store: CSubStore!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("csub-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: home)
        store = CSubStore(paths: paths)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    // MARK: - agy login --status

    func testLoginStatusNamesTheAccountAndItsPlan() {
        let cloud = AntigravitySignIn.parse(output: "Signed in as alex@example.com (Google Cloud / Enterprise, project: my-proj-123).\n", exitCode: 0)
        XCTAssertTrue(cloud.isSignedIn)
        XCTAssertEqual(cloud.email, "alex@example.com")
        XCTAssertEqual(cloud.detail, "Google Cloud / Enterprise, project: my-proj-123")
        XCTAssertEqual(cloud.plan, "Cloud")
        XCTAssertTrue(cloud.isCloudProject)

        let pro = AntigravitySignIn.parse(output: "Signed in as pro.user@personal.example (Google AI Pro).", exitCode: 0)
        XCTAssertEqual(pro.email, "pro.user@personal.example")
        XCTAssertEqual(pro.plan, "Pro")
        XCTAssertFalse(pro.isCloudProject)

        let plain = AntigravitySignIn.parse(output: "Signed in as someone@example.org.", exitCode: 0)
        XCTAssertEqual(plain.email, "someone@example.org")
        XCTAssertNil(plain.detail)

        // More after the sentence, and a log line before it.
        let chatty = AntigravitySignIn.parse(output: "Checking…\nSigned in as a@example.net (Google AI Ultra). Run agy logout to sign out.", exitCode: 0)
        XCTAssertEqual(chatty.email, "a@example.net")
        XCTAssertEqual(chatty.plan, "Ultra")

        let out = AntigravitySignIn.parse(output: "Not signed in. Run agy login.", exitCode: 1)
        XCTAssertFalse(out.isSignedIn)
        XCTAssertNil(out.email)

        // The exit code decides: a named sign-in that no longer works is not signed in.
        let expired = AntigravitySignIn.parse(output: "Signed in as a@example.net (Google AI Pro). Token expired, run agy login.", exitCode: 1)
        XCTAssertFalse(expired.isSignedIn)
        XCTAssertEqual(expired.email, "a@example.net")
    }

    // MARK: - agy usage --json

    /// Model groups with a 5-hour and a weekly limit each: the Gemini group gives the main windows
    /// (also listed second), the other group's limits come as named model limits.
    func testUsageReadsEveryModelGroupAndPicksGeminiForTheMainWindows() throws {
        let now = date("2026-12-11T12:00:00Z")
        let json = """
        {"groups":[
          {"display_name":"Claude and GPT","buckets":[
            {"bucket_id":"cg-5h","display_name":"5-hour limit","window":"5h","remaining_fraction":0.5,"reset_time":"2026-12-11T15:00:00.123456789Z"},
            {"bucket_id":"cg-week","display_name":"Weekly limit","window":"weekly","remaining_fraction":0.9,"reset_time":"2026-12-15T10:00:00Z"}]},
          {"display_name":"Gemini Pro","buckets":[
            {"bucket_id":"g-5h","display_name":"5-hour limit","window":"5h","remaining_fraction":1,"reset_time":"2026-12-11T14:00:00Z"},
            {"bucket_id":"g-week","display_name":"Weekly limit","window":"weekly","remaining_fraction":0.25,"reset_time":"2026-12-16T09:00:00Z"},
            {"bucket_id":"images","display_name":"Images","remaining_amount":40},
            {"bucket_id":"old","display_name":"Old weekly","window":"weekly","remaining_fraction":0,"disabled":true}]}
        ]}
        """
        let usage = try XCTUnwrap(AntigravityUsage.parse(Data(json.utf8), now: now))
        XCTAssertEqual(usage.windowsLabel, "Gemini Pro")
        // A fraction of exactly 1 is a number, not a bridged `true`.
        XCTAssertEqual(usage.fiveHour, RateWindow(usedPercentage: 0, resetsAt: date("2026-12-11T14:00:00Z")))
        XCTAssertEqual(usage.sevenDay, RateWindow(usedPercentage: 75, resetsAt: date("2026-12-16T09:00:00Z")))
        XCTAssertEqual(usage.isComplete, true)

        let scoped = try XCTUnwrap(usage.scopedLimits)
        XCTAssertEqual(scoped.map(\.name), ["Claude and GPT · 5-hour", "Claude and GPT · weekly"])
        XCTAssertEqual(scoped[0].usedPercentage, 50)
        XCTAssertEqual(scoped[0].windowMinutes, 300)
        XCTAssertEqual(try XCTUnwrap(scoped[0].resetsAt).timeIntervalSince(date("2026-12-11T15:00:00Z")), 0.123, accuracy: 0.001)
        XCTAssertEqual(scoped[1].usedPercentage, 10, accuracy: 0.0001)
        XCTAssertNil(scoped[1].windowMinutes, "a weekly model limit, like Fable's")
    }

    /// A flat list with the group on each row, a protobuf timestamp, and a plan with a weekly
    /// limit only: complete, so it has no 5-hour limit rather than an unread one.
    func testUsageReadsFlatRowsAndWeeklyOnlyPlans() throws {
        let now = date("2026-12-11T12:00:00Z")
        let json = #"[{"group_name":"Gemini","window":"WEEKLY","remaining_fraction":"0.6","reset_time":{"seconds":1797000000,"nanos":500000000}}]"#
        let usage = try XCTUnwrap(AntigravityUsage.parse(Data(json.utf8), now: now))
        XCTAssertNil(usage.fiveHour)
        XCTAssertEqual(usage.sevenDay?.usedPercentage ?? -1, 40, accuracy: 0.0001)
        XCTAssertEqual(usage.sevenDay?.resetsAt, Date(timeIntervalSince1970: 1_797_000_000.5))
        XCTAssertNil(usage.scopedLimits)

        let profile = Profile(id: "free", name: "free", configDir: paths.defaultGeminiDir.path, provider: .antigravity)
        let (snaps, _) = ProfileSelector.snapshots(profiles: [profile], usage: UsageFile(profiles: ["free": usage]), activeProfileId: "free", now: now)
        XCTAssertTrue(snaps[0].hasNoFiveHourLimit)
        XCTAssertTrue(snaps[0].isConfirmed)
    }

    func testWindowLengthsComeFromTheirNamesThenTheirReset() {
        let now = date("2026-12-11T12:00:00Z")
        let length = { (labels: [String]) in AntigravityUsage.windowMinutes(labels: labels, resetsAt: nil, now: now) }
        XCTAssertEqual(length(["FIVE_HOUR"]), 300)
        XCTAssertEqual(length(["7-day rolling"]), 10_080)
        XCTAssertEqual(length(["5h"]), 300)
        XCTAssertEqual(length(["PT5H"]), 300)
        XCTAssertEqual(length(["18000s"]), 300)
        XCTAssertEqual(length(["24-hour limit"]), 1440, "not a 5-hour limit for having \"hour\" in it")
        XCTAssertEqual(length(["hourly"]), 60)
        XCTAssertEqual(length(["WEEKLY"]), 10_080)
        XCTAssertEqual(length(["weekly"]), 10_080)
        XCTAssertEqual(length(["Gemini 4 Hydrogen (High)", "5-hour limit"]), 300, "a model's version is no window length")
        XCTAssertNil(length(["Gemini"]), "nothing says how long it is")
        XCTAssertEqual(AntigravityUsage.windowMinutes(labels: [], resetsAt: now.addingTimeInterval(3 * 3600), now: now), 300)
        XCTAssertEqual(AntigravityUsage.windowMinutes(labels: [], resetsAt: now.addingTimeInterval(20 * 3600), now: now), 1440)
        XCTAssertEqual(AntigravityUsage.windowMinutes(labels: [], resetsAt: now.addingTimeInterval(4 * 86_400), now: now), 10_080)
        XCTAssertEqual(AntigravityUsage.kindName(300), "5-hour")
        XCTAssertEqual(AntigravityUsage.kindName(10_080), "weekly")
        XCTAssertEqual(AntigravityUsage.kindName(1440), "daily")
    }

    /// Limits keyed by their window (`"five_hour": {…}`) with no other name, one of them full and
    /// not started (no reset): the keys say which is which, and the other of a pair is inferred.
    func testUsageReadsWindowsKeyedByTheirName() throws {
        let now = date("2026-12-11T12:00:00Z")
        let keyed = #"{"display_name":"Gemini","limits":{"five_hour":{"remaining_fraction":0.3,"reset_time":"2026-12-11T14:00:00Z"},"weekly":{"remaining_fraction":0.9,"reset_time":"2026-12-12T08:00:00Z"}}}"#
        let usage = try XCTUnwrap(AntigravityUsage.parse(Data(keyed.utf8), now: now))
        XCTAssertEqual(usage.fiveHour?.usedPercentage ?? -1, 70, accuracy: 0.0001)
        XCTAssertEqual(usage.sevenDay?.usedPercentage ?? -1, 10, accuracy: 0.0001, "a weekly limit resetting within a day is still weekly")
        XCTAssertNil(usage.scopedLimits)

        let pair = #"{"groups":[{"display_name":"Gemini","buckets":[{"display_name":"5-hour limit","remaining_fraction":0.5,"reset_time":"2026-12-11T15:00:00Z"},{"display_name":"Limit","remaining_fraction":1}]}]}"#
        let inferred = try XCTUnwrap(AntigravityUsage.parse(Data(pair.utf8), now: now))
        XCTAssertEqual(inferred.fiveHour?.usedPercentage ?? -1, 50, accuracy: 0.0001)
        XCTAssertEqual(inferred.sevenDay?.usedPercentage, 0, "the other of the pair, full and not started")
        XCTAssertNil(inferred.scopedLimits)
    }

    /// Limits in no named group: the main windows are the ones that say Gemini.
    func testUnnamedGroupsPreferGeminiForTheMainWindows() throws {
        let now = date("2026-12-11T12:00:00Z")
        let json = #"[{"display_name":"Claude 5-hour","remaining_fraction":0.1},{"display_name":"Gemini 5-hour","remaining_fraction":0.8},{"display_name":"Gemini weekly","remaining_fraction":0.6}]"#
        let usage = try XCTUnwrap(AntigravityUsage.parse(Data(json.utf8), now: now))
        XCTAssertEqual(usage.fiveHour?.usedPercentage ?? -1, 20, accuracy: 0.0001)
        XCTAssertEqual(usage.sevenDay?.usedPercentage ?? -1, 40, accuracy: 0.0001)
        XCTAssertEqual(usage.scopedLimits?.map(\.name), ["Claude 5-hour"])
        XCTAssertEqual(usage.scopedLimits?.first?.windowMinutes, 300)
    }

    func testAccountsWithoutQuotaAndFailuresAreToldApart() {
        let cloud = AntigravityUsage.read(status: 1, output: "", errors: "Error: no quota summary is available for this account\n")
        guard case .noQuota = cloud else { return XCTFail("expected no quota, got \(cloud)") }

        let broken = AntigravityUsage.read(status: 3, output: "", errors: "AGY_ERROR: {\"status\":\"UNAVAILABLE\"}\n")
        guard case .failed(let message) = broken else { return XCTFail("expected a failure, got \(broken)") }
        XCTAssertTrue(message.contains("UNAVAILABLE"))

        XCTAssertNil(AntigravityUsage.parse(Data("{\"groups\":[]}".utf8)))
        XCTAssertNil(AntigravityUsage.parse(Data("not json".utf8)))
    }

    // MARK: - The store

    /// The bug class a third tool invites: `provider == .claude ? x : codexX`. An Antigravity
    /// account must never write the Codex launcher's files.
    func testAntigravityAccountsShareGeminiAndNeverTouchTheOtherSelections() throws {
        let claude = try store.registerProfile(rawName: "work")
        let codex = try store.registerProfile(rawName: "team", provider: .codex)
        let agy = try store.registerProfile(rawName: "personal", customConfigDir: "/tmp/ignored", provider: .antigravity)

        XCTAssertEqual(agy.configDir, paths.defaultGeminiDir.path)
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity), "the selection follows agy's sign-in, not the order added")
        let codexDir = try String(contentsOf: paths.activeDirFile(for: .codex), encoding: .utf8)

        try AntigravitySync.assign(email: "me@example.com", plan: "Pro", to: agy.id, store: store)
        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "ME@example.com", detail: "Google AI Pro"), usage: nil, store: store)

        XCTAssertEqual(try store.loadActiveProfileId(provider: .antigravity), agy.id)
        XCTAssertEqual(try String(contentsOf: paths.activeDirFile(for: .antigravity), encoding: .utf8), paths.defaultGeminiDir.path + "\n")
        XCTAssertEqual(try store.loadActiveProfileId(provider: .codex), codex.id)
        XCTAssertEqual(try String(contentsOf: paths.activeDirFile(for: .codex), encoding: .utf8), codexDir)
        XCTAssertEqual(try store.loadActiveProfileId(provider: .claude), claude.id)
        XCTAssertNotEqual(paths.pinsFile(for: .antigravity), paths.pinsFile(for: .codex))
        XCTAssertNotEqual(paths.ruleStateFile(for: .antigravity), paths.ruleStateFile(for: .codex))
        // A folder never names an Antigravity account: they all share ~/.gemini.
        XCTAssertNil(try store.profile(forConfigDir: paths.defaultGeminiDir.path))
    }

    func testUsingAnAntigravityAccountNeedsASignInNeverAWrittenSelection() throws {
        let agy = try store.registerProfile(rawName: "personal", provider: .antigravity)
        XCTAssertThrowsError(try store.switchToProfile(query: agy.id)) { error in
            XCTAssertEqual(error as? CSubError, .needsAntigravitySignIn(agy.id))
        }
        XCTAssertThrowsError(try store.switchToBest(provider: .antigravity))
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity))
    }

    func testRemovingAnAntigravityAccountNeverPurgesGemini() throws {
        let gemini = paths.defaultGeminiDir
        try FileManager.default.createDirectory(at: gemini, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: gemini.appendingPathComponent("settings.json"))
        let agy = try store.registerProfile(rawName: "personal", provider: .antigravity)
        try AntigravitySync.assign(email: "me@example.com", plan: nil, to: agy.id, store: store)
        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@example.com"), usage: nil, store: store)

        XCTAssertThrowsError(try store.removeProfile(query: agy.id, purgeDirectory: true))
        XCTAssertNotNil(try store.profile(matching: agy.id), "a refused purge removes nothing")

        let outcome = try store.removeProfile(query: agy.id)
        XCTAssertNil(outcome.newActiveProfileId)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gemini.appendingPathComponent("settings.json").path))
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity))
        XCTAssertNil(AntigravityAccounts.load(paths: paths).accounts[agy.id])
    }

    func testRulesAndPinsLeaveAntigravityAlone() throws {
        try store.saveRules(Rules(onOut: .switchToBest))
        let out = try store.registerProfile(rawName: "out", provider: .antigravity)
        let spare = try store.registerProfile(rawName: "spare", provider: .antigravity)
        try AntigravitySync.assign(email: "out@example.com", plan: nil, to: out.id, store: store)
        try AntigravitySync.assign(email: "spare@example.com", plan: nil, to: spare.id, store: store)
        let capped = ProfileUsage(fiveHour: RateWindow(usedPercentage: 100, resetsAt: Date().addingTimeInterval(3600)),
                                  sevenDay: RateWindow(usedPercentage: 50, resetsAt: Date().addingTimeInterval(86_400)), isComplete: true)
        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "out@example.com"), usage: .reading(capped), store: store)

        XCTAssertNil(try RuleEngine.apply(store: store, provider: .antigravity))
        XCTAssertEqual(try store.loadActiveProfileId(provider: .antigravity), out.id, "a rule never moves agy to another Google account")
        let status = try store.status(provider: .antigravity)
        XCTAssertFalse(status.snapshots.contains(where: \.isRecommended), "no account is proposed to get around the limit")

        let folder = home.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ProjectPins.pin(folder: folder.path, to: out, paths: paths))
        XCTAssertTrue(ProjectPins.loadAll(paths: paths).isEmpty)
    }

    /// The selected account is whoever agy is signed in as: one of S8's, none (an unknown Google
    /// account), or none at all (signed out). A reading belongs to that account only.
    func testSyncFollowsTheSignInAndKeepsReadingsWithTheirAccount() throws {
        let personal = try store.registerProfile(rawName: "personal", provider: .antigravity)
        let work = try store.registerProfile(rawName: "work", provider: .antigravity)
        try AntigravitySync.assign(email: "me@personal.example", plan: "Pro", to: personal.id, store: store)
        try AntigravitySync.assign(email: "me@work.example", plan: "Cloud", to: work.id, store: store)

        let reading = ProfileUsage(fiveHour: RateWindow(usedPercentage: 20, resetsAt: Date().addingTimeInterval(3600)),
                                   sevenDay: RateWindow(usedPercentage: 30, resetsAt: Date().addingTimeInterval(86_400)),
                                   scopedLimits: [ScopedRateWindow(name: "Claude and GPT · 5-hour", usedPercentage: 5, resetsAt: nil, windowMinutes: 300)],
                                   isComplete: true, windowsLabel: "Gemini")
        let first = try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@personal.example", detail: "Google AI Ultra"), usage: .reading(reading), store: store)
        XCTAssertEqual(first.activeProfileId, personal.id)
        // usage.json keeps whole seconds, so compare what was read rather than the dates' fractions.
        let kept = try XCTUnwrap(try store.loadUsage().profiles[personal.id])
        XCTAssertEqual(kept.fiveHour?.usedPercentage, 20)
        XCTAssertEqual(kept.sevenDay?.usedPercentage, 30)
        XCTAssertEqual(kept.scopedLimits?.map(\.name), ["Claude and GPT · 5-hour"])
        XCTAssertEqual(kept.scopedLimits?.first?.windowMinutes, 300)
        XCTAssertEqual(kept.windowsLabel, "Gemini")
        XCTAssertEqual(kept.isComplete, true)
        XCTAssertEqual(AntigravityAccounts.load(paths: paths).accounts[personal.id]?.plan, "Ultra", "the plan follows what agy says now")

        let other = try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "stranger@example.com"), usage: .reading(reading), store: store)
        XCTAssertNil(other.activeProfileId)
        XCTAssertEqual(other.unknownEmail, "stranger@example.com")
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity))
        XCTAssertNil(try store.loadUsage().profiles[work.id], "a reading of an unknown account belongs to no account")

        _ = try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@work.example"), usage: .noQuota("billed per use"), store: store)
        XCTAssertEqual(try store.loadActiveProfileId(provider: .antigravity), work.id)
        XCTAssertEqual(AntigravityAccounts.load(paths: paths).accounts[work.id]?.hasNoQuota, true)

        _ = try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: false), usage: nil, store: store)
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity))
        XCTAssertNil(AntigravityAccounts.load(paths: paths).signedInEmail)

        // The snapshots show each account's Google account; the one never signed in shows as such.
        let fresh = try store.registerProfile(rawName: "fresh", provider: .antigravity)
        let snaps = try store.status(provider: .antigravity).snapshots
        let byId = Dictionary(uniqueKeysWithValues: snaps.map { ($0.profile.id, $0) })
        XCTAssertEqual(byId[personal.id]?.accountEmail, "me@personal.example")
        XCTAssertEqual(byId[personal.id]?.windowsLabel, "Gemini")
        XCTAssertEqual(byId[work.id]?.plan, "Cloud")
        XCTAssertEqual(byId[fresh.id]?.isSignedIn, false)
    }

    func testAGoogleAccountBelongsToOneAccountOnly() throws {
        let a = try store.registerProfile(rawName: "a", provider: .antigravity)
        let b = try store.registerProfile(rawName: "b", provider: .antigravity)
        try AntigravitySync.assign(email: "same@example.com", plan: nil, to: a.id, store: store)
        try store.recordCompleteUsage(profileId: a.id, ProfileUsage(sevenDay: RateWindow(usedPercentage: 40, resetsAt: nil), isComplete: true))
        try AntigravitySync.assign(email: "Same@example.com", plan: "Pro", to: b.id, store: store)
        let accounts = AntigravityAccounts.load(paths: paths).accounts
        XCTAssertNil(accounts[a.id])
        XCTAssertEqual(accounts[b.id]?.email, "Same@example.com")
        XCTAssertNil(try store.loadUsage().profiles[a.id], "readings of a Google account it no longer signs in as are not its own")
        XCTAssertFalse(UsageHistory.hasHistory(profileId: a.id, paths: paths))
    }

    /// An account whose Google account changes, or that turns out to have no quota (a Cloud
    /// project), does not keep showing the old numbers as current.
    func testOldReadingsDoNotOutliveTheAccountTheyWereFor() throws {
        let work = try store.registerProfile(rawName: "work", provider: .antigravity)
        try AntigravitySync.assign(email: "me@personal.example", plan: "Pro", to: work.id, store: store)
        let reading = ProfileUsage(fiveHour: RateWindow(usedPercentage: 20, resetsAt: nil), sevenDay: RateWindow(usedPercentage: 60, resetsAt: nil), isComplete: true)
        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@personal.example"), usage: .reading(reading), store: store)
        XCTAssertNotNil(try store.loadUsage().profiles[work.id])

        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@personal.example"), usage: .noQuota("billed per use"), store: store)
        XCTAssertNil(try store.loadUsage().profiles[work.id])
        XCTAssertEqual(AntigravityAccounts.load(paths: paths).accounts[work.id]?.hasNoQuota, true)

        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@personal.example"), usage: .reading(reading), store: store)
        try AntigravitySync.assign(email: "me@corp.example", plan: "Cloud", to: work.id, store: store)
        XCTAssertNil(try store.loadUsage().profiles[work.id], "the readings were me@personal.example's")
        XCTAssertNil(AntigravityAccounts.load(paths: paths).accounts[work.id]?.hasNoQuota)
    }

    /// An answer from before a newer one (a `csub login` that finished while the app was asking)
    /// does not undo it.
    func testAnOlderAnswerDoesNotUndoANewerSignIn() throws {
        let a = try store.registerProfile(rawName: "a", provider: .antigravity)
        let b = try store.registerProfile(rawName: "b", provider: .antigravity)
        try AntigravitySync.assign(email: "a@example.com", plan: nil, to: a.id, store: store)
        try AntigravitySync.assign(email: "b@example.com", plan: nil, to: b.id, store: store)
        let askedEarlier = Date().addingTimeInterval(-5)
        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "b@example.com"), usage: nil, store: store)

        let stale = try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "a@example.com"), usage: nil,
                                              store: store, observedAt: askedEarlier)
        XCTAssertEqual(stale.activeProfileId, b.id)
        XCTAssertEqual(try store.loadActiveProfileId(provider: .antigravity), b.id)
        XCTAssertEqual(AntigravityAccounts.load(paths: paths).signedInEmail, "b@example.com")
    }

    /// Selecting an account that is gone (removed meanwhile) writes nothing, least of all into
    /// another tool's files.
    func testSelectingAGoneAccountWritesNothing() throws {
        let claude = try store.registerProfile(rawName: "work")
        try store.saveActiveProfileId("gone", provider: .antigravity)
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity))
        XCTAssertEqual(try store.loadActiveProfileId(provider: .claude), claude.id)
        try store.saveActiveProfileId(claude.id, provider: .antigravity)
        XCTAssertNil(try store.loadActiveProfileId(provider: .antigravity), "a Claude account is no Antigravity account")
    }

    /// A model group's 5-hour limit is no weekly limit: no week's pace, no burn-down, and a
    /// reminder only when it ran out.
    func testShortModelGroupWindowsGetNoWeeklyPace() {
        let now = date("2026-12-11T12:00:00Z")
        let soon = now.addingTimeInterval(1800)
        let short = EffectiveScopedWindow(name: "Claude and GPT · 5-hour",
                                          window: EffectiveWindow(usedPercentage: 60, resetsAt: soon, isExpired: false, isKnown: true),
                                          windowMinutes: 300)
        let weekly = EffectiveScopedWindow(name: "Claude and GPT · weekly",
                                           window: EffectiveWindow(usedPercentage: 60, resetsAt: soon, isExpired: false, isKnown: true))
        XCTAssertFalse(short.isWeekly)
        XCTAssertTrue(weekly.isWeekly)

        let snapshot = ProfileSnapshot(
            profile: Profile(id: "p", name: "p", configDir: "/tmp/p", provider: .antigravity),
            isActive: true, isRecommended: false, isAvailable: true,
            fiveHour: EffectiveWindow(usedPercentage: 0, resetsAt: nil, isExpired: false, isKnown: false),
            sevenDay: EffectiveWindow(usedPercentage: 0, resetsAt: nil, isExpired: false, isKnown: false),
            scopedLimits: [short],
            lastUpdatedAt: now
        )
        XCTAssertNil(UsagePace.forecast(for: snapshot, now: now))
        XCTAssertTrue(ResetReminders.due(snapshots: [snapshot], now: now, thresholdPercent: 95).isEmpty)
    }

    // MARK: - Asking agy itself

    /// The whole path through a stand-in `agy` that answers like the real one: who is signed in,
    /// then that account's quota.
    func testRefreshAsksAgyAndTakesInItsAnswers() throws {
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let usage = #"{"groups":[{"display_name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0.8,"reset_time":"2030-01-01T00:00:00Z"},{"window":"weekly","remaining_fraction":0.4,"reset_time":"2030-01-05T00:00:00Z"}]}]}"#
        try usage.write(to: bin.appendingPathComponent("usage.json"), atomically: true, encoding: .utf8)
        let agy = bin.appendingPathComponent("agy")
        try """
        #!/bin/sh
        case "$1 $2" in
          "login --status") echo "Signed in as me@personal.example (Google AI Pro)."; exit 0 ;;
          "usage --json") cat "$(dirname "$0")/usage.json"; exit 0 ;;
        esac
        exit 9
        """.write(to: agy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)

        let found = AntigravityCLI.findBinary(paths: paths, environment: ["CSUB_HOME": home.path, "CSUB_REAL_AGY": agy.path])
        XCTAssertEqual(found, agy.path)
        XCTAssertNil(AntigravityCLI.findBinary(paths: paths, environment: ["CSUB_HOME": home.path, "PATH": bin.path]),
                     "a fixture home never asks the real agy, which would answer for the real sign-in")

        let personal = try store.registerProfile(rawName: "personal", provider: .antigravity)
        try AntigravitySync.assign(email: "me@personal.example", plan: nil, to: personal.id, store: store)
        let outcome = try XCTUnwrap(AntigravitySync.refresh(store: store, binary: agy.path))
        XCTAssertEqual(outcome.activeProfileId, personal.id)
        guard case .reading(let reading)? = outcome.usage else { return XCTFail("expected a reading, got \(String(describing: outcome.usage))") }
        XCTAssertEqual(reading.fiveHour?.usedPercentage ?? -1, 20, accuracy: 0.0001)
        XCTAssertEqual(try store.loadUsage().profiles[personal.id]?.sevenDay?.usedPercentage ?? -1, 60, accuracy: 0.0001)
        XCTAssertTrue(UsageHistory.hasHistory(profileId: personal.id, paths: paths))
        XCTAssertEqual(AntigravityAccounts.load(paths: paths).accounts[personal.id]?.plan, "Pro")
    }

    /// A handoff can go to Antigravity, on the account agy is signed in as: no other.
    func testAntigravityTakesAHandoffOnlyOnTheSignedInAccount() throws {
        let signedIn = try store.registerProfile(rawName: "personal", provider: .antigravity)
        let other = try store.registerProfile(rawName: "spare", provider: .antigravity)
        try AntigravitySync.assign(email: "me@personal.example", plan: nil, to: signedIn.id, store: store)
        try AntigravitySync.assign(email: "spare@personal.example", plan: nil, to: other.id, store: store)
        try AntigravitySync.apply(signIn: AntigravitySignIn(isSignedIn: true, email: "me@personal.example"), usage: nil, store: store)

        let session = HandoffSession(tool: .claude, sessionId: "s1", transcript: "/tmp/t.jsonl", cwd: home.path, title: "Work", updatedAt: Date(), profileId: nil)
        let targets = HandoffTargets.options(for: session, sourceProfileId: nil, store: store)
        XCTAssertEqual(targets.filter { $0.profile.provider == .antigravity }.map(\.profile.id), [signedIn.id])
        XCTAssertFalse(targets.contains { $0.profile.provider == .antigravity && $0.isBest }, "never chosen on its own")
    }
}
