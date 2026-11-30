import XCTest
@testable import CSubCore

final class SelectorTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeProfile(_ id: String) -> Profile {
        Profile(id: id, name: id.capitalized, configDir: "/tmp/profiles/\(id)", createdAt: baseTime)
    }

    func testExpiredWindowTreatedAsZeroPercent() {
        let past = baseTime.addingTimeInterval(-60)
        let expired = ProfileSelector.effectiveWindow(
            RateWindow(usedPercentage: 98.0, resetsAt: past),
            now: baseTime
        )
        XCTAssertEqual(expired.usedPercentage, 0.0)
        XCTAssertEqual(expired.remainingPercentage, 100.0)
        XCTAssertNil(expired.resetsAt)
        XCTAssertTrue(expired.isExpired)
    }

    func testExactResetBoundaryTreatedAsZeroPercent() {
        let exact = ProfileSelector.effectiveWindow(
            RateWindow(usedPercentage: 100.0, resetsAt: baseTime),
            now: baseTime
        )
        XCTAssertEqual(exact.usedPercentage, 0.0)
        XCTAssertTrue(exact.isExpired)
    }

    func testFiltersOutCappedProfilesOnEitherWindow() {
        let p1 = makeProfile("capped5h")
        let p2 = makeProfile("capped7d")
        let p3 = makeProfile("ok")

        let usage = UsageFile(profiles: [
            "capped5h": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 95.0, resetsAt: baseTime.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 20.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                updatedAt: baseTime
            ),
            "capped7d": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 10.0, resetsAt: baseTime.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 97.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                updatedAt: baseTime
            ),
            "ok": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 40.0, resetsAt: baseTime.addingTimeInterval(7200)),
                sevenDay: RateWindow(usedPercentage: 50.0, resetsAt: baseTime.addingTimeInterval(172_800)),
                updatedAt: baseTime
            ),
        ])

        let result = ProfileSelector.selectBest(
            profiles: [p1, p2, p3],
            usage: usage,
            activeProfileId: "capped5h",
            now: baseTime
        )

        XCTAssertEqual(result.selectedProfileId, "ok")
        XCTAssertEqual(Set(result.cappedIds), Set(["capped5h", "capped7d"]))
    }

    func testSoonestActiveWeeklyResetWinsBeforeLaterOrFreshWindow() {
        let pSoon = makeProfile("soon")
        let pLater = makeProfile("later")
        let pFresh = makeProfile("fresh")

        let usage = UsageFile(profiles: [
            "soon": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 60.0, resetsAt: baseTime.addingTimeInterval(4 * 3600)),
                sevenDay: RateWindow(usedPercentage: 70.0, resetsAt: baseTime.addingTimeInterval(12 * 3600)),
                updatedAt: baseTime
            ),
            "later": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 10.0, resetsAt: baseTime.addingTimeInterval(2 * 3600)),
                sevenDay: RateWindow(usedPercentage: 10.0, resetsAt: baseTime.addingTimeInterval(5 * 86_400)),
                updatedAt: baseTime
            ),
        ])

        let result = ProfileSelector.selectBest(
            profiles: [pFresh, pLater, pSoon],
            usage: usage,
            activeProfileId: "later",
            now: baseTime
        )

        XCTAssertEqual(result.selectedProfileId, "soon")
        XCTAssertEqual(result.rankedAvailableIds, ["soon", "later", "fresh"])
    }

    func testSoonestFiveHourResetBreaksWeeklyTie() {
        let sharedWeekly = baseTime.addingTimeInterval(3 * 86_400)
        let pA = makeProfile("a")
        let pB = makeProfile("b")

        let usage = UsageFile(profiles: [
            "a": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 50.0, resetsAt: baseTime.addingTimeInterval(4 * 3600)),
                sevenDay: RateWindow(usedPercentage: 20.0, resetsAt: sharedWeekly),
                updatedAt: baseTime
            ),
            "b": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 70.0, resetsAt: baseTime.addingTimeInterval(1 * 3600)),
                sevenDay: RateWindow(usedPercentage: 30.0, resetsAt: sharedWeekly),
                updatedAt: baseTime
            ),
        ])

        let result = ProfileSelector.selectBest(
            profiles: [pA, pB],
            usage: usage,
            activeProfileId: "a",
            now: baseTime
        )

        XCTAssertEqual(result.selectedProfileId, "b")
    }

    func testMostRemainingHeadroomBreaksResetTie() {
        let shared5 = baseTime.addingTimeInterval(2 * 3600)
        let shared7 = baseTime.addingTimeInterval(3 * 86_400)
        let pHeavy = makeProfile("heavy")
        let pLight = makeProfile("light")

        let usage = UsageFile(profiles: [
            "heavy": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 80.0, resetsAt: shared5),
                sevenDay: RateWindow(usedPercentage: 40.0, resetsAt: shared7),
                updatedAt: baseTime
            ),
            "light": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 25.0, resetsAt: shared5),
                sevenDay: RateWindow(usedPercentage: 30.0, resetsAt: shared7),
                updatedAt: baseTime
            ),
        ])

        let result = ProfileSelector.selectBest(
            profiles: [pHeavy, pLight],
            usage: usage,
            activeProfileId: "heavy",
            now: baseTime
        )

        XCTAssertEqual(result.selectedProfileId, "light")
    }

    /// A reading that lists every limit the account has, and no 5-hour one: the plan has weekly
    /// limits only. It is fully read, so it ranks on its merits and its reason names no 5-hour window.
    func testCompleteReadingWithoutFiveHourWindowIsFullyRead() {
        let usage = UsageFile(profiles: [
            "weeklyonly": ProfileUsage(
                fiveHour: nil,
                sevenDay: RateWindow(usedPercentage: 10.0, resetsAt: baseTime.addingTimeInterval(3600)),
                isComplete: true,
                updatedAt: baseTime
            ),
            "measured": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 30.0, resetsAt: baseTime.addingTimeInterval(7200)),
                sevenDay: RateWindow(usedPercentage: 60.0, resetsAt: baseTime.addingTimeInterval(4 * 86_400)),
                updatedAt: baseTime
            ),
        ])
        let (snapshots, result) = ProfileSelector.snapshots(
            profiles: [makeProfile("weeklyonly"), makeProfile("measured")],
            usage: usage,
            activeProfileId: nil,
            now: baseTime
        )
        XCTAssertEqual(result.rankedAvailableIds, ["weeklyonly", "measured"], "its week resets sooner")
        let weeklyOnly = snapshots.first { $0.profile.id == "weeklyonly" }!
        XCTAssertTrue(weeklyOnly.isConfirmed)
        XCTAssertTrue(weeklyOnly.hasNoFiveHourLimit)
        XCTAssertEqual(result.reason, "Soonest active weekly reset (in 1h; 7d 10%)")
    }

    /// A 5-hour window that was never reported is unknown, not 0 % used.
    func testAccountWithoutFiveHourReadingRanksAfterOnesWithBothWindows() {
        let usage = UsageFile(profiles: [
            "unread": ProfileUsage(
                fiveHour: nil,
                sevenDay: RateWindow(usedPercentage: 10.0, resetsAt: baseTime.addingTimeInterval(3600)),
                updatedAt: baseTime
            ),
            "measured": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 30.0, resetsAt: baseTime.addingTimeInterval(7200)),
                sevenDay: RateWindow(usedPercentage: 60.0, resetsAt: baseTime.addingTimeInterval(4 * 86_400)),
                updatedAt: baseTime
            ),
        ])
        let (snapshots, result) = ProfileSelector.snapshots(
            profiles: [makeProfile("unread"), makeProfile("measured")],
            usage: usage,
            activeProfileId: nil,
            now: baseTime
        )
        // Its weekly reset is sooner, which would win if the missing window counted as empty.
        XCTAssertEqual(result.rankedAvailableIds, ["measured", "unread"])
        let unread = snapshots.first { $0.profile.id == "unread" }!
        XCTAssertFalse(unread.isConfirmed)
        XCTAssertEqual(unread.remainingHeadroom, 90, "only windows with a reading count")
    }

    /// Exhausting Fable's scoped weekly limit caps Fable routing while keeping regular quota available.
    func testFableLimitAtThresholdKeepsRegularAvailableAndCapsFableScope() {
        let usage = UsageFile(profiles: [
            "fableOut": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 5.0, resetsAt: baseTime.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 40.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                scopedLimits: [ScopedRateWindow(name: "Fable", usedPercentage: 96.0, resetsAt: baseTime.addingTimeInterval(86_400))],
                updatedAt: baseTime
            ),
            "ok": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 50.0, resetsAt: baseTime.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 70.0, resetsAt: baseTime.addingTimeInterval(5 * 86_400)),
                scopedLimits: [ScopedRateWindow(name: "Fable", usedPercentage: 20.0, resetsAt: baseTime.addingTimeInterval(5 * 86_400))],
                updatedAt: baseTime
            ),
        ])
        let profiles = [makeProfile("fableOut"), makeProfile("ok")]
        let (snapshots, regularResult) = ProfileSelector.snapshots(
            profiles: profiles,
            usage: usage,
            activeProfileId: "fableOut",
            now: baseTime
        )
        // Regular scope: fableOut still has 60% weekly and 95% 5h left, resetting sooner.
        XCTAssertEqual(regularResult.selectedProfileId, "fableOut")
        XCTAssertEqual(regularResult.cappedIds, [])
        let fableOutSnap = snapshots.first { $0.profile.id == "fableOut" }!
        XCTAssertTrue(fableOutSnap.isAvailable)
        XCTAssertFalse(fableOutSnap.isFableAvailable)
        XCTAssertTrue(fableOutSnap.isFableOnlyOut)
        XCTAssertEqual(fableOutSnap.remainingHeadroom, 60, "regular headroom is not hidden by Fable")
        XCTAssertEqual(snapshots.first { $0.profile.id == "ok" }!.remainingHeadroom, 30)

        // Fable scope: fableOut is capped, so Fable selects ok.
        let fableResult = ProfileSelector.selectBest(
            profiles: profiles,
            usage: usage,
            activeProfileId: "fableOut",
            now: baseTime,
            scope: .fable
        )
        XCTAssertEqual(fableResult.selectedProfileId, "ok")
        XCTAssertEqual(fableResult.cappedIds, ["fableOut"])
    }

    func testAllCappedReportsNextReset() {
        let pA = makeProfile("a")
        let pB = makeProfile("b")

        let resetA = baseTime.addingTimeInterval(5 * 3600)
        let resetB = baseTime.addingTimeInterval(2 * 3600)

        let usage = UsageFile(profiles: [
            "a": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 99.0, resetsAt: resetA),
                sevenDay: RateWindow(usedPercentage: 50.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                updatedAt: baseTime
            ),
            "b": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 96.0, resetsAt: resetB),
                sevenDay: RateWindow(usedPercentage: 40.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                updatedAt: baseTime
            ),
        ])

        let result = ProfileSelector.selectBest(
            profiles: [pA, pB],
            usage: usage,
            activeProfileId: "a",
            now: baseTime
        )

        XCTAssertNil(result.selectedProfileId)
        XCTAssertEqual(result.nextResetProfileId, "b")
        XCTAssertEqual(result.nextResetAt, resetB)
    }

    func testExpiredCapBecomesAvailableAgain() {
        let pA = makeProfile("a")
        let pB = makeProfile("b")

        let usage = UsageFile(profiles: [
            "a": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 100.0, resetsAt: baseTime.addingTimeInterval(-10)),
                sevenDay: RateWindow(usedPercentage: 30.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                updatedAt: baseTime.addingTimeInterval(-3600)
            ),
            "b": ProfileUsage(
                fiveHour: RateWindow(usedPercentage: 98.0, resetsAt: baseTime.addingTimeInterval(3600)),
                sevenDay: RateWindow(usedPercentage: 40.0, resetsAt: baseTime.addingTimeInterval(86_400)),
                updatedAt: baseTime
            ),
        ])

        let result = ProfileSelector.selectBest(
            profiles: [pA, pB],
            usage: usage,
            activeProfileId: "b",
            now: baseTime
        )

        XCTAssertEqual(result.selectedProfileId, "a")
    }
}
