import XCTest
@testable import CSubCore

/// Project pins (Pen G16): the launcher, not csub, picks the account when a session starts, so
/// this runs the real launcher script in folders of a pinned project, one of its git worktrees
/// and an unpinned folder.
final class PinsTests: XCTestCase {
    private var home: URL!
    private var paths: CSubPaths!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("csub-pins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        paths = CSubPaths(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    /// The launcher next to a stand-in `claude` that prints the account folder it was started with.
    private func installLauncher() throws -> URL {
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try AtomicFile.writeString("#!/bin/sh\nprintf '%s\\n' \"${CLAUDE_CONFIG_DIR:-UNSET}\"\n", to: bin.appendingPathComponent("claude"), permissions: 0o755)
        return try ShimInstaller.installShim(paths: paths)
    }

    /// Runs the launcher in `folder` and returns the account folder the session got.
    private func launch(_ launcher: URL, in folder: URL, args: [String] = ["chat"]) throws -> String {
        let p = Process()
        p.executableURL = launcher
        p.arguments = args
        p.currentDirectoryURL = folder
        p.environment = ["HOME": home.path, "PATH": "\(paths.shimDir.path):\(home.path)/.local/bin:/usr/bin:/bin", "CSUB_CONFIG_DIR": paths.configDir.path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A signed-in account, as Claude Code's `.claude.json` records it.
    private func account(_ id: String, store: CSubStore) throws -> Profile {
        let profile = try store.registerProfile(rawName: id)
        try FileManager.default.createDirectory(atPath: profile.configDir, withIntermediateDirectories: true)
        let json = #"{"oauthAccount": {"accountUuid": "uuid-\#(id)", "emailAddress": "\#(id)@example.com"}}"#
        try Data(json.utf8).write(to: URL(fileURLWithPath: profile.configDir).appendingPathComponent(".claude.json"))
        return profile
    }

    private func reading(weekly: Double, fable: Double = 10, now: Date) -> ProfileUsage {
        ProfileUsage(
            fiveHour: RateWindow(usedPercentage: 10, resetsAt: now.addingTimeInterval(3600)),
            sevenDay: RateWindow(usedPercentage: weekly, resetsAt: now.addingTimeInterval(86_400)),
            scopedLimits: [ScopedRateWindow(name: "Fable", usedPercentage: fable, resetsAt: now.addingTimeInterval(86_400))],
            updatedAt: now
        )
    }

    func testLauncherUsesThePinnedAccountInTheProjectAndItsWorktrees() throws {
        let fm = FileManager.default
        let launcher = try installLauncher()

        let store = CSubStore(paths: paths)
        let work = try store.registerProfile(rawName: "work")
        let client = try store.registerProfile(rawName: "client")
        for dir in [work.configDir, client.configDir] { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }

        // A project with a git worktree elsewhere, as `git worktree add` leaves it.
        let project = home.appendingPathComponent("code/client-app", isDirectory: true)
        let worktree = home.appendingPathComponent("worktrees/client-fix", isDirectory: true)
        let other = home.appendingPathComponent("code/storefront", isDirectory: true)
        for dir in [project.appendingPathComponent(".git/worktrees/client-fix"), project.appendingPathComponent("src/deep"), worktree, other] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "gitdir: \(project.path)/.git/worktrees/client-fix\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        try ProjectPins.pin(folder: project.path, to: client, paths: paths)

        XCTAssertEqual(try launch(launcher, in: project), client.configDir)
        XCTAssertEqual(try launch(launcher, in: project.appendingPathComponent("src/deep")), client.configDir)
        XCTAssertEqual(try launch(launcher, in: worktree), client.configDir, "a worktree of the pinned project")
        XCTAssertEqual(try launch(launcher, in: other), work.configDir, "elsewhere: the selected account")

        // csub's own answer (csub pins) agrees with the launcher.
        XCTAssertEqual(ProjectPins.match(folder: worktree.path, provider: .claude, paths: paths)?.profileId, "client")
        XCTAssertNil(ProjectPins.match(folder: other.path, provider: .claude, paths: paths))

        // Sessions in a pinned project are noted as pinned: a restart does not move them.
        let notes = try fm.contentsOfDirectory(atPath: paths.sessionsDir.path)
            .compactMap { try? String(contentsOf: paths.sessionsDir.appendingPathComponent($0), encoding: .utf8) }
        XCTAssertEqual(notes.filter { $0.hasPrefix("client\npinned\n") }.count, 3)
        XCTAssertEqual(notes.filter { $0.hasPrefix("work\n\n") }.count, 1)
        // The third line is the folder the session started in (the Handoff tab reads it).
        XCTAssertTrue(notes.contains("work\n\n\(ProjectPins.canonicalFolder(other.path, paths: paths))\n"))

        // Removing the account removes its pin.
        _ = try store.removeProfile(query: "client")
        XCTAssertEqual(try launch(launcher, in: project), work.configDir)
    }

    /// When the account a project is pinned to runs out, the rules apply to the project as they do
    /// to the selected account: its new sessions use the next account in the order, the selected
    /// account stays, and the project returns once its own account has quota again.
    func testAPinnedProjectUsesTheNextAccountWhileItsOwnIsOutThenReturns() throws {
        let fm = FileManager.default
        let launcher = try installLauncher()
        let store = CSubStore(paths: paths)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let personal = try account("personal", store: store)
        let work = try account("work", store: store)
        let spare = try account("spare", store: store)
        XCTAssertEqual(try store.loadActiveProfileId(), "personal")

        let project = home.appendingPathComponent("code/client-app", isDirectory: true)
        let worktree = home.appendingPathComponent("worktrees/client-fix", isDirectory: true)
        let other = home.appendingPathComponent("code/storefront", isDirectory: true)
        for dir in [project.appendingPathComponent(".git/worktrees/client-fix"), worktree, other] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "gitdir: \(project.path)/.git/worktrees/client-fix\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try ProjectPins.pin(folder: project.path, to: work, paths: paths)
        try store.saveRules(Rules(onOut: .switchInOrder, order: ["work", "spare", "personal"]))

        // The pinned account is out; the selected one is fine.
        try store.saveUsage(UsageFile(profiles: [
            "personal": reading(weekly: 30, now: now), "work": reading(weekly: 97, now: now), "spare": reading(weekly: 20, now: now),
        ]))
        let moved = try RuleEngine.apply(store: store, now: now)
        XCTAssertEqual(moved?.kind, .switched)
        XCTAssertEqual(moved?.message, "work ran out. New sessions in client-app now use spare.")
        XCTAssertEqual(moved?.pinnedProfileId, "work")
        XCTAssertEqual(try store.loadActiveProfileId(), "personal", "the selected account is not touched")
        XCTAssertEqual(store.loadRuleState().pinRoute(for: "work").useId, "spare")
        XCTAssertNil(try RuleEngine.apply(store: store, now: now), "nothing more to do")

        XCTAssertEqual(try launch(launcher, in: project), spare.configDir)
        XCTAssertEqual(try launch(launcher, in: worktree), spare.configDir, "a worktree of the pinned project")
        XCTAssertEqual(try launch(launcher, in: other), personal.configDir, "elsewhere: the selected account")
        XCTAssertEqual(try launch(launcher, in: project, args: ["auth", "status"]), work.configDir, "signing in is about the pinned account itself")
        // The session is noted on the account it really runs on.
        let notes = try fm.contentsOfDirectory(atPath: paths.sessionsDir.path)
            .compactMap { try? String(contentsOf: paths.sessionsDir.appendingPathComponent($0), encoding: .utf8) }
        XCTAssertEqual(notes.filter { $0.hasPrefix("spare\npinned\n") }.count, 2)

        // The pinned account has quota again but is out of Fable: the project returns, and only
        // its Fable sessions go to the next account in the order.
        try store.saveUsage(UsageFile(profiles: [
            "personal": reading(weekly: 30, now: now), "work": reading(weekly: 20, fable: 98, now: now), "spare": reading(weekly: 20, now: now),
        ]))
        let back = try RuleEngine.apply(store: store, now: now)
        XCTAssertEqual(back?.kind, .switchedBack)
        XCTAssertEqual(back?.message, "work has quota again. New sessions in client-app use it again.")
        XCTAssertNil(try RuleEngine.apply(store: store, now: now))
        XCTAssertEqual(try launch(launcher, in: project), work.configDir)
        XCTAssertEqual(try launch(launcher, in: project, args: ["--model", "claude-fable-5-2", "-p", "hi"]), spare.configDir)
        XCTAssertEqual(try launch(launcher, in: other, args: ["--model", "claude-fable-5-2", "-p", "hi"]), personal.configDir, "the selected account has Fable")

        // Fable is back on the pinned account: nothing of the project is moved any more.
        try store.saveUsage(UsageFile(profiles: [
            "personal": reading(weekly: 30, now: now), "work": reading(weekly: 20, now: now), "spare": reading(weekly: 20, now: now),
        ]))
        XCTAssertEqual(try RuleEngine.apply(store: store, now: now)?.message, "work has Fable quota again. Fable sessions in client-app use it again.")
        XCTAssertEqual(try launch(launcher, in: project, args: ["--model", "claude-fable-5-2", "-p", "hi"]), work.configDir)
        XCTAssertEqual(try String(contentsOf: paths.pinRoutesFile(for: .claude), encoding: .utf8), "")
        XCTAssertTrue(store.loadRuleState().pinned.isEmpty)
    }

    /// "Ask before switching" asks about a pinned project too, once, and moves it when the user
    /// says so; the project still returns to its account on its own.
    func testAskModeAsksBeforeMovingAPinnedProject() throws {
        let fm = FileManager.default
        let launcher = try installLauncher()
        let store = CSubStore(paths: paths)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let personal = try account("personal", store: store)
        let work = try account("work", store: store)
        let project = home.appendingPathComponent("code/client-app", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try ProjectPins.pin(folder: project.path, to: work, paths: paths)

        try store.saveUsage(UsageFile(profiles: ["personal": reading(weekly: 30, now: now), "work": reading(weekly: 97, now: now)]))
        let asked = try RuleEngine.apply(store: store, now: now)
        XCTAssertEqual(asked?.kind, .ranOut)
        XCTAssertEqual(asked?.message, "work ran out. Switch new sessions in client-app to personal?")
        XCTAssertEqual(asked?.suggestedProfileId, "personal")
        XCTAssertEqual(asked?.pinnedProfileId, "work")
        XCTAssertNil(try RuleEngine.apply(store: store, now: now), "asked once")
        XCTAssertEqual(try launch(launcher, in: project), work.configDir, "not moved without the user's go")

        try store.routePinnedProjects(of: "work", to: "personal")
        XCTAssertEqual(try launch(launcher, in: project), personal.configDir)
        XCTAssertNil(try RuleEngine.apply(store: store, now: now))

        try store.saveUsage(UsageFile(profiles: ["personal": reading(weekly: 30, now: now), "work": reading(weekly: 20, now: now)]))
        XCTAssertEqual(try RuleEngine.apply(store: store, now: now)?.kind, .switchedBack)
        XCTAssertEqual(try launch(launcher, in: project), work.configDir)
    }

    /// "Quit S8" and `csub off` turn everything off at once: the launchers start the tools as if
    /// csub were not installed, whatever is selected or pinned, no rule runs and the status line
    /// is the user's own. Turning it on brings the selection and the pin back.
    func testOffStartsTheToolsWithTheirOwnDefaultsUntilItIsOnAgain() throws {
        let fm = FileManager.default
        let launcher = try installLauncher()
        let store = CSubStore(paths: paths)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let personal = try account("personal", store: store)
        let work = try account("work", store: store)
        let project = home.appendingPathComponent("code/client-app", isDirectory: true)
        let other = home.appendingPathComponent("code/storefront", isDirectory: true)
        for dir in [project, other] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try ProjectPins.pin(folder: project.path, to: work, paths: paths)
        try store.saveRules(Rules(onOut: .switchToBest))
        try store.saveUsage(UsageFile(profiles: ["personal": reading(weekly: 97, now: now), "work": reading(weekly: 20, now: now)]))
        XCTAssertEqual(try launch(launcher, in: other), personal.configDir)
        XCTAssertEqual(try launch(launcher, in: project), work.configDir)

        try store.setOff(true)
        XCTAssertEqual(try launch(launcher, in: other), "UNSET", "Claude Code's own default folder")
        XCTAssertEqual(try launch(launcher, in: project), "UNSET", "the pin is ignored too")
        XCTAssertNil(try RuleEngine.apply(store: store, now: now), "the selected account is out, but no rule runs")
        XCTAssertEqual(try store.loadActiveProfileId(), "personal")
        let payload = Data(#"{"rate_limits": {"five_hour": {"used_percentage": 50}}}"#.utf8)
        let line = StatusLineProcessor.process(stdinData: payload, explicitProfileId: "personal", explicitChainCommand: "printf mine", store: store, now: now)
        XCTAssertEqual(line.output, "mine")
        XCTAssertFalse(line.updatedUsage)
        XCTAssertEqual(StatusLineProcessor.process(stdinData: payload, explicitProfileId: "personal", store: store, now: now).output, "")

        try store.setOff(false)
        XCTAssertEqual(try launch(launcher, in: other), personal.configDir)
        XCTAssertEqual(try launch(launcher, in: project), work.configDir)
        XCTAssertEqual(try RuleEngine.apply(store: store, now: now)?.message, "personal ran out. New sessions now use work.")
    }
}
