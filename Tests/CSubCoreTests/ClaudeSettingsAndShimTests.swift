import XCTest
@testable import CSubCore

final class ClaudeSettingsAndShimTests: XCTestCase {
    private var tempHome: URL!
    private var paths: CSubPaths!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("csub-shim-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: tempHome)
    }

    override func tearDownWithError() throws {
        if let tempHome {
            try? FileManager.default.removeItem(at: tempHome)
        }
    }

    func testWireStatusLinePreservesExistingSettingsAndCapturesChain() throws {
        let profileDir = paths.defaultProfileDir(for: "work")
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        let settingsURL = profileDir.appendingPathComponent("settings.json")

        let initial = """
        {
          "theme": "dark",
          "hooks": { "PreToolUse": [] },
          "statusLine": {
            "type": "command",
            "command": "~/.claude/my-status.sh"
          }
        }
        """
        try Data(initial.utf8).write(to: settingsURL)

        let wire = try ClaudeSettingsManager.wireStatusLine(
            profileId: "work",
            profileConfigDir: profileDir,
            csubExecutablePath: "/Users/test/.local/bin/csub"
        )

        XCTAssertEqual(wire.previousChainedCommand, "~/.claude/my-status.sh")
        XCTAssertEqual(wire.commandWritten, "/Users/test/.local/bin/csub statusline")

        let writtenData = try Data(contentsOf: settingsURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: writtenData) as? [String: Any])
        XCTAssertEqual(json["theme"] as? String, "dark")
        XCTAssertNotNil(json["hooks"])
        let sl = try XCTUnwrap(json["statusLine"] as? [String: Any])
        XCTAssertEqual(sl["type"] as? String, "command")
        XCTAssertEqual(sl["command"] as? String, "/Users/test/.local/bin/csub statusline")
    }

    func testCopyNonAuthMCPServersStripsSecretsAndEnv() throws {
        let sourceClaudeJson = tempHome.appendingPathComponent(".claude.json")
        let sourceContent = """
        {
          "oauthAccount": { "emailAddress": "secret@example.com" },
          "mcpServers": {
            "posthog": {
              "type": "http",
              "url": "https://mcp.posthog.com/mcp",
              "headers": { "Authorization": "Bearer secret-token" }
            },
            "pencil": {
              "type": "stdio",
              "command": "/usr/local/bin/mcp-server",
              "args": ["--app", "desktop"],
              "env": { "SECRET_KEY": "do-not-copy" }
            }
          }
        }
        """
        try Data(sourceContent.utf8).write(to: sourceClaudeJson)

        let profileDir = paths.defaultProfileDir(for: "work")
        let result = try ClaudeSettingsManager.copyNonAuthMCPServers(
            from: sourceClaudeJson,
            toProfileConfigDir: profileDir
        )

        XCTAssertEqual(result.copiedServerNames, ["pencil", "posthog"])
        XCTAssertEqual(result.strippedAuthFieldsFrom, ["pencil", "posthog"])

        let targetJsonURL = profileDir.appendingPathComponent(".claude.json")
        let targetData = try Data(contentsOf: targetJsonURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: targetData) as? [String: Any])
        XCTAssertNil(root["oauthAccount"])
        let servers = try XCTUnwrap(root["mcpServers"] as? [String: Any])
        let posthog = try XCTUnwrap(servers["posthog"] as? [String: Any])
        XCTAssertEqual(posthog["url"] as? String, "https://mcp.posthog.com/mcp")
        XCTAssertNil(posthog["headers"])

        let pencil = try XCTUnwrap(servers["pencil"] as? [String: Any])
        XCTAssertEqual(pencil["command"] as? String, "/usr/local/bin/mcp-server")
        XCTAssertEqual(pencil["args"] as? [String], ["--app", "desktop"])
        XCTAssertNil(pencil["env"])
    }

    func testShimInjectsConfigDirRespectsOverrideAndNeverRecurses() throws {
        // Install fake real `claude` binary in tempHome/.local/bin/claude
        let realBinDir = tempHome.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: realBinDir, withIntermediateDirectories: true)
        let fakeRealClaude = realBinDir.appendingPathComponent("claude")
        let fakeScript = """
        #!/bin/sh
        printf 'REAL_CLAUDE|DIR=%s|ARGS=%s\\n' "${CLAUDE_CONFIG_DIR:-UNSET}" "$*"
        """
        try AtomicFile.writeString(fakeScript + "\n", to: fakeRealClaude, permissions: 0o755)

        // Install the real shim in paths.shimDir/claude
        let shimURL = try ShimInstaller.installShim(paths: paths)
        XCTAssertTrue(ShimInstaller.isShimFile(at: shimURL.path))
        XCTAssertFalse(ShimInstaller.isShimFile(at: fakeRealClaude.path))

        // Create two profiles
        let store = CSubStore(paths: paths)
        let work = try store.registerProfile(rawName: "work")
        let personal = try store.registerProfile(rawName: "personal")
        try FileManager.default.createDirectory(atPath: work.configDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: personal.configDir, withIntermediateDirectories: true)

        let testPath = "\(paths.shimDir.path):\(realBinDir.path):/usr/bin:/bin"

        func runShim(extraEnv: [String: String] = [:], args: [String] = ["--resume", "abc"]) throws -> String {
            let p = Process()
            p.executableURL = shimURL
            p.arguments = args
            var env: [String: String] = [
                "HOME": tempHome.path,
                "PATH": testPath,
                "CSUB_CONFIG_DIR": paths.configDir.path,
                "CSUB_PROFILES_DIR": paths.profilesRoot.path,
            ]
            for (k, v) in extraEnv { env[k] = v }
            p.environment = env
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            p.waitUntilExit()
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(p.terminationStatus, 0, "Shim failed: \(errText)")
            return (String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 1. Active is "work" -> shim sets CLAUDE_CONFIG_DIR to work
        XCTAssertEqual(try runShim(), "REAL_CLAUDE|DIR=\(work.configDir)|ARGS=--resume abc")

        // 2. Switch to "personal" -> shim immediately picks personal
        try store.switchToProfile(query: "personal")
        XCTAssertEqual(try runShim(), "REAL_CLAUDE|DIR=\(personal.configDir)|ARGS=--resume abc")

        // 3. Explicit CLAUDE_CONFIG_DIR passed by caller -> shim leaves it untouched!
        XCTAssertEqual(
            try runShim(extraEnv: ["CLAUDE_CONFIG_DIR": "/tmp/custom-override"]),
            "REAL_CLAUDE|DIR=/tmp/custom-override|ARGS=--resume abc"
        )
    }

    func testShimRoutesFableModelsToActiveFableWhileKeepingRegularAndPinsStrict() throws {
        let realBinDir = tempHome.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: realBinDir, withIntermediateDirectories: true)
        let fakeRealClaude = realBinDir.appendingPathComponent("claude")
        let fakeScript = """
        #!/bin/sh
        printf 'REAL_CLAUDE|DIR=%s|ARGS=%s\\n' "${CLAUDE_CONFIG_DIR:-UNSET}" "$*"
        """
        try AtomicFile.writeString(fakeScript + "\n", to: fakeRealClaude, permissions: 0o755)

        let shimURL = try ShimInstaller.installShim(paths: paths)
        let store = CSubStore(paths: paths)
        let primary = try store.registerProfile(rawName: "primary")
        let fableAcct = try store.registerProfile(rawName: "fableacct")
        let pinnedAcct = try store.registerProfile(rawName: "pinnedacct")
        for p in [primary, fableAcct, pinnedAcct] {
            try FileManager.default.createDirectory(atPath: p.configDir, withIntermediateDirectories: true)
        }

        // Route Fable separately to fableacct while active stays on primary.
        try store.switchFableToProfile(query: "fableacct")

        // Create a pinned project folder pinned to pinnedacct.
        let pinnedRepo = tempHome.appendingPathComponent("pinned-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: pinnedRepo, withIntermediateDirectories: true)
        _ = try ProjectPins.pin(folder: pinnedRepo.path, to: pinnedAcct, paths: paths)

        let testPath = "\(paths.shimDir.path):\(realBinDir.path):/usr/bin:/bin"

        func runShim(cwd: URL? = nil, extraEnv: [String: String] = [:], args: [String]) throws -> String {
            let p = Process()
            p.executableURL = shimURL
            p.arguments = args
            if let cwd { p.currentDirectoryURL = cwd }
            var env: [String: String] = [
                "HOME": tempHome.path,
                "PATH": testPath,
                "CSUB_CONFIG_DIR": paths.configDir.path,
                "CSUB_PROFILES_DIR": paths.profilesRoot.path,
            ]
            for (k, v) in extraEnv { env[k] = v }
            p.environment = env
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            p.waitUntilExit()
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(p.terminationStatus, 0, "Shim failed: \(errText)")
            return (String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Regular models and default launch stay on primary.
        XCTAssertEqual(
            try runShim(args: ["--model", "claude-opus-5-5", "-p", "hi"]),
            "REAL_CLAUDE|DIR=\(primary.configDir)|ARGS=--model claude-opus-5-5 -p hi"
        )
        XCTAssertEqual(
            try runShim(args: ["-p", "hi"]),
            "REAL_CLAUDE|DIR=\(primary.configDir)|ARGS=-p hi"
        )

        // Fable via `--model <id>`, `--model=<id>`, and `ANTHROPIC_MODEL` all route to fableacct.
        XCTAssertEqual(
            try runShim(args: ["--output-format", "stream-json", "--model", "claude-fable-5-2", "--resume", "abc"]),
            "REAL_CLAUDE|DIR=\(fableAcct.configDir)|ARGS=--output-format stream-json --model claude-fable-5-2 --resume abc"
        )
        XCTAssertEqual(
            try runShim(args: ["--model=claude-fable-5-2", "-p", "hi"]),
            "REAL_CLAUDE|DIR=\(fableAcct.configDir)|ARGS=--model=claude-fable-5-2 -p hi"
        )
        XCTAssertEqual(
            try runShim(extraEnv: ["ANTHROPIC_MODEL": "Fable"], args: ["-p", "hi"]),
            "REAL_CLAUDE|DIR=\(fableAcct.configDir)|ARGS=-p hi"
        )

        // Project pin stays strict even for Fable!
        XCTAssertEqual(
            try runShim(cwd: pinnedRepo, args: ["--model", "claude-fable-5-2", "-p", "hi"]),
            "REAL_CLAUDE|DIR=\(pinnedAcct.configDir)|ARGS=--model claude-fable-5-2 -p hi"
        )

        // Explicit CLAUDE_CONFIG_DIR override wins over Fable route.
        XCTAssertEqual(
            try runShim(extraEnv: ["CLAUDE_CONFIG_DIR": "/tmp/explicit"], args: ["--model", "claude-fable-5-2"]),
            "REAL_CLAUDE|DIR=/tmp/explicit|ARGS=--model claude-fable-5-2"
        )

        // Clearing Fable route falls back to primary.
        try store.clearFableRoute()
        XCTAssertEqual(
            try runShim(args: ["--model", "claude-fable-5-2", "-p", "hi"]),
            "REAL_CLAUDE|DIR=\(primary.configDir)|ARGS=--model claude-fable-5-2 -p hi"
        )
    }

    func testVersionCheckForRateLimitsSupport() {
        XCTAssertTrue(ShimInstaller.versionSupportsRateLimits("2.1.80 (Claude Code)"))
        XCTAssertTrue(ShimInstaller.versionSupportsRateLimits("2.1.329 (Claude Code)"))
        XCTAssertTrue(ShimInstaller.versionSupportsRateLimits("2.2.0"))
        XCTAssertTrue(ShimInstaller.versionSupportsRateLimits("3.0.0"))
        XCTAssertFalse(ShimInstaller.versionSupportsRateLimits("2.1.79 (Claude Code)"))
        XCTAssertFalse(ShimInstaller.versionSupportsRateLimits("1.9.99"))
        XCTAssertFalse(ShimInstaller.versionSupportsRateLimits(nil))
    }

    func testInspectAccountStatusDetectsSignedInMetadata() throws {
        let profileDir = paths.defaultProfileDir(for: "work")
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)

        let unsigned = ClaudeSettingsManager.inspectAccountStatus(profileConfigDir: profileDir, paths: paths)
        XCTAssertFalse(unsigned.isSignedIn)
        XCTAssertNil(unsigned.emailAddress)

        let claudeJson = profileDir.appendingPathComponent(".claude.json")
        try Data("""
        {
          "oauthAccount": {
            "accountUuid": "1111-2222",
            "emailAddress": "work@example.com"
          }
        }
        """.utf8).write(to: claudeJson)

        let signed = ClaudeSettingsManager.inspectAccountStatus(profileConfigDir: profileDir, paths: paths)
        XCTAssertTrue(signed.isSignedIn)
        XCTAssertEqual(signed.emailAddress, "work@example.com")
    }

    func testPrivateBrowserResolvesDefaultAndCreatesHelperScript() throws {
        let chrome = PrivateBrowser.resolvePrivateTarget(
            defaultBundleId: "com.google.chrome",
            fileExists: { $0 == "/Applications/Google Chrome.app" }
        )
        XCTAssertEqual(chrome?.appName, "Google Chrome")
        XCTAssertEqual(chrome?.privateFlag, "--incognito")

        let firefoxFallback = PrivateBrowser.resolvePrivateTarget(
            defaultBundleId: "com.apple.safari",
            fileExists: { $0 == "/Applications/Firefox.app" }
        )
        XCTAssertEqual(firefoxFallback?.appName, "Firefox")
        XCTAssertEqual(firefoxFallback?.privateFlag, "--private-window")

        let helper = try PrivateBrowser.ensureHelperScript(paths: paths, csubExecutablePath: "/usr/local/bin/csub")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helper.path))
        let content = try String(contentsOf: helper, encoding: .utf8)
        XCTAssertTrue(content.contains("open-private"))

        XCTAssertEqual(
            try PrivateBrowser.validatedBrowserURL("https://claude.ai/oauth/authorize?state=abc"),
            "https://claude.ai/oauth/authorize?state=abc"
        )
        XCTAssertThrowsError(try PrivateBrowser.validatedBrowserURL("file:///etc/passwd"))
        XCTAssertThrowsError(try PrivateBrowser.validatedBrowserURL("javascript:alert(1)"))
        XCTAssertThrowsError(try PrivateBrowser.validatedBrowserURL("--gpu-launcher=id"))
        XCTAssertThrowsError(try PrivateBrowser.validatedBrowserURL(""))
    }

    func testInspectCachedUsageMatchesAccountUuidFromDefaultClaudeJson() throws {
        // Default ~/.claude.json has cachedUsageUtilization for account-A
        let defaultJson = """
        {
          "oauthAccount": { "accountUuid": "uuid-A", "emailAddress": "a@example.com" },
          "cachedUsageUtilization": {
            "fetchedAtMs": 1795480934995,
            "accountUuid": "uuid-A",
            "utilization": {
              "five_hour": null,
              "seven_day": {
                "utilization": 28,
                "resets_at": "2026-11-27T11:59:58.924016+00:00"
              },
              "limits": [
                {
                  "kind": "weekly_all",
                  "group": "weekly",
                  "percent": 28,
                  "resets_at": "2026-11-27T11:59:58.924016+00:00",
                  "scope": null
                },
                {
                  "kind": "weekly_scoped",
                  "group": "weekly",
                  "percent": 27,
                  "resets_at": "2026-11-27T11:59:59.924167+00:00",
                  "scope": { "model": { "display_name": "Fable" }, "surface": null }
                }
              ]
            }
          }
        }
        """
        try Data(defaultJson.utf8).write(to: paths.defaultClaudeJson)

        // Profile A has same accountUuid -> inherits cached utilization
        let dirA = paths.defaultProfileDir(for: "acct-a")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try Data("""
        { "oauthAccount": { "accountUuid": "uuid-A", "emailAddress": "a@example.com" } }
        """.utf8).write(to: dirA.appendingPathComponent(".claude.json"))

        // Profile B has different accountUuid -> must NOT inherit A's utilization!
        let dirB = paths.defaultProfileDir(for: "acct-b")
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("""
        { "oauthAccount": { "accountUuid": "uuid-B", "emailAddress": "b@example.com" } }
        """.utf8).write(to: dirB.appendingPathComponent(".claude.json"))

        let usageA = ClaudeSettingsManager.inspectCachedUsage(profileConfigDir: dirA, paths: paths)
        XCTAssertEqual(usageA?.sevenDay?.usedPercentage, 28)
        XCTAssertNotNil(usageA?.sevenDay?.resetsAt)
        XCTAssertNil(usageA?.fiveHour)
        XCTAssertEqual(usageA?.scopedLimits?.count, 1)
        XCTAssertEqual(usageA?.scopedLimits?.first?.name, "Fable")
        XCTAssertEqual(usageA?.scopedLimits?.first?.usedPercentage, 27)
        XCTAssertNotNil(usageA?.scopedLimits?.first?.resetsAt)

        let usageB = ClaudeSettingsManager.inspectCachedUsage(profileConfigDir: dirB, paths: paths)
        XCTAssertNil(usageB)
    }

    /// Claude Code's own limit resets (`/limit-reset`), read from the account's `.claude.json`: the
    /// offer flags, and the count when Claude Code saved its `cedar_ember` status (shape as Claude
    /// Code 2.1.331 validates it).
    func testLimitResetsComeFromClaudeCodesSavedFlagsAndStatus() throws {
        let file = tempHome.appendingPathComponent("acct.claude.json")
        func write(_ json: String) throws { try json.write(to: file, atomically: true, encoding: .utf8) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!

        try write(#"""
        {"cachedGrowthBookFeatures": {"tengu_cedar_ember": {"enabled": true, "version": 3}},
         "cachedUsageUtilization": {"fetchedAtMs": 1795700000000, "utilization": {"cedar_ember": {"eligible": true, "grants": [
           {"id": "g1", "label": "Limit reset", "resets_total": 3, "resets_left": 2, "ends_at": "2026-12-03T12:00:00.123456+00:00", "clears": ["five_hour"], "paused": false, "usable_now": false, "use_requires_limit": true, "percent_used": {}, "blocking": [], "type": "full", "gives_back_weekly": false},
           {"id": "g2", "label": "Paused", "resets_total": 1, "resets_left": 1, "paused": true}]}}}}
        """#)
        let held = try XCTUnwrap(LimitResets.inspect(claudeJson: file))
        XCTAssertEqual(held.resetsLeft, 2, "a paused grant is not counted")
        XCTAssertEqual(held.summary(calendar: utc).value, "2 left")
        XCTAssertEqual(held.summary(calendar: utc).detail, "use by 3 Dec · run /limit-reset in Claude Code")

        // Offered, but no count saved: say so instead of guessing a number.
        try write(#"{"cachedGrowthBookFeatures": {"tengu_nifty_lemur": {"enabled": true}}, "cachedUsageUtilization": {"utilization": {"cedar_ember": null}}}"#)
        let weekly = try XCTUnwrap(LimitResets.inspect(claudeJson: file))
        XCTAssertNil(weekly.resetsLeft)
        XCTAssertEqual(weekly.summary().value, "1 a week")

        // The flag saved as off and no status: not offered.
        try write(#"{"cachedGrowthBookFeatures": {"tengu_nifty_lemur": {"enabled": false, "version": 0}}, "cachedUsageUtilization": {"utilization": {"cedar_ember": null}}}"#)
        XCTAssertEqual(try XCTUnwrap(LimitResets.inspect(claudeJson: file)).summary().value, "None")

        // Claude Code never ran in the account: nothing is known, no row.
        try write(#"{"numStartups": 1}"#)
        XCTAssertNil(LimitResets.inspect(claudeJson: file))
    }
}
