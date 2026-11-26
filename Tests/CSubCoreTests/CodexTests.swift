import XCTest
@testable import CSubCore

/// OpenAI (Codex) accounts: their usage comes from Codex's own session logs, and their selection
/// lives next to the Claude one without touching it.
final class CodexTests: XCTestCase {
    private var home: URL!
    private var paths: CSubPaths!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("csub-codex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    /// A `token_count` line as Codex 0.166 writes it: 5-hour window first, weekly second.
    func testCodexLogLineGivesTheFiveHourAndWeeklyWindows() throws {
        let line = #"{"timestamp":"2026-11-24T10:05:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":20.0,"window_minutes":300,"resets_at":1795700000},"secondary":{"used_percent":52.0,"window_minutes":10080,"resets_at":1796000000},"plan_type":"plus"}}}"#
        let usage = try XCTUnwrap(CodexUsage.parse(line: line))
        XCTAssertEqual(usage.fiveHour, RateWindow(usedPercentage: 20, resetsAt: Date(timeIntervalSince1970: 1_795_700_000)))
        XCTAssertEqual(usage.sevenDay, RateWindow(usedPercentage: 52, resetsAt: Date(timeIntervalSince1970: 1_796_000_000)))

        // Sessions on a provider that reports no limits leave both windows empty: no reading.
        XCTAssertNil(CodexUsage.parse(line: #"{"timestamp":"2026-11-24T10:06:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":null,"secondary":null}}}"#))
    }

    func testOpenAIAccountsHaveTheirOwnSelectionAndOldProfilesStayClaude() throws {
        let store = CSubStore(paths: paths)
        try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
        // profiles.json from before OpenAI support: no `provider` key.
        try Data(#"{"version":1,"profiles":[{"id":"work","name":"work","configDir":"/tmp/claude-work","createdAt":"2026-11-01T00:00:00Z"}]}"#.utf8)
            .write(to: paths.profilesFile)
        try store.saveActiveProfileId("work")

        let first = try store.registerProfile(rawName: "plus", provider: .codex)
        try store.registerProfile(rawName: "pro", provider: .codex)
        XCTAssertEqual(try store.profile(matching: "work")?.provider, .claude)
        XCTAssertEqual(first.configDir, home.appendingPathComponent(".codex-profiles/plus").path)
        XCTAssertEqual(try store.loadActiveProfileId(provider: .codex), "plus", "the first OpenAI account is selected")

        try store.switchToProfile(query: "pro")
        XCTAssertEqual(try store.loadActiveProfileId(provider: .codex), "pro")
        XCTAssertEqual(try store.loadActiveProfileId(), "work", "the Claude selection is untouched")
        XCTAssertEqual(try String(contentsOf: paths.activeDirFile(for: .codex), encoding: .utf8), home.appendingPathComponent(".codex-profiles/pro").path + "\n")
        XCTAssertEqual(try store.status(provider: .codex).snapshots.map(\.profile.id), ["plus", "pro"])
        XCTAssertEqual(try store.status().snapshots.map(\.profile.id), ["work"])
    }
}
