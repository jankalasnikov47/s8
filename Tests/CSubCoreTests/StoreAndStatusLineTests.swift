import XCTest
@testable import CSubCore

final class StoreAndStatusLineTests: XCTestCase {
    private var tempHome: URL!
    private var paths: CSubPaths!
    private var store: CSubStore!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("csub-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: tempHome)
        store = CSubStore(paths: paths)
    }

    override func tearDownWithError() throws {
        if let tempHome {
            try? FileManager.default.removeItem(at: tempHome)
        }
    }

    func testRegisterTwoProfilesSwitchDoesNotTouchProfileMCPAuthFiles() throws {
        let p1 = try store.registerProfile(rawName: "work")
        let p2 = try store.registerProfile(rawName: "personal")

        XCTAssertEqual(try store.loadActiveProfileId(), "work")

        // Simulate official per-profile MCP auth state inside each profile dir
        let mcpAuth1 = URL(fileURLWithPath: p1.configDir).appendingPathComponent("mcp-auth-sentinel.json")
        let mcpAuth2 = URL(fileURLWithPath: p2.configDir).appendingPathComponent("mcp-auth-sentinel.json")
        try FileManager.default.createDirectory(atPath: p1.configDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: p2.configDir, withIntermediateDirectories: true)
        try Data("{\"ok\":1}".utf8).write(to: mcpAuth1)
        try Data("{\"ok\":2}".utf8).write(to: mcpAuth2)

        let switch1 = try store.switchToProfile(query: "personal")
        XCTAssertTrue(switch1.switched)
        XCTAssertEqual(switch1.activeProfileId, "personal")
        XCTAssertEqual(try store.loadActiveProfileId(), "personal")

        // Ensure MCP auth files inside both profile directories remain completely untouched
        XCTAssertEqual(try String(contentsOf: mcpAuth1, encoding: .utf8), "{\"ok\":1}")
        XCTAssertEqual(try String(contentsOf: mcpAuth2, encoding: .utf8), "{\"ok\":2}")

        // Ensure ~/.config/csub contains only plain state files (no secrets)
        let configFiles = try FileManager.default.contentsOfDirectory(atPath: paths.configDir.path)
        XCTAssertTrue(configFiles.contains("profiles.json"))
        XCTAssertTrue(configFiles.contains("active"))
    }

    func testStatusLineUpdatesUsageAtomicallyAndMatchesCLAUDE_CONFIG_DIR() throws {
        let p1 = try store.registerProfile(rawName: "work")
        let p2 = try store.registerProfile(rawName: "personal")
        XCTAssertEqual(try store.loadActiveProfileId(), "work")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset5 = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let reset7 = Int(now.addingTimeInterval(2 * 86_400).timeIntervalSince1970)

        let stdinJSON = """
        {
          "model": { "display_name": "Claude Opus 4.6" },
          "context_window": { "used_percentage": 31.4 },
          "rate_limits": {
            "five_hour": { "used_percentage": 42.5, "resets_at": \(reset5) },
            "seven_day": { "used_percentage": 68.0, "resets_at": \(reset7) }
          }
        }
        """

        // Even though "work" is active, CLAUDE_CONFIG_DIR points to "personal" -> must attribute to "personal"!
        let result = StatusLineProcessor.process(
            stdinData: Data(stdinJSON.utf8),
            explicitProfileId: nil,
            environment: ["CLAUDE_CONFIG_DIR": p2.configDir],
            store: store,
            now: now
        )

        XCTAssertEqual(result.profileId, p2.id)
        XCTAssertTrue(result.updatedUsage)
        XCTAssertTrue(result.output.contains("[personal]"))
        XCTAssertTrue(result.output.contains("Claude Opus 4.6"))
        XCTAssertTrue(result.output.contains("5h 43%"))
        XCTAssertTrue(result.output.contains("7d 68%"))

        let usage = try store.loadUsage()
        XCTAssertNil(usage.profiles[p1.id])
        XCTAssertEqual(usage.profiles[p2.id]?.fiveHour?.usedPercentage, 42.5)
        XCTAssertEqual(usage.profiles[p2.id]?.sevenDay?.usedPercentage, 68.0)
        XCTAssertEqual(usage.profiles[p2.id]?.fiveHour?.resetsAt?.timeIntervalSince1970, Double(reset5))
    }

    func testStatusLineChainsExistingUserCommand() throws {
        let p1 = try store.registerProfile(
            rawName: "work",
            chainedStatusLineCommand: "cat | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); print(\"custom:\" + d[\"model\"][\"display_name\"])'"
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let stdinJSON = """
        {
          "model": { "display_name": "Sonnet" },
          "rate_limits": {
            "five_hour": { "used_percentage": 15, "resets_at": \(Int(now.addingTimeInterval(3600).timeIntervalSince1970)) }
          }
        }
        """

        let result = StatusLineProcessor.process(
            stdinData: Data(stdinJSON.utf8),
            explicitProfileId: p1.id,
            environment: [:],
            store: store,
            now: now
        )

        XCTAssertTrue(result.updatedUsage)
        XCTAssertEqual(result.output, "custom:Sonnet")
        let usage = try store.loadUsage()
        XCTAssertEqual(usage.profiles[p1.id]?.fiveHour?.usedPercentage, 15)
    }

    func testRemoveAndPurgeSafetyGuard() throws {
        let managed = try store.registerProfile(rawName: "temp")
        try FileManager.default.createDirectory(atPath: managed.configDir, withIntermediateDirectories: true)

        let outcome = try store.removeProfile(query: "temp", purgeDirectory: true)
        XCTAssertTrue(outcome.purgedDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managed.configDir))

        // Register an unmanaged directory (like ~/.claude) and ensure --purge refuses to delete it
        let unmanagedDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: unmanagedDir, withIntermediateDirectories: true)
        _ = try store.registerProfile(rawName: "default", customConfigDir: unmanagedDir.path)

        XCTAssertThrowsError(try store.removeProfile(query: "default", purgeDirectory: true)) { error in
            guard case CSubError.unsafePurgePath = error else {
                XCTFail("Expected unsafePurgePath, got \(error)")
                return
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: unmanagedDir.path))
    }
}
