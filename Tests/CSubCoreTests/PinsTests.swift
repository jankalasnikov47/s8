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

    func testLauncherUsesThePinnedAccountInTheProjectAndItsWorktrees() throws {
        let fm = FileManager.default
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try AtomicFile.writeString("#!/bin/sh\nprintf '%s\\n' \"${CLAUDE_CONFIG_DIR:-UNSET}\"\n", to: bin.appendingPathComponent("claude"), permissions: 0o755)
        let launcher = try ShimInstaller.installShim(paths: paths)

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

        func launch(in folder: URL) throws -> String {
            let p = Process()
            p.executableURL = launcher
            p.arguments = ["chat"]
            p.currentDirectoryURL = folder
            p.environment = ["HOME": home.path, "PATH": "\(paths.shimDir.path):\(bin.path):/usr/bin:/bin", "CSUB_CONFIG_DIR": paths.configDir.path]
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        XCTAssertEqual(try launch(in: project), client.configDir)
        XCTAssertEqual(try launch(in: project.appendingPathComponent("src/deep")), client.configDir)
        XCTAssertEqual(try launch(in: worktree), client.configDir, "a worktree of the pinned project")
        XCTAssertEqual(try launch(in: other), work.configDir, "elsewhere: the selected account")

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
        XCTAssertEqual(try launch(in: project), work.configDir)
    }
}
