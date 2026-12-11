import Foundation
import CSubCore

enum TerminalLauncher {
    /// `useCurrentSignIn`: an Antigravity account that is the one agy is signed in as now (`--no-login`).
    static func launchAddProfile(name: String, provider: Provider = .claude, copyMCP: Bool, useCurrentSignIn: Bool = false, paths: CSubPaths = .live()) throws {
        let normalizedId = try CSubStore.normalizeProfileId(name)
        let csubPath = resolveCsubPath(paths: paths)

        var parts = [
            shellQuote(csubPath),
            "add",
            shellQuote(normalizedId),
        ]
        switch provider {
        case .claude:
            break
        case .codex:
            parts.append("--openai")
        case .antigravity:
            parts.append("--antigravity")
            if useCurrentSignIn { parts.append("--no-login") }
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines) != normalizedId {
            parts.append("--display-name")
            parts.append(shellQuote(name.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if copyMCP {
            parts.append("--copy-mcp")
        }

        try runInTerminal(parts.joined(separator: " "))
    }

    static func launchLogin(profileId: String, email: String? = nil, paths: CSubPaths = .live()) throws {
        let csubPath = resolveCsubPath(paths: paths)
        var parts = [
            shellQuote(csubPath),
            "login",
            shellQuote(profileId),
        ]
        if let email, !email.isEmpty {
            parts.append("--email")
            parts.append(shellQuote(email))
        }
        try runInTerminal(parts.joined(separator: " "))
    }

    static func launchMCPLogin(profileId: String, servers: [String], paths: CSubPaths = .live()) throws {
        let parts = [shellQuote(resolveCsubPath(paths: paths)), "mcp", "login", shellQuote(profileId)] + servers.map(shellQuote)
        try runInTerminal(parts.joined(separator: " "))
    }

    private static func runInTerminal(_ shellCommand: String) throws {
        try TerminalApp.run(shellCommand)
    }

    /// Opens Terminal in the handoff's folder running `csub handoff open <id>`, which starts the
    /// receiving tool there.
    static func launchHandoff(_ record: HandoffRecord, paths: CSubPaths = .live()) throws {
        // csub's own overrides (a fixture home, other binaries) reach the Terminal command too.
        let env = ProcessInfo.processInfo.environment
        let overrides = ["CSUB_HOME", "CSUB_CONFIG_DIR", "CSUB_PROFILES_DIR", "CSUB_SHIM_DIR", "CSUB_REAL_CLAUDE", "CSUB_REAL_CODEX", "CSUB_REAL_AGY"]
            .compactMap { key in env[key].map { "\(key)=\(shellQuote($0)) " } }.joined()
        try runInTerminal("cd \(shellQuote(record.folder)) && \(overrides)\(shellQuote(resolveCsubPath(paths: paths))) handoff open \(shellQuote(record.id))")
    }

    static func resolveCsubPath(paths: CSubPaths) -> String {
        let candidates = [
            paths.homeDirectory.appendingPathComponent(".local/bin/csub").path,
            "/opt/homebrew/bin/csub",
            "/usr/local/bin/csub",
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/csub").path,
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return "csub"
    }

    private static func shellQuote(_ value: String) -> String {
        TerminalApp.shellQuote(value)
    }
}
