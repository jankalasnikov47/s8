import XCTest
@testable import CSubCore

/// `csub setup` edits the user's shell startup files, T3 Code settings and account folders,
/// so each edit is checked against a throwaway home directory.
final class IntegrationTests: XCTestCase {
    private var home: URL!
    private var paths: CSubPaths!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("csub-integration-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: home)
    }

    func testShellPathLineIsAppendedOnceAndWrittenThroughASymlink() throws {
        // ~/.zshrc is a symlink into a dotfiles folder: the link must survive the edit.
        let dotfiles = home.appendingPathComponent("dotfiles", isDirectory: true)
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let realRc = dotfiles.appendingPathComponent("zshrc")
        try "export PATH=\"$HOME/.local/bin:$PATH\"".write(to: realRc, atomically: true, encoding: .utf8)
        let rc = home.appendingPathComponent(".zshrc")
        try fm.createSymbolicLink(at: rc, withDestinationURL: realRc)

        XCTAssertTrue(try Integration.ensureShellPathLine(in: rc, paths: paths))
        XCTAssertFalse(try Integration.ensureShellPathLine(in: rc, paths: paths))

        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: rc.path))
        let text = try String(contentsOf: realRc, encoding: .utf8)
        XCTAssertEqual(
            text,
            """
            export PATH="$HOME/.local/bin:$PATH"

            # >>> csub claude shim >>>
            # Start `claude` through csub so the selected subscription applies.
            export PATH="$HOME/.local/share/csub/bin:$PATH"
            # <<< csub claude shim <<<

            """
        )
    }

    func testT3CodeUnpinnedClaudeInstancesAreRepointedAndPinnedOnesLeftAlone() throws {
        try fm.createDirectory(at: paths.t3SettingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings = """
        {
          "defaultAutoPull": true,
          "providerInstances": {
            "codex": { "driver": "codex", "config": { "binaryPath": "/opt/codex" } },
            "claudeAgent": { "driver": "claudeAgent", "config": { "binaryPath": "/Users/test/.local/bin/claude" } },
            "claudeWork": { "driver": "claudeAgent", "config": { "binaryPath": "/Users/test/.local/bin/claude", "homePath": "~/.claude-work" } }
          }
        }
        """
        try settings.write(to: paths.t3SettingsFile, atomically: true, encoding: .utf8)

        XCTAssertEqual(Integration.t3InstancesBypassingShim(paths: paths), ["claudeAgent"])
        XCTAssertEqual(try Integration.pointT3CodeAtShim(paths: paths), ["claudeAgent"])
        XCTAssertEqual(Integration.t3InstancesBypassingShim(paths: paths), [])

        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: paths.t3SettingsFile)) as? [String: Any])
        let instances = try XCTUnwrap(root["providerInstances"] as? [String: Any])
        func binary(_ key: String) -> String? {
            ((instances[key] as? [String: Any])?["config"] as? [String: Any])?["binaryPath"] as? String
        }
        XCTAssertEqual(binary("claudeAgent"), paths.shimExecutable.path)
        XCTAssertEqual(binary("claudeWork"), "/Users/test/.local/bin/claude")
        XCTAssertEqual(binary("codex"), "/opt/codex")
        XCTAssertEqual(root["defaultAutoPull"] as? Bool, true)
        // The untouched original is kept next to it.
        XCTAssertEqual(try String(contentsOf: paths.t3SettingsFile.appendingPathExtension("before-csub"), encoding: .utf8), settings)
    }

    func testLinkSharedItemsSharesSessionsAndNeverDeletesContent() throws {
        let defaultDir = paths.defaultClaudeDir
        try fm.createDirectory(at: defaultDir.appendingPathComponent("projects/app"), withIntermediateDirectories: true)
        try "{\"model\":\"haiku\"}".write(to: defaultDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        let profileDir = paths.defaultProfileDir(for: "second")
        try fm.createDirectory(at: profileDir.appendingPathComponent("plans"), withIntermediateDirectories: true)
        try "own plan".write(to: profileDir.appendingPathComponent("plans/keep.md"), atomically: true, encoding: .utf8)
        try "{\"statusLine\":{}}".write(to: profileDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        try "{\"oauthAccount\":{}}".write(to: profileDir.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        XCTAssertFalse(Integration.isSharing(profileConfigDir: profileDir, paths: paths))
        let report = try Integration.linkSharedItems(profileConfigDir: profileDir, paths: paths)

        XCTAssertTrue(Integration.isSharing(profileConfigDir: profileDir, paths: paths))
        XCTAssertEqual(report.kept, ["plans"])
        XCTAssertEqual(report.setAside, ["settings.json"])
        // A session written under ~/.claude is visible from the second account's folder.
        XCTAssertTrue(fm.fileExists(atPath: profileDir.appendingPathComponent("projects/app").path))
        XCTAssertEqual(try String(contentsOf: profileDir.appendingPathComponent("settings.json"), encoding: .utf8), "{\"model\":\"haiku\"}")
        XCTAssertEqual(try String(contentsOf: profileDir.appendingPathComponent("settings.json.before-csub"), encoding: .utf8), "{\"statusLine\":{}}")
        XCTAssertEqual(try String(contentsOf: profileDir.appendingPathComponent("plans/keep.md"), encoding: .utf8), "own plan")
        // The account's own login file is a real file, not a link.
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: profileDir.appendingPathComponent(".claude.json").path))

        // Running it again changes nothing.
        XCTAssertEqual(try Integration.linkSharedItems(profileConfigDir: profileDir, paths: paths), Integration.LinkReport(kept: ["plans"]))
    }

    func testShimFollowsTheRegisteredFolderAndNotesTheSession() throws {
        let realBin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: realBin, withIntermediateDirectories: true)
        try AtomicFile.writeString(
            "#!/bin/sh\nprintf 'DIR=%s PID=%s\\n' \"${CLAUDE_CONFIG_DIR:-UNSET}\" \"$$\"\n",
            to: realBin.appendingPathComponent("claude"),
            permissions: 0o755
        )
        let shim = try ShimInstaller.installShim(paths: paths)

        let store = CSubStore(paths: paths)
        // "main" uses ~/.claude although a stale ~/.claude-profiles/main folder is still on disk.
        try fm.createDirectory(at: paths.defaultProfileDir(for: "main"), withIntermediateDirectories: true)
        try store.registerProfile(rawName: "main", customConfigDir: paths.defaultClaudeDir.path)
        let second = try store.registerProfile(rawName: "second")

        func run(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = shim
            p.arguments = args
            p.environment = ["HOME": home.path, "PATH": "\(paths.shimDir.path):\(realBin.path):/usr/bin:/bin"]
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            p.waitUntilExit()
            return (String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        /// The account the session note names: its first line (the folder follows on the third).
        func note(forOutput output: String) -> String? {
            let pid = output.components(separatedBy: "PID=").last ?? ""
            return (try? String(contentsOf: paths.sessionsDir.appendingPathComponent(pid), encoding: .utf8))?
                .components(separatedBy: "\n").first
        }

        let onMain = try run(["--resume", "abc"])
        XCTAssertTrue(onMain.hasPrefix("DIR=UNSET "), onMain)
        XCTAssertEqual(note(forOutput: onMain), "main")

        try store.switchToProfile(query: "second")
        let onSecond = try run([])
        XCTAssertTrue(onSecond.hasPrefix("DIR=\(second.configDir) "), onSecond)
        XCTAssertEqual(note(forOutput: onSecond), "second")

        // A version check is not a session.
        XCTAssertNil(note(forOutput: try run(["--version"])))
    }

    func testSessionRegistryCountsLiveSessionsAndDropsStaleNotes() throws {
        try fm.createDirectory(at: paths.sessionsDir, withIntermediateDirectories: true)
        let ownPid = ProcessInfo.processInfo.processIdentifier

        // This test process stands in for a running session.
        let live = paths.sessionsDir.appendingPathComponent("\(ownPid)")
        try "second\n".write(to: live, atomically: true, encoding: .utf8)
        XCTAssertEqual(SessionRegistry.countsByProfile(paths: paths), ["second": 1])

        // Pid 99999999 is above the macOS pid limit, so no process can have it.
        let dead = paths.sessionsDir.appendingPathComponent("99999999")
        try "main\n".write(to: dead, atomically: true, encoding: .utf8)
        // A note older than the process that now has the pid belongs to an earlier process.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: live.path)

        XCTAssertEqual(SessionRegistry.countsByProfile(paths: paths), [:])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: paths.sessionsDir.path), [])
    }
}
