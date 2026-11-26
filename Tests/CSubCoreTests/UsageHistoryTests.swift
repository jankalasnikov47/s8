import XCTest
@testable import CSubCore

/// The usage chart's readings, the pace sentence under it (Pen G15) and the reset reminders (G17).
final class UsageHistoryTests: XCTestCase {
    private var home: URL!
    private var paths: CSubPaths!
    private var utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("csub-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func window(_ used: Double, resets: String) -> EffectiveWindow {
        EffectiveWindow(usedPercentage: used, resetsAt: date(resets), isExpired: false, isKnown: true)
    }

    /// The week runs Saturday 00:00 to Saturday 00:00. On Tuesday 21:00, 93 hours in, 70 % used
    /// means the 30 % left last about 40 hours: until Thursday 12:51. The app speaks of what is
    /// left, so the pace does too.
    func testPaceSaysWhenTheLimitRunsOutOrWhatIsLeft() throws {
        let now = date("2026-11-24T21:00:00Z")
        let capped = try XCTUnwrap(UsagePace.forecast(limitName: "weekly", window: window(70, resets: "2026-11-28T00:00:00Z"), readingAt: now, now: now))
        XCTAssertEqual(
            UsagePace.sentence(capped, now: now, calendar: utc),
            "At this pace the weekly limit runs out on Thursday around 13:00, 1d 11h before it resets."
        )
        XCTAssertEqual(UsagePace.verdict(capped, now: now, calendar: utc), "Runs out Thu 13:00")

        // 20 % used in 93 hours, carried on for the 75 hours left: about 36 % used, 64 % left.
        let calm = try XCTUnwrap(UsagePace.forecast(limitName: "weekly", window: window(20, resets: "2026-11-28T00:00:00Z"), readingAt: now, now: now))
        XCTAssertNil(calm.capAt)
        XCTAssertEqual(UsagePace.sentence(calm, now: now, calendar: utc), "At this pace about 64% is left when the week resets on Saturday.")
        XCTAssertEqual(UsagePace.verdict(calm, now: now, calendar: utc), "Lasts the week")

        // A model limit is named.
        let fable = try XCTUnwrap(UsagePace.forecast(limitName: "Fable", window: window(70, resets: "2026-11-28T00:00:00Z"), readingAt: now, now: now))
        XCTAssertEqual(UsagePace.sentence(fable, now: now, calendar: utc), "At this pace Fable runs out on Thursday around 13:00, 1d 11h before it resets.")

        // Even pace: 75 of the week's 168 hours are left, so 44.6 % should be.
        XCTAssertEqual(try XCTUnwrap(UsagePace.evenPaceLeft(resetsAt: date("2026-11-28T00:00:00Z"), now: now)), 44.64, accuracy: 0.01)

        // Three hours into the week the average says nothing yet.
        XCTAssertNil(UsagePace.forecast(limitName: "weekly", window: window(10, resets: "2026-12-01T18:00:00Z"), readingAt: now, now: now))

        // Reset times: the clock today, the weekday otherwise; 11:59:59 reads 12:00.
        XCTAssertEqual(CSubFormatting.formatClock(date("2026-11-24T23:15:00Z"), now: now, calendar: utc), "23:15")
        XCTAssertEqual(CSubFormatting.formatClock(date("2026-11-27T11:59:59Z"), now: now, calendar: utc), "Fri 12:00")
    }

    func testRemindersComeAnHourBeforeAResetAndOncePerReset() {
        let now = date("2026-11-24T21:00:00Z")
        func snapshot(_ id: String, signedIn: Bool = true, five: EffectiveWindow, seven: EffectiveWindow) -> ProfileSnapshot {
            ProfileSnapshot(profile: Profile(id: id, name: id, configDir: "/tmp/\(id)"), isActive: false, isRecommended: false,
                            isAvailable: true, isSignedIn: signedIn, fiveHour: five, sevenDay: seven, lastUpdatedAt: now)
        }
        let snapshots = [
            // Weekly resets in 50 minutes: due. Its 5-hour limit is not out: no reminder for it.
            snapshot("personal", five: window(40, resets: "2026-11-24T21:30:00Z"), seven: window(19, resets: "2026-11-24T21:50:00Z")),
            // 5-hour ran out and resets in 45 minutes: due. Weekly resets in two hours: not yet.
            snapshot("work", five: window(97, resets: "2026-11-24T21:45:00Z"), seven: window(60, resets: "2026-11-24T23:00:00Z")),
            // Not signed in: nothing.
            snapshot("old", signedIn: false, five: window(0, resets: "2026-11-24T21:10:00Z"), seven: window(5, resets: "2026-11-24T21:10:00Z")),
        ]
        let due = ResetReminders.due(snapshots: snapshots, now: now, thresholdPercent: 95, calendar: utc)
        XCTAssertEqual(due.map(\.title), ["personal: weekly limit resets in 50m", "work: 5-hour limit resets in 45m"])
        XCTAssertEqual(due.map(\.body), ["81% of this week is unused. It resets at 21:50.", "It ran out. Fresh 5-hour quota at 21:45."])

        // Posted already, for a reset time that has moved by a few minutes since: not again.
        let sent = ["personal|weekly": date("2026-11-24T21:55:00Z"), "work|5-hour": date("2026-11-24T16:45:00Z")]
        XCTAssertEqual(ResetReminders.unsent(due, sent: sent).map(\.key), ["work|5-hour"])
    }

    func testHistoryKeepsNewReadingsAndSkipsRepeats() {
        let t0 = date("2026-11-24T10:00:00Z")
        func reading(_ minutes: Double, five: Double) -> ProfileUsage {
            ProfileUsage(fiveHour: RateWindow(usedPercentage: five, resetsAt: date("2026-11-24T14:00:00Z")),
                         sevenDay: RateWindow(usedPercentage: 40, resetsAt: date("2026-11-28T00:00:00Z")),
                         updatedAt: t0.addingTimeInterval(minutes * 60))
        }
        XCTAssertTrue(UsageHistory.record(reading(0, five: 10), profileId: "work", paths: paths, now: t0))
        XCTAssertFalse(UsageHistory.record(reading(5, five: 10.3), profileId: "work", paths: paths, now: t0), "same whole percent")
        XCTAssertTrue(UsageHistory.record(reading(6, five: 12), profileId: "work", paths: paths, now: t0))
        XCTAssertFalse(UsageHistory.record(reading(1, five: 30), profileId: "work", paths: paths, now: t0), "older than the last kept")
        XCTAssertTrue(UsageHistory.record(reading(40, five: 12), profileId: "work", paths: paths, now: t0), "half an hour later, even unchanged")

        XCTAssertEqual(UsageHistory.load(profileId: "work", paths: paths).map { $0.updatedAt.timeIntervalSince(t0) / 60 }, [0, 6, 40])
    }

    /// A reading goes stale when nothing makes Claude Code save a new one (a pinned session in
    /// T3 Code ran 35 minutes on a 4.5-hour-old reading). Only an account that is working and
    /// stale is asked on its own; Refresh asks every Claude account.
    func testOnlyWorkingAccountsWithAStaleReadingAreRefreshed() {
        let now = date("2026-11-25T01:10:00Z")
        func snapshot(_ id: String, read: String?, provider: Provider = .claude, signedIn: Bool = true) -> ProfileSnapshot {
            ProfileSnapshot(profile: Profile(id: id, name: id, configDir: "/tmp/\(id)", provider: provider), isActive: false, isRecommended: false,
                            isAvailable: true, isSignedIn: signedIn, fiveHour: window(0, resets: "2026-11-25T05:00:00Z"),
                            sevenDay: window(2, resets: "2026-11-30T16:00:00Z"), lastUpdatedAt: read.map(date))
        }
        let snapshots = [
            snapshot("pinned", read: "2026-11-24T20:34:00Z"),        // working, read 4.5 hours ago
            snapshot("selected", read: "2026-11-25T01:06:00Z"),      // working, read 4 minutes ago
            snapshot("idle", read: "2026-11-24T16:18:00Z"),          // stale, but nothing runs on it
            snapshot("fresh-start", read: nil),                      // working, never read
            snapshot("chatgpt", read: "2026-11-24T10:00:00Z", provider: .codex),
            snapshot("signed-out", read: nil, signedIn: false),
        ]
        let running = ["pinned": 1, "selected": 2, "fresh-start": 1, "chatgpt": 1, "signed-out": 1]

        XCTAssertEqual(UsageRefresher.due(snapshots: snapshots, runningByProfile: running, lastAttempt: [:], now: now).map(\.id), ["pinned", "fresh-start"])
        // Asked a minute ago without success: not again for ten minutes.
        XCTAssertEqual(UsageRefresher.due(snapshots: snapshots, runningByProfile: running, lastAttempt: ["pinned": date("2026-11-25T01:09:00Z")], now: now).map(\.id), ["fresh-start"])
        // The Refresh button: every signed-in Claude account read more than a minute ago.
        XCTAssertEqual(UsageRefresher.due(snapshots: snapshots, runningByProfile: running, lastAttempt: [:], now: now, everyAccount: true).map(\.id),
                       ["pinned", "selected", "idle", "fresh-start"])
    }
}
