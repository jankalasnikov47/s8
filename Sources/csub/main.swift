import Foundation
import Darwin
import CSubCore

private let csubVersion = "0.1.0"

struct CLI {
    let paths: CSubPaths
    let store: CSubStore

    init(paths: CSubPaths = .live()) {
        self.paths = paths
        self.store = CSubStore(paths: paths)
    }

    func run(arguments: [String]) -> Int32 {
        let args = Array(arguments.dropFirst())
        guard let command = args.first else {
            return runStatus(args: [])
        }

        let rest = Array(args.dropFirst())
        switch command {
        case "add":
            return runAdd(args: rest)
        case "login", "auth":
            return runLogin(args: rest)
        case "status", "ls", "list":
            return runStatus(args: rest)
        case "best":
            return runBest(args: rest)
        case "switch", "use":
            return runSwitch(args: rest)
        case "remove", "rm":
            return runRemove(args: rest)
        case "statusline":
            return runStatusLine(args: rest)
        case "shim":
            return runShim(args: rest)
        case "setup", "connect":
            return runSetup(args: rest)
        case "on", "off":
            return runOnOff(off: command == "off")
        case "rules":
            return runRules(args: rest)
        case "pin":
            return runPin(args: rest)
        case "unpin":
            return runUnpin(args: rest)
        case "pins":
            return runPins(args: rest)
        case "history":
            return runHistory(args: rest)
        case "handoff":
            return runHandoff(args: rest)
        case "agents":
            return runAgents(args: rest)
        case "refresh":
            return runRefresh(args: rest)
        case "skills":
            return runSkills(args: rest)
        case "mcp":
            return runMCP(args: rest)
        case "doctor":
            return runDoctor(args: rest)
        case "resolve-dir":
            return runResolveDir(args: rest)
        case "open-private":
            return runOpenPrivate(args: rest)
        case "--version", "-v", "version":
            print("csub \(csubVersion)")
            return 0
        case "--help", "-h", "help":
            printHelp()
            return 0
        default:
            printError("Unknown command '\(command)'. Run 'csub --help' for usage.")
            return 1
        }
    }

    // MARK: - add

    private func runAdd(args: [String]) -> Int32 {
        var name: String?
        var displayName: String?
        var customDir: String?
        var email: String?
        var copyMCP = false
        var noLogin = false
        var noIncognito = false
        var setActive = false
        var provider = Provider.claude

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--chatgpt", "--openai", "--codex":
                provider = .codex
            case "--antigravity", "--agy", "--google":
                provider = .antigravity
            case "--display-name", "--label":
                i += 1
                guard i < args.count else {
                    printError("Missing value for \(arg)")
                    return 1
                }
                displayName = args[i]
            case "--dir":
                i += 1
                guard i < args.count else {
                    printError("Missing value for --dir")
                    return 1
                }
                customDir = args[i]
            case "--email":
                i += 1
                guard i < args.count else {
                    printError("Missing value for --email")
                    return 1
                }
                email = args[i]
            case "--copy-mcp":
                copyMCP = true
            case "--no-login":
                noLogin = true
            case "--no-incognito":
                noIncognito = true
            case "--set-active":
                setActive = true
            case "--help", "-h":
                print("""
                Usage: csub add <name> [options]

                Creates a Claude Code profile directory (~/.claude-profiles/<id>) that shares
                sessions, skills, plugins and settings with ~/.claude but keeps its own login,
                wires official statusLine tracking, optionally copies non-auth MCP
                server configs from ~/.claude.json, and opens your browser via
                official `claude auth login --claudeai`.

                With --chatgpt: a ChatGPT account for Codex instead (~/.codex-profiles/<id>,
                shares settings, skills, plugins and MCP servers with ~/.codex, keeps its own
                login and sessions), signed in with the official `codex login` (ChatGPT).

                With --antigravity: a Google account for the Antigravity CLI (agy). agy keeps
                one sign-in for the whole Mac, so there is no folder: csub signs agy out and in
                again with the official `agy logout` and `agy login`, and you pick the Google
                account in the browser. With --no-login, the account agy is signed in as now.

                Options:
                  --chatgpt               ChatGPT account for Codex; also --openai, --codex
                  --antigravity           Google account for agy; also --agy, --google
                  --display-name <label>  Human-friendly display name
                  --dir <path>            Use an existing config directory (e.g. ~/.claude)
                  --email <email>         Pre-fill email address on the Anthropic login page;
                                          with --antigravity, the Google account to sign in as
                  --copy-mcp              Copy non-auth MCP server definitions from ~/.claude.json
                  --no-login              Register and configure without launching login
                  --set-active            Immediately switch active profile to this one
                """)
                return 0
            default:
                if arg.hasPrefix("-") {
                    printError("Unknown option '\(arg)' for 'csub add'")
                    return 1
                }
                if name == nil {
                    name = arg
                } else {
                    printError("Unexpected argument '\(arg)'")
                    return 1
                }
            }
            i += 1
        }

        guard let rawName = name else {
            printError("Usage: csub add <name> [--chatgpt | --antigravity] [--display-name <label>] [--dir <path>] [--email <email>] [--copy-mcp] [--no-login] [--set-active]")
            return 1
        }

        if provider == .codex {
            return addCodexAccount(rawName: rawName, displayName: displayName, customDir: customDir, noLogin: noLogin, setActive: setActive)
        }
        if provider == .antigravity {
            if customDir != nil || copyMCP || setActive {
                printError("--dir, --copy-mcp and --set-active do not apply to Antigravity accounts: agy has one folder and one sign-in for the Mac.")
                return 1
            }
            return addAntigravityAccount(rawName: rawName, displayName: displayName, email: email, noLogin: noLogin)
        }

        do {
            let profile = try store.registerProfile(
                rawName: rawName,
                displayName: displayName,
                customConfigDir: customDir,
                chainedStatusLineCommand: nil,
                setActiveIfFirst: true,
                forceSetActive: setActive
            )

            let profileURL = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let csubExec = preferredCsubExecutablePath()
            // Link first: the status line then lands in the settings.json all accounts share.
            let linkReport = try Integration.linkSharedItems(profileConfigDir: profileURL, paths: paths)
            let wireResult = try ClaudeSettingsManager.wireStatusLine(
                profileId: profile.id,
                profileConfigDir: profileURL,
                csubExecutablePath: csubExec
            )

            if let chained = wireResult.previousChainedCommand {
                try store.updateChainedStatusLine(profileId: profile.id, command: chained)
            }

            print("Added profile '\(profile.name)' (id: \(profile.id))")
            print("  Config dir : \(profile.configDir)")
            print("  statusLine : \(wireResult.commandWritten)")
            if let chained = wireResult.previousChainedCommand {
                print("  Chained    : \(chained)")
            }
            if !linkReport.linked.isEmpty {
                print("  Shared     : sessions, skills, plugins and settings with ~/.claude")
            }
            if !linkReport.kept.isEmpty {
                print("  Not shared : \(linkReport.kept.joined(separator: ", ")) (this folder has its own)")
            }

            if copyMCP {
                let isDefaultClaude = CSubPaths.canonicalPath(profile.configDir, home: paths.homeDirectory)
                    == CSubPaths.canonicalPath(paths.defaultClaudeDir.path, home: paths.homeDirectory)
                if isDefaultClaude {
                    print("  MCP copy   : skipped (profile uses default ~/.claude + ~/.claude.json)")
                } else {
                    let mcpResult = try ClaudeSettingsManager.copyNonAuthMCPServers(
                        from: paths.defaultClaudeJson,
                        toProfileConfigDir: profileURL
                    )
                    if mcpResult.copiedServerNames.isEmpty {
                        print("  MCP copy   : no new MCP servers to copy")
                    } else {
                        print("  MCP copy   : copied \(mcpResult.copiedServerNames.joined(separator: ", ")) (non-auth definitions only)")
                        if !mcpResult.strippedAuthFieldsFrom.isEmpty {
                            print("               stripped auth/env/header fields from: \(mcpResult.strippedAuthFieldsFrom.joined(separator: ", "))")
                        }
                        print("               authenticate each MCP once inside this profile; switching will keep auth intact.")
                    }
                }
            }

            if noLogin {
                print("Skipped login (--no-login). Sign in anytime with:")
                print("  csub login \(profile.id)")
                return 0
            }

            return execOfficialLogin(profile: profile, email: email, useIncognito: !noIncognito)
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - login

    private func runLogin(args: [String]) -> Int32 {
        var targetName: String?
        var email: String?
        var noIncognito = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--email":
                i += 1
                guard i < args.count else {
                    printError("Missing value for --email")
                    return 1
                }
                email = args[i]
            case "--no-incognito":
                noIncognito = true
            case "--help", "-h":
                print("Usage: csub login <name> [--email <email>] [--no-incognito]")
                return 0
            default:
                if arg.hasPrefix("-") {
                    printError("Unknown option '\(arg)' for 'csub login'")
                    return 1
                }
                if targetName == nil {
                    targetName = arg
                } else {
                    printError("Unexpected argument '\(arg)'")
                    return 1
                }
            }
            i += 1
        }

        do {
            let targetProfile: Profile
            if let targetName {
                guard let found = try store.profile(matching: targetName) else {
                    throw CSubError.profileNotFound(targetName)
                }
                targetProfile = found
            } else if let activeId = try store.loadActiveProfileId(),
                      let found = try store.profile(matching: activeId) {
                targetProfile = found
            } else {
                printError("Usage: csub login <name> [--email <email>] [--no-incognito]")
                return 1
            }

            if targetProfile.provider == .codex {
                return runCodexLogin(profile: targetProfile, useIncognito: !noIncognito)
            }
            if targetProfile.provider == .antigravity {
                return signInAntigravity(profile: targetProfile, email: email)
            }
            return execOfficialLogin(profile: targetProfile, email: email, useIncognito: !noIncognito)
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - OpenAI (Codex) accounts

    private func addCodexAccount(rawName: String, displayName: String?, customDir: String?, noLogin: Bool, setActive: Bool) -> Int32 {
        do {
            // Ids are unique across Claude and OpenAI; "work" can be both, as "work" and "work-openai".
            let id = try CSubStore.normalizeProfileId(rawName)
            let taken = try store.profile(matching: id).map { $0.id == id } ?? false
            let profile = try store.registerProfile(
                rawName: taken ? "\(id)-openai" : rawName,
                displayName: displayName ?? (taken ? rawName : nil),
                customConfigDir: customDir,
                provider: .codex,
                setActiveIfFirst: true,
                forceSetActive: setActive
            )
            let dir = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let report = try Integration.linkSharedItems(profileConfigDir: dir, provider: .codex, paths: paths)
            try ShimInstaller.installCodexShim(paths: paths)

            print("Added ChatGPT account '\(profile.name)' (id: \(profile.id))")
            print("  CODEX_HOME : \(profile.configDir)")
            if !report.linked.isEmpty {
                print("  Shared     : settings, skills, plugins and MCP servers with ~/.codex")
            }
            if !report.kept.isEmpty {
                print("  Not shared : \(report.kept.joined(separator: ", ")) (this folder has its own)")
            }
            if noLogin {
                print("Skipped login (--no-login). Sign in anytime with:")
                print("  csub login \(profile.id)")
                return 0
            }
            return runCodexLogin(profile: profile, useIncognito: true)
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    /// Runs the official `codex login` (ChatGPT) with the account's `CODEX_HOME`, then asks the
    /// official app server who it signed in as.
    private func runCodexLogin(profile: Profile, useIncognito: Bool) -> Int32 {
        guard let realCodex = ShimInstaller.findRealCodexBinary(paths: paths) else {
            printError(CSubError.realCodexNotFound.localizedDescription)
            return 1
        }
        // Always explicit, also for ~/.codex, so a CSUB_HOME fixture can never sign in the real one.
        var environment = ProcessInfo.processInfo.environment
        try? FileManager.default.createDirectory(atPath: profile.configDir, withIntermediateDirectories: true)
        environment["CODEX_HOME"] = profile.configDir
        // A private window, so a browser already signed in to another ChatGPT account is not reused.
        if useIncognito,
           PrivateBrowser.resolvePrivateTarget() != nil,
           let helper = try? PrivateBrowser.ensureHelperScript(paths: paths, csubExecutablePath: preferredCsubExecutablePath()) {
            environment["BROWSER"] = helper.path
        }

        print("\nOpening the official Codex sign-in for '\(profile.name)'. Sign in with the ChatGPT account of this subscription.")
        print("If the browser is already signed in to another ChatGPT account, sign out there first.")
        print("CODEX_HOME: \(profile.configDir)\n")
        fflush(stdout)

        guard let status = runInTerminal(realCodex, ["login"], environment: environment) else {
            printError("Failed to start '\(realCodex) login'.")
            return 1
        }
        guard status == 0 else {
            printError("codex login did not finish (exit \(status)). Try again with: csub login \(profile.id)")
            return 1
        }
        if let info = CodexAccounts.refresh(profile: profile, paths: paths, codexBinary: realCodex) {
            let plan = info.plan.map { " (\(CodexAccounts.planName($0)))" } ?? ""
            print("\nSigned in as \(info.email ?? "a ChatGPT account")\(plan).")
        }
        let duplicates = ((try? store.status(provider: .codex))?.snapshots ?? [])
            .filter { $0.profile.id != profile.id && $0.accountEmail != nil }
        if let email = CodexAccounts.inspect(profile: profile, paths: paths).email,
           let other = duplicates.first(where: { $0.accountEmail?.lowercased() == email.lowercased() }) {
            print("warning: \(other.profile.name) is signed in to the same ChatGPT account. Sign one of them in again with another account.")
        }
        return 0
    }

    /// Asks the official app server for the e-mail and plan of OpenAI accounts signed in since the last check.
    private func refreshCodexAccounts() {
        guard let realCodex = ShimInstaller.findRealCodexBinary(paths: paths) else { return }
        for profile in ((try? store.loadProfiles().profiles) ?? []) where profile.provider == .codex {
            if CodexAccounts.inspect(profile: profile, paths: paths).needsRefresh {
                CodexAccounts.refresh(profile: profile, paths: paths, codexBinary: realCodex)
            }
        }
    }

    // MARK: - Antigravity (agy) accounts

    /// An Antigravity account is a Google account agy can be signed in as: no folder of its own.
    private func addAntigravityAccount(rawName: String, displayName: String?, email: String?, noLogin: Bool) -> Int32 {
        do {
            // Without agy there is nothing to sign in or read: add nothing.
            guard let agy = AntigravityCLI.findBinary(paths: paths) else {
                printError(CSubError.realAgyNotFound.localizedDescription)
                return 1
            }
            // Taking the current sign-in: check it first, so a refusal adds nothing.
            var current: AntigravitySignIn?
            if noLogin {
                current = AntigravityCLI.signIn(binary: agy, paths: paths)
                let profiles = try store.loadProfiles().profiles
                if let signedIn = current?.email, current?.isSignedIn == true,
                   let owner = AntigravityAccounts.load(paths: paths).profileId(forEmail: signedIn, among: profiles) {
                    printError("agy is signed in as \(signedIn), which is the account '\(owner)' already. To add another account, leave out --no-login and sign in with it.")
                    return 1
                }
            }
            // Ids are unique across tools; "work" can be both, as "work" and "work-agy".
            let id = try CSubStore.normalizeProfileId(rawName)
            let taken = try store.profile(matching: id).map { $0.id == id } ?? false
            let profile = try store.registerProfile(
                rawName: taken ? "\(id)-agy" : rawName,
                displayName: displayName ?? (taken ? rawName : nil),
                provider: .antigravity,
                setActiveIfFirst: false
            )
            print("Added Antigravity account '\(profile.name)' (id: \(profile.id))")
            fflush(stdout)
            guard noLogin else {
                let status = signInAntigravity(profile: profile, email: email)
                if status != 0, AntigravityAccounts.load(paths: paths).accounts[profile.id] == nil {
                    // As with Claude and ChatGPT accounts, it stays listed, not signed in.
                    print("'\(profile.name)' stays in the list, not signed in. Sign it in with: csub login \(profile.id) (or remove it: csub remove \(profile.id))")
                }
                return status
            }
            guard let current, current.isSignedIn, let signedIn = current.email else {
                print("agy is not signed in. Sign it in as this account with: csub login \(profile.id)")
                return 0
            }
            if let email, email.lowercased() != signedIn.lowercased() {
                print("agy is signed in as \(signedIn), not \(email). Sign it in as \(email) with: csub login \(profile.id) --email \(email)")
                return 0
            }
            try AntigravitySync.assign(email: signedIn, plan: current.plan, to: profile.id, store: store)
            let outcome = agyRefresh(readUsage: true)
            print("  Google     : \(signedIn)\(current.plan.map { " (\($0))" } ?? "")")
            printAntigravityUsage(outcome)
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    /// Signs agy in as `profile` with the official commands: `agy logout`, then `agy login`, where
    /// the Google account is picked in the browser. agy has one sign-in for the Mac, so every agy
    /// session uses the new account afterwards. Then asks agy who it signed in as.
    private func signInAntigravity(profile: Profile, email: String?) -> Int32 {
        guard let agy = AntigravityCLI.findBinary(paths: paths) else {
            printError(CSubError.realAgyNotFound.localizedDescription)
            return 1
        }
        let known = AntigravityAccounts.load(paths: paths)
        let expected = email ?? known.accounts[profile.id]?.email
        let before = AntigravityCLI.signIn(binary: agy, paths: paths)
        if let before, before.isSignedIn, let current = before.email, let expected, current.lowercased() == expected.lowercased() {
            // A Google account belongs to one account: never taken from another one quietly.
            let profiles = (try? store.loadProfiles().profiles) ?? []
            if let owner = known.profileId(forEmail: current, among: profiles), owner != profile.id {
                _ = agyRefresh(readUsage: false)
                printError("\(current) is the account '\(owner)' already, and agy is signed in as it. To use it, use \(owner); to add \(profile.name), sign it in with another Google account: csub login \(profile.id)")
                return 1
            }
            try? AntigravitySync.assign(email: current, plan: before.plan, to: profile.id, store: store)
            let outcome = agyRefresh(readUsage: true)
            print("agy is signed in as \(current) already: \(profile.name) is the account in use.")
            printAntigravityUsage(outcome)
            return 0
        }

        let running = AntigravityCLI.runningCount()
        print("")
        if let current = before?.email, before?.isSignedIn == true {
            print("agy keeps one sign-in for the whole Mac. Using '\(profile.name)' signs it out of \(current), then in again in your browser.")
        } else {
            print("Signing agy in as '\(profile.name)' in your browser.")
        }
        print(expected.map { "Pick \($0) there." } ?? "Pick the Google account of this subscription there.")
        if running > 0 {
            print("\(running) agy process\(running == 1 ? " is" : "es are") running (sessions, editors or remote control). They use the new sign-in too.")
            if isatty(STDIN_FILENO) != 0 {
                print("Press Return to go on, or Ctrl-C to stop.", terminator: " ")
                fflush(stdout)
                guard readLine() != nil else { return 1 }
            }
        }
        print("")
        fflush(stdout)

        let environment = ProcessInfo.processInfo.environment
        if before?.isSignedIn == true {
            let status = runInTerminal(agy, ["logout"], environment: environment)
            guard status == 0 else {
                _ = agyRefresh(readUsage: false)
                printError("agy logout did not finish\(status.map { " (exit \($0))" } ?? ""), so csub did not sign in again. Check with: agy login --status")
                return 1
            }
        }
        guard let status = runInTerminal(agy, ["login"], environment: environment) else {
            printError("Failed to start '\(agy) login'.")
            return 1
        }
        guard status == 0 else {
            _ = agyRefresh(readUsage: false)
            printError("agy login did not finish (exit \(status)), so agy is signed out. Sign in again with: csub login \(profile.id)")
            return 1
        }
        guard let after = AntigravityCLI.signIn(binary: agy, paths: paths), after.isSignedIn, let signedIn = after.email else {
            printError("agy login finished, but agy does not say who is signed in. Check with: agy login --status")
            return 1
        }

        let profiles = ((try? store.loadProfiles().profiles) ?? [])
        let owner = AntigravityAccounts.load(paths: paths).profileId(forEmail: signedIn, among: profiles)
        if let expected, signedIn.lowercased() != expected.lowercased() {
            // Another Google account was picked: whichever account that is, it is in use now.
            _ = agyRefresh(readUsage: true)
            print("")
            print("warning: agy is signed in as \(signedIn), not \(expected)" + (owner.map { " (that is the account '\($0)')" } ?? "") + ".")
            print("To use \(profile.name), run csub login \(profile.id) and pick \(expected) in the browser.")
            return 1
        }
        if let owner, owner != profile.id {
            _ = agyRefresh(readUsage: true)
            print("")
            print("warning: \(signedIn) is the account '\(owner)' already, so agy now uses \(owner).")
            print("To add \(profile.name), run csub login \(profile.id) and pick another Google account in the browser.")
            return 1
        }
        do {
            try AntigravitySync.assign(email: signedIn, plan: after.plan, to: profile.id, store: store)
        } catch {
            printError(error.localizedDescription)
            return 1
        }
        let outcome = agyRefresh(readUsage: true)
        print("")
        print("agy is signed in as \(signedIn)\(after.plan.map { " (\($0))" } ?? ""): \(profile.name) is the account in use.")
        printAntigravityUsage(outcome)
        return 0
    }

    /// Takes in who agy is signed in as and, with `readUsage`, that account's quota. Nil without agy.
    @discardableResult
    private func agyRefresh(readUsage: Bool) -> AntigravitySync.Outcome? {
        guard let agy = AntigravityCLI.findBinary(paths: paths) else { return nil }
        return AntigravitySync.refresh(store: store, binary: agy, readUsage: readUsage)
    }

    /// Before `csub status` and the like: who agy is signed in as, and its quota when the last
    /// reading is older than two minutes (`agy usage` takes about a second).
    private func syncAntigravityIfNeeded(now: Date = Date()) {
        guard let profiles = try? store.loadProfiles().profiles, profiles.contains(where: { $0.provider == .antigravity }),
              let agy = AntigravityCLI.findBinary(paths: paths) else { return }
        let active = try? store.loadActiveProfileId(provider: .antigravity)
        let last = active.flatMap { (try? store.loadUsage())?.profiles[$0]?.updatedAt }
        let stale = last.map { now.timeIntervalSince($0) > 120 } ?? true
        AntigravitySync.refresh(store: store, binary: agy, readUsage: stale, now: now)
    }

    private func printAntigravityUsage(_ outcome: AntigravitySync.Outcome?) {
        switch outcome?.usage {
        case .reading?:
            guard let id = outcome?.activeProfileId,
                  let snap = try? store.status(provider: .antigravity).snapshots.first(where: { $0.profile.id == id }) else { return }
            var parts: [String] = []
            let group = snap.windowsLabel.map { "\($0) " } ?? ""
            if snap.fiveHour.isKnown { parts.append("\(group)5-hour \(CSubFormatting.formatPercent(snap.fiveHour.remainingPercentage)) left") }
            if snap.sevenDay.isKnown { parts.append("\(group)weekly \(CSubFormatting.formatPercent(snap.sevenDay.remainingPercentage)) left") }
            for scoped in snap.scopedLimits { parts.append("\(scoped.name) \(CSubFormatting.formatPercent(scoped.window.remainingPercentage)) left") }
            if !parts.isEmpty { print("  Quota      : \(parts.joined(separator: ", "))") }
        case .noQuota(let message)?:
            print("  Quota      : \(message)")
        case .failed(let message)?:
            print("  Quota      : not read (\(message))")
        case nil:
            break
        }
    }

    private func execOfficialLogin(profile: Profile, email: String?, useIncognito: Bool) -> Int32 {
        guard let realClaude = ShimInstaller.findRealClaudeBinary(paths: paths) else {
            printError(CSubError.realClaudeNotFound.localizedDescription)
            return 1
        }

        // Open OAuth in a fresh private/incognito browser window by default so an existing
        // claude.ai browser cookie session is not accidentally reused for another subscription.
        var launchedIncognitoTarget: String?
        if useIncognito {
            if let target = PrivateBrowser.resolvePrivateTarget(),
               let helper = try? PrivateBrowser.ensureHelperScript(paths: paths, csubExecutablePath: preferredCsubExecutablePath()) {
                setenv("BROWSER", helper.path, 1)
                launchedIncognitoTarget = target.appName
            }
        }

        print("\nOpening \(launchedIncognitoTarget.map { "\($0) Incognito" } ?? "browser") for official Claude sign-in ('\(profile.name)')...")
        if launchedIncognitoTarget != nil {
            print("Tip: if an Incognito window is already signed into another Claude account, close it first.")
        }
        print("Config dir: \(profile.configDir)\n")
        fflush(stdout)

        if isDefaultClaudeDir(profile.configDir) {
            unsetenv("CLAUDE_CONFIG_DIR")
        } else {
            setenv("CLAUDE_CONFIG_DIR", profile.configDir, 1)
        }

        var argvStrings = [realClaude, "auth", "login", "--claudeai"]
        if let email, !email.isEmpty {
            argvStrings.append("--email")
            argvStrings.append(email)
        }

        var cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }

        execv(realClaude, &cArgs)
        // execv only returns on failure
        printError("Failed to exec '\(realClaude)': \(String(cString: strerror(errno)))")
        return 1
    }

    private func runOpenPrivate(args: [String]) -> Int32 {
        guard let url = args.first, !url.isEmpty else {
            return 1
        }
        do {
            _ = try PrivateBrowser.openInPrivateWindow(url)
            return 0
        } catch {
            printError("Failed to open private browser window: \(error.localizedDescription)")
            return 1
        }
    }

    // MARK: - status

    private struct StatusJSONOutput: Codable {
        let activeProfileId: String?
        let fableProfileId: String?
        let recommendedProfileId: String?
        let recommendedReason: String
        let thresholdPercent: Double
        let nextResetProfileId: String?
        let nextResetAt: Date?
        let generatedAt: Date
        /// False when a switch would not reach new sessions; `switchingProblems` says why.
        let switchingConnected: Bool
        let switchingProblems: [String]
        /// Claude accounts (as before OpenAI support).
        let profiles: [ProfileStatusJSON]
        /// OpenAI (Codex) accounts, when any are registered.
        let openai: ProviderStatusJSON?
        /// Antigravity (agy) accounts, when any are registered.
        let antigravity: AntigravityStatusJSON?
    }

    /// agy keeps one sign-in for the Mac: the active account is the one it is signed in as, and
    /// using another signs agy in again in the browser (`csub switch <name>` in a terminal).
    private struct AntigravityStatusJSON: Codable {
        let activeProfileId: String?
        /// Who agy is signed in as, also when that is none of these accounts; nil when signed out.
        let signedInEmail: String?
        let signedInDetail: String?
        let switching: String
        let profiles: [ProfileStatusJSON]
    }

    private struct ProviderStatusJSON: Codable {
        let activeProfileId: String?
        let recommendedProfileId: String?
        let recommendedReason: String
        let switchingConnected: Bool
        let switchingProblems: [String]
        let profiles: [ProfileStatusJSON]
    }

    private struct ProfileStatusJSON: Codable {
        let id: String
        let name: String
        let configDir: String
        let isActive: Bool
        let isRecommended: Bool
        let isAvailable: Bool
        let isFableAvailable: Bool
        let isFableRoute: Bool
        let isSignedIn: Bool
        let accountEmail: String?
        let plan: String?
        let remainingHeadroomPercent: Double
        let fiveHour: WindowJSON
        let sevenDay: WindowJSON
        /// The model group the 5-hour and weekly windows are counted for (Antigravity: "Gemini …").
        let windowsLabel: String?
        let scopedLimits: [ScopedWindowJSON]
        let lastUpdatedAt: Date?
        /// Claude sessions running on this account right now; they keep it until restarted.
        let runningSessions: Int
        /// "At this pace you hit the weekly cap on Thursday around 13:00, …", when the week says.
        let pace: String?
        /// Claude Code's own limit resets (`/limit-reset`), from what it keeps on disk.
        let limitResets: LimitResetsJSON?
    }

    private struct LimitResetsJSON: Codable {
        /// Nil when Claude Code saved no count (it asks Anthropic for it only inside /limit-reset).
        let resetsLeft: Int?
        let useBy: Date?
        let keptOffered: Bool
        let fiveHourOffered: Bool
        let summary: String
    }

    private struct ScopedWindowJSON: Codable {
        let name: String
        let window: WindowJSON
        /// Set for a window that is not weekly (an Antigravity model group's 5-hour limit: 300).
        let windowMinutes: Int?
    }

    private struct WindowJSON: Codable {
        let usedPercentage: Double
        let remainingPercentage: Double
        let resetsAt: Date?
        let resetsIn: String
        let isExpired: Bool
        let isKnown: Bool
    }

    private func runStatus(args: [String]) -> Int32 {
        var jsonMode = false
        var threshold = store.loadRules().thresholdPercent

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                jsonMode = true
            case "--threshold":
                i += 1
                guard i < args.count, let val = Double(args[i]), val > 0, val <= 100 else {
                    printError("Invalid --threshold value (expected 1..100)")
                    return 1
                }
                threshold = val
            case "--help", "-h":
                print("Usage: csub status [--json] [--threshold <pct>]")
                return 0
            default:
                printError("Unknown option '\(arg)' for 'csub status'")
                return 1
            }
            i += 1
        }

        do {
            let now = Date()
            refreshCodexAccounts()
            syncAntigravityIfNeeded(now: now)
            // Claude Code, not .claude.json, knows whether a login still works.
            let signedOut = ClaudeLogin.signedOut(try store.loadProfiles().profiles, paths: paths)
            let (activeId, snapshots, selection) = try store.status(now: now, thresholdPercent: threshold, signedOut: signedOut)
            let rawFableId = try store.loadFableProfileId()
            let fableProfileId: String? = (rawFableId != nil && rawFableId != activeId && snapshots.contains { $0.profile.id == rawFableId }) ? rawFableId : nil
            let codex = try store.status(provider: .codex, now: now, thresholdPercent: threshold)
            let antigravity = try store.status(provider: .antigravity, now: now, thresholdPercent: threshold)
            let agyState = AntigravityAccounts.load(paths: paths)
            let integration = Integration.status(paths: paths, profiles: (try store.loadProfiles()).profiles)
            let running = SessionRegistry.countsByProfile(paths: paths)

            func json(_ snap: ProfileSnapshot) -> ProfileStatusJSON {
                func window(_ w: EffectiveWindow) -> WindowJSON {
                    WindowJSON(
                        usedPercentage: w.usedPercentage,
                        remainingPercentage: w.remainingPercentage,
                        resetsAt: w.resetsAt,
                        resetsIn: CSubFormatting.formatCountdown(until: w.resetsAt, now: now),
                        isExpired: w.isExpired,
                        isKnown: w.isKnown
                    )
                }
                return ProfileStatusJSON(
                    id: snap.profile.id,
                    name: snap.profile.name,
                    configDir: snap.profile.configDir,
                    isActive: snap.isActive,
                    isRecommended: snap.isRecommended,
                    isAvailable: snap.isAvailable,
                    isFableAvailable: snap.isFableAvailable,
                    isFableRoute: snap.profile.provider == .claude && snap.profile.id == fableProfileId,
                    isSignedIn: snap.isSignedIn,
                    accountEmail: snap.accountEmail,
                    plan: snap.plan,
                    remainingHeadroomPercent: snap.remainingHeadroom,
                    fiveHour: window(snap.fiveHour),
                    sevenDay: window(snap.sevenDay),
                    windowsLabel: snap.windowsLabel,
                    scopedLimits: snap.scopedLimits.map { ScopedWindowJSON(name: $0.name, window: window($0.window), windowMinutes: $0.windowMinutes) },
                    lastUpdatedAt: snap.lastUpdatedAt,
                    runningSessions: running[snap.profile.id] ?? 0,
                    pace: UsagePace.forecast(for: snap, now: now).map { UsagePace.sentence($0, now: now) },
                    limitResets: snap.limitResets.map {
                        let text = $0.summary()
                        return LimitResetsJSON(resetsLeft: $0.resetsLeft, useBy: $0.soonestEnd, keptOffered: $0.keptOffered,
                                               fiveHourOffered: $0.fiveHourOffered, summary: "\(text.value) · \(text.detail)")
                    }
                )
            }

            if jsonMode {
                let payload = StatusJSONOutput(
                    activeProfileId: activeId,
                    fableProfileId: fableProfileId,
                    recommendedProfileId: selection.selectedProfileId,
                    recommendedReason: selection.reason,
                    thresholdPercent: threshold,
                    nextResetProfileId: selection.nextResetProfileId,
                    nextResetAt: selection.nextResetAt,
                    generatedAt: now,
                    switchingConnected: integration.isConnected(for: .claude) && !store.isOff,
                    switchingProblems: offProblem + integration.problems(for: .claude),
                    profiles: snapshots.map(json),
                    openai: codex.snapshots.isEmpty ? nil : ProviderStatusJSON(
                        activeProfileId: codex.activeProfileId,
                        recommendedProfileId: codex.selection.selectedProfileId,
                        recommendedReason: codex.selection.reason,
                        switchingConnected: integration.isConnected(for: .codex) && !store.isOff,
                        switchingProblems: offProblem + integration.problems(for: .codex),
                        profiles: codex.snapshots.map(json)
                    ),
                    antigravity: antigravity.snapshots.isEmpty ? nil : AntigravityStatusJSON(
                        activeProfileId: antigravity.activeProfileId,
                        signedInEmail: agyState.signedInEmail,
                        signedInDetail: agyState.signedInDetail,
                        switching: "agy keeps one sign-in for the Mac: csub switch <name> signs it out and in again in the browser, for every agy session. Never automatic.",
                        profiles: antigravity.snapshots.map(json)
                    )
                )
                try printJSON(payload)
                return 0
            }

            if snapshots.isEmpty && codex.snapshots.isEmpty && antigravity.snapshots.isEmpty {
                print("No subscriptions configured yet.")
                print("Add a Claude account with: csub add <name>")
                print("Add a ChatGPT (Codex) account with: csub add <name> --chatgpt")
                print("Add a Google account for Antigravity (agy) with: csub add <name> --antigravity")
                return 0
            }

            func printRow(_ snap: ProfileSnapshot, fableRouteId: String?, showsWindows: Bool = true) {
                    let activeMark = snap.isActive ? "*" : " "
                    var tags: [String] = []
                    if snap.isActive { tags.append(snap.profile.provider.keepsAccountsInFolders ? "active" : "signed in") }
                    if fableRouteId == snap.profile.id && !snap.isActive { tags.append("fable") }
                    if !snap.isSignedIn { tags.append("not signed in") }
                    if snap.isRecommended { tags.append("best") }
                    if !snap.isAvailable {
                        tags.append("capped")
                    } else if snap.isFableOnlyOut {
                        tags.append("fable out")
                    }
                    if let plan = snap.plan { tags.append(plan) }
                    let tagText = tags.isEmpty ? "" : "  [\(tags.joined(separator: ", "))]"

                    let fivePct = CSubFormatting.formatPercent(snap.fiveHour.usedPercentage).leftPadded(to: 4)
                    let fiveReset = CSubFormatting.formatCountdown(until: snap.fiveHour.resetsAt, now: now).rightPadded(to: 7)
                    let sevenPct = CSubFormatting.formatPercent(snap.sevenDay.usedPercentage).leftPadded(to: 4)
                    let sevenReset = CSubFormatting.formatCountdown(until: snap.sevenDay.resetsAt, now: now).rightPadded(to: 7)
                    let age = CSubFormatting.formatAge(since: snap.lastUpdatedAt, now: now)

                    let title = snap.profile.name == snap.profile.id
                        ? snap.profile.id
                        : "\(snap.profile.name) (\(snap.profile.id))"
                    let email = snap.accountEmail.map { "  \($0)" } ?? ""
                    print("\(activeMark) \(title)\(email)\(tagText)")
                    guard showsWindows else { return }
                    if let label = snap.windowsLabel {
                        print("    \(label):")
                    }
                    // A window never reported is unknown, not 0 % used; a plan with weekly limits
                    // only has no 5-hour limit at all.
                    let five = snap.fiveHour.isKnown
                        ? "5h \(CSubFormatting.progressBar(usedPercentage: snap.fiveHour.usedPercentage)) \(fivePct)  resets \(fiveReset)"
                        : (snap.hasNoFiveHourLimit ? "5h no limit" : "5h no reading yet").rightPadded(to: 35)
                    // A complete reading without a weekly window (Antigravity's Ultra plan) has none.
                    let seven = snap.sevenDay.isKnown
                        ? "7d \(CSubFormatting.progressBar(usedPercentage: snap.sevenDay.usedPercentage)) \(sevenPct)  resets \(sevenReset)"
                        : (snap.isConfirmed && snap.fiveHour.isKnown && !snap.profile.provider.keepsAccountsInFolders ? "7d no limit" : "7d no reading yet").rightPadded(to: 35)
                    print("    \(five)   \(seven)   (\(age))")
                    for scoped in snap.scopedLimits {
                        let sPct = CSubFormatting.formatPercent(scoped.window.usedPercentage).leftPadded(to: 4)
                        let sReset = CSubFormatting.formatCountdown(until: scoped.window.resetsAt, now: now).rightPadded(to: 7)
                        print("    \(scoped.name) \(CSubFormatting.progressBar(usedPercentage: scoped.window.usedPercentage)) \(sPct)  resets \(sReset)")
                    }
                    if let pace = UsagePace.forecast(for: snap, now: now) {
                        print("    \(UsagePace.sentence(pace, now: now))")
                    }
                    if let resets = snap.limitResets {
                        let text = resets.summary()
                        print("    Limit resets: \(text.value) · \(text.detail)")
                    }
            }

            func section(_ title: String, _ snapshots: [ProfileSnapshot], _ selection: SelectionResult, newSessions: String, fableRouteId: String? = nil) {
                print("\(title) (cap threshold: \(CSubFormatting.formatPercent(threshold)))")
                print(String(repeating: "─", count: 78))
                for snap in snapshots {
                    printRow(snap, fableRouteId: fableRouteId)
                }

                print(String(repeating: "─", count: 78))
                if let bestId = selection.selectedProfileId, let bestName = selection.selectedProfileName {
                    let label = bestName == bestId ? bestId : "\(bestName) (\(bestId))"
                    print("Recommended: \(label) — \(selection.reason)")
                } else {
                    print("Recommended: none — \(selection.reason)")
                }
                if let active = snapshots.first(where: \.isActive) {
                    let pins = snapshots.first.map { ProjectPins.load(provider: $0.profile.provider, paths: paths) } ?? []
                    let pinState = store.loadRuleState(provider: active.profile.provider)
                    let nameOf = { (id: String) in snapshots.first(where: { $0.profile.id == id })?.profile.name ?? id }
                    // A pinned project uses its account, or the one the rules moved it to while that is out.
                    let except = pins.compactMap { pin -> String? in
                        let route = pinState.pinRoute(for: pin.profileId)
                        if route.useId != pin.profileId { return "\(pin.name) uses \(nameOf(route.useId)) (\(nameOf(pin.profileId)) is out)" }
                        if let fableId = route.fableId { return "\(pin.name) uses \(nameOf(pin.profileId)), \(nameOf(fableId)) for Fable" }
                        return pin.profileId == active.profile.id ? nil : "\(pin.name) uses \(nameOf(pin.profileId))"
                    }
                    print("\(newSessions): \(active.profile.name)" + (except.isEmpty ? "" : ", except in pinned projects: " + except.joined(separator: ", ")))
                    if let fableRouteId, let fableSnap = snapshots.first(where: { $0.profile.id == fableRouteId }) {
                        print("New Fable sessions use: \(fableSnap.profile.name) (other models stay on \(active.profile.name))")
                    }
                }
                let runningText = snapshots
                    .compactMap { snap in running[snap.profile.id].map { "\($0) on \(snap.profile.name)" } }
                    .joined(separator: ", ")
                if !runningText.isEmpty {
                    print("Running now: \(runningText) (a running session keeps its account until restarted)")
                }
                // A dead login looks like any other account in .claude.json; say what it breaks
                // and the one command that signs in the right folder.
                let pins = snapshots.first.map { ProjectPins.load(provider: $0.profile.provider, paths: paths) } ?? []
                for snap in snapshots where !snap.isSignedIn {
                    let pinned = pins.filter { $0.profileId == snap.profile.id }.map(\.name)
                    let breaks = snap.isActive ? "new sessions fail" : pinned.isEmpty ? "sessions on it fail" : "sessions in \(pinned.joined(separator: ", ")) fail"
                    print("\(snap.profile.name) is signed out: \(breaks). Sign in again: csub login \(snap.profile.id)")
                }
                var byEmail: [String: [String]] = [:]
                for snap in snapshots { if let email = snap.accountEmail?.lowercased() { byEmail[email, default: []].append(snap.profile.name) } }
                for (email, names) in byEmail.sorted(by: { $0.key < $1.key }) where names.count > 1 {
                    print("\(names.joined(separator: " and ")) are the same login (\(email)); usage and billing are not separate. Sign the wrong one in again: csub login <account>")
                }
            }

            if !snapshots.isEmpty {
                section("Claude Subscriptions", snapshots, selection, newSessions: store.isOff ? "Off, new sessions use ~/.claude. When on, they use" : "New sessions use", fableRouteId: fableProfileId)
            }
            if !codex.snapshots.isEmpty {
                if !snapshots.isEmpty { print("") }
                section("ChatGPT Subscriptions (Codex)", codex.snapshots, codex.selection, newSessions: store.isOff ? "Off, new codex sessions use ~/.codex. When on, they use" : "New codex sessions use")
                if !integration.t3CodexManagedInstances.isEmpty {
                    print("T3 Code runs its own Codex with its own sign-in; it is not switched here.")
                }
            }
            if !antigravity.snapshots.isEmpty {
                if !snapshots.isEmpty || !codex.snapshots.isEmpty { print("") }
                // agy has one sign-in for the Mac: no recommendation, no rules, no launcher.
                print("Antigravity Subscriptions (agy)")
                print(String(repeating: "─", count: 78))
                for snap in antigravity.snapshots {
                    let noQuota = !snap.fiveHour.isKnown && !snap.sevenDay.isKnown && snap.scopedLimits.isEmpty
                        && agyState.accounts[snap.profile.id]?.hasNoQuota == true
                    printRow(snap, fableRouteId: nil, showsWindows: !noQuota)
                    if noQuota {
                        print("    No quota limits: a Google Cloud project is billed per use.")
                    } else if !snap.isActive, snap.isSignedIn, snap.lastUpdatedAt != nil {
                        print("    Read while agy was signed in as it; agy reports only the signed-in account.")
                    }
                }
                print(String(repeating: "─", count: 78))
                if AntigravityCLI.findBinary(paths: paths) == nil, !AntigravityCLI.isFixture() {
                    print("agy was not found, so who it is signed in as is not known. Install it: https://antigravity.google/docs/install")
                } else if let email = agyState.signedInEmail {
                    let detail = agyState.signedInDetail.map { " (\($0))" } ?? ""
                    if let active = antigravity.snapshots.first(where: \.isActive) {
                        print("agy is signed in as \(email)\(detail): \(active.profile.name).")
                    } else {
                        print("agy is signed in as \(email)\(detail), which is none of these accounts. Add it: csub add <name> --antigravity --no-login")
                    }
                } else {
                    print("agy is signed out.")
                }
                print("Use another: csub switch <name> signs agy out and in again in the browser; every agy session moves with it.")
            }
            printConnectionWarning(integration)
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - best

    private struct BestJSONOutput: Codable {
        let available: Bool
        let activeProfileId: String?
        let profile: Profile?
        let reason: String
        let thresholdPercent: Double
        let nextResetProfileId: String?
        let nextResetAt: Date?
        let rankedAvailableIds: [String]
        let cappedIds: [String]
    }

    private func runBest(args: [String]) -> Int32 {
        var jsonMode = false
        var excludeActive = false
        var fableScope = false
        var threshold = store.loadRules().thresholdPercent
        var provider = Provider.claude

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                jsonMode = true
            case "--chatgpt", "--openai", "--codex":
                provider = .codex
            case "--antigravity", "--agy", "--google":
                printError("Antigravity accounts have no best one: S8 never moves agy to another Google account to get around a limit (Google warns that can flag the accounts). See csub status.")
                return 1
            case "--fable":
                fableScope = true
            case "--exclude-active":
                excludeActive = true
            case "--threshold":
                i += 1
                guard i < args.count, let val = Double(args[i]), val > 0, val <= 100 else {
                    printError("Invalid --threshold value (expected 1..100)")
                    return 1
                }
                threshold = val
            case "--help", "-h":
                print("Usage: csub best [--fable] [--chatgpt] [--json] [--threshold <pct>] [--exclude-active]")
                return 0
            default:
                printError("Unknown option '\(arg)' for 'csub best'")
                return 1
            }
            i += 1
        }

        if fableScope && provider != .claude {
            printError("--fable only applies to Claude accounts.")
            return 1
        }

        do {
            let now = Date()
            let profiles = try store.loadProfiles().profiles.filter { $0.provider == provider }
            let usage = store.loadMergedUsage(for: profiles)
            let active = try store.loadActiveProfileId(provider: provider)
            let excluded: Set<String> = (excludeActive && active != nil) ? [active!] : []

            let selection = ProfileSelector.selectBest(
                profiles: profiles,
                usage: usage,
                activeProfileId: active,
                now: now,
                thresholdPercent: threshold,
                excludingProfileIds: excluded,
                scope: fableScope ? .fable : .regular
            )

            let selectedProfile = selection.selectedProfileId.flatMap { id in
                profiles.first(where: { $0.id == id })
            }

            if jsonMode {
                let output = BestJSONOutput(
                    available: selectedProfile != nil,
                    activeProfileId: active,
                    profile: selectedProfile,
                    reason: selection.reason,
                    thresholdPercent: threshold,
                    nextResetProfileId: selection.nextResetProfileId,
                    nextResetAt: selection.nextResetAt,
                    rankedAvailableIds: selection.rankedAvailableIds,
                    cappedIds: selection.cappedIds
                )
                try printJSON(output)
                return selectedProfile != nil ? 0 : 2
            }

            if let selectedProfile {
                let label = selectedProfile.name == selectedProfile.id
                    ? selectedProfile.id
                    : "\(selectedProfile.name) (\(selectedProfile.id))"
                print("\(label) — \(selection.reason)")
                return 0
            } else {
                printError(selection.reason)
                return 2
            }
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - switch

    private func runSwitch(args: [String]) -> Int32 {
        var targetName: String?
        var useBest = false
        var fableOnly = false
        var clearFable = false
        var jsonMode = false
        var threshold = store.loadRules().thresholdPercent
        var provider = Provider.claude

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--best":
                useBest = true
            case "--fable":
                fableOnly = true
            case "--clear-fable":
                clearFable = true
            case "--chatgpt", "--openai", "--codex":
                provider = .codex
            case "--antigravity", "--agy", "--google":
                provider = .antigravity
            case "--json":
                jsonMode = true
            case "--threshold":
                i += 1
                guard i < args.count, let val = Double(args[i]), val > 0, val <= 100 else {
                    printError("Invalid --threshold value (expected 1..100)")
                    return 1
                }
                threshold = val
            case "--help", "-h":
                print("Usage: csub switch <name> [--fable] [--json]  |  csub switch --best [--fable] [--chatgpt] [--threshold <pct>] [--json]  |  csub switch --clear-fable")
                return 0
            default:
                if arg.hasPrefix("-") {
                    printError("Unknown option '\(arg)' for 'csub switch'")
                    return 1
                }
                if targetName == nil {
                    targetName = arg
                } else {
                    printError("Unexpected argument '\(arg)'")
                    return 1
                }
            }
            i += 1
        }

        if clearFable {
            do {
                try store.clearFableRoute()
                let active = try store.loadActiveProfileId(provider: .claude)
                if jsonMode {
                    struct ClearFableJSON: Codable { let cleared: Bool; let activeProfileId: String? }
                    try printJSON(ClearFableJSON(cleared: true, activeProfileId: active))
                } else if let active {
                    print("Cleared separate Fable route. New Fable sessions now follow \(active).")
                } else {
                    print("Cleared separate Fable route.")
                }
                return 0
            } catch {
                printError(error.localizedDescription)
                return 1
            }
        }

        if fableOnly && provider != .claude {
            printError("--fable only applies to Claude accounts.")
            return 1
        }
        if useBest && targetName != nil {
            printError("Specify either a profile name or --best, not both.")
            return 1
        }
        if !useBest && targetName == nil {
            printError("Usage: csub switch <name> [--fable]  |  csub switch --best [--fable]  |  csub switch --clear-fable")
            return 1
        }
        if useBest && provider == .antigravity {
            printError("Antigravity accounts are never switched to the best one: S8 does not move agy between Google accounts to get around a limit (Google warns that can flag the accounts). Pick one: csub switch <name>")
            return 1
        }
        // An Antigravity account is used by signing agy in as it, in the browser.
        if !fableOnly, let targetName, let target = try? store.profile(matching: targetName), target.provider == .antigravity {
            if jsonMode {
                // A switch needs the browser: from a script, only say whether it is in use already.
                struct AgySwitchJSON: Codable {
                    let provider: Provider
                    let switched: Bool
                    let activeProfileId: String?
                    let error: String?
                }
                let active = agyRefresh(readUsage: false)?.activeProfileId
                let inUse = active == target.id
                try? printJSON(AgySwitchJSON(provider: .antigravity, switched: false, activeProfileId: active,
                                             error: inUse ? nil : CSubError.needsAntigravitySignIn(target.id).localizedDescription))
                return inUse ? 0 : 1
            }
            return signInAntigravity(profile: target, email: nil)
        }

        do {
            let outcome: CSubStore.SwitchOutcome
            if fableOnly {
                if useBest {
                    outcome = try store.switchFableToBest(now: Date(), thresholdPercent: threshold)
                } else {
                    outcome = try store.switchFableToProfile(query: targetName!)
                }
            } else if useBest {
                outcome = try store.switchToBest(provider: provider, now: Date(), thresholdPercent: threshold)
            } else {
                outcome = try store.switchToProfile(query: targetName!)
            }

            let integration = Integration.status(paths: paths, profiles: (try? store.loadProfiles().profiles) ?? [])
            if jsonMode {
                try printJSON(outcome)
                printConnectionWarning(integration)
                return 0
            }

            let label = outcome.activeProfileName == outcome.activeProfileId
                ? outcome.activeProfileId
                : "\(outcome.activeProfileName) (\(outcome.activeProfileId))"
            if fableOnly {
                let active = try? store.loadActiveProfileId(provider: .claude)
                if active == outcome.activeProfileId {
                    print("Fable sessions now use active profile \(label)")
                } else {
                    let regularNote = active.map { " (other models stay on \($0))" } ?? ""
                    print("Routed new Fable sessions to \(label)\(regularNote)")
                }
            } else if outcome.switched {
                print("Switched active profile to \(label)")
            } else {
                print("Already active: \(label)")
            }
            if let reason = outcome.reason {
                print("  Reason     : \(reason)")
            }
            print("  Config dir : \(outcome.configDir)")
            let tool = outcome.provider.binaryName
            if fableOnly {
                print("  Applies to : new Fable `claude` sessions (--model *fable* / ANTHROPIC_MODEL); a pinned project follows its own account")
            } else {
                print("  Applies to : new `\(tool)` sessions and `\(tool) resume`; a running session keeps its account")
            }
            printConnectionWarning(integration)
            return 0
        } catch let error as CSubError {
            if jsonMode {
                struct SwitchErrorJSON: Codable {
                    let switched: Bool
                    let error: String
                }
                try? printJSON(SwitchErrorJSON(switched: false, error: error.localizedDescription))
            } else {
                printError(error.localizedDescription)
            }
            if case .noAvailableProfile = error {
                return 2
            }
            return 1
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - remove

    private func runRemove(args: [String]) -> Int32 {
        var targetName: String?
        var purge = false

        for arg in args {
            switch arg {
            case "--purge":
                purge = true
            case "--help", "-h":
                print("Usage: csub remove <name> [--purge]")
                return 0
            default:
                if arg.hasPrefix("-") {
                    printError("Unknown option '\(arg)' for 'csub remove'")
                    return 1
                }
                if targetName == nil {
                    targetName = arg
                } else {
                    printError("Unexpected argument '\(arg)'")
                    return 1
                }
            }
        }

        guard let targetName else {
            printError("Usage: csub remove <name> [--purge]")
            return 1
        }

        do {
            let outcome = try store.removeProfile(query: targetName, purgeDirectory: purge)
            CodexAccounts.forget(profileId: outcome.removed.id, paths: paths)
            print("Removed profile '\(outcome.removed.name)' (id: \(outcome.removed.id))")
            if outcome.removed.provider == .antigravity {
                print("  Sign-in    : agy stays signed in as it is (to sign it out: agy logout)")
            } else if outcome.purgedDirectory {
                print("  Purged dir : \(outcome.removed.configDir)")
            } else {
                print("  Kept dir   : \(outcome.removed.configDir)")
            }
            if let next = outcome.newActiveProfileId {
                print("  Active now : \(next)")
            } else {
                print("  Active now : (none)")
            }
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - statusline

    private func runStatusLine(args: [String]) -> Int32 {
        var explicitProfile: String?
        var explicitChain: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--profile":
                i += 1
                if i < args.count { explicitProfile = args[i] }
            case "--chain":
                i += 1
                if i < args.count { explicitChain = args[i] }
            case "--help", "-h":
                print("Usage: csub statusline [--profile <id>] [--chain <command>]")
                return 0
            default:
                break
            }
            i += 1
        }

        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        let result = StatusLineProcessor.process(
            stdinData: stdinData,
            explicitProfileId: explicitProfile,
            explicitChainCommand: explicitChain,
            environment: ProcessInfo.processInfo.environment,
            store: store,
            now: Date()
        )
        print(result.output)
        return 0
    }

    // MARK: - shim

    private func runShim(args: [String]) -> Int32 {
        let sub = args.first ?? "status"
        let rest = Array(args.dropFirst())
        let jsonMode = rest.contains("--json")

        switch sub {
        case "install":
            do {
                let installedURL = try ShimInstaller.installShim(
                    paths: paths,
                    csubExecutablePath: preferredCsubExecutablePath()
                )
                let codexURL = try ShimInstaller.installCodexShim(paths: paths)
                let status = ShimInstaller.status(paths: paths)
                print("Installed claude shim at: \(installedURL.path)")
                print("Installed codex shim at : \(codexURL.path)")
                if let real = status.realClaudePath {
                    print("  Real claude : \(real) (\(status.claudeVersion ?? "unknown version"))")
                } else {
                    print("  Warning     : real 'claude' binary not found on PATH yet")
                }
                let integration = Integration.status(paths: paths, profiles: (try? store.loadProfiles().profiles) ?? [])
                if !integration.isConnected {
                    print("\nNothing starts Claude through it yet. Connect Terminal and T3 Code with: csub setup")
                }
                return 0
            } catch {
                printError(error.localizedDescription)
                return 1
            }

        case "uninstall":
            do {
                let removed = try ShimInstaller.uninstallShim(paths: paths)
                if removed {
                    print("Removed shim at \(paths.shimExecutable.path)")
                } else {
                    print("No shim installed at \(paths.shimExecutable.path)")
                }
                return 0
            } catch {
                printError(error.localizedDescription)
                return 1
            }

        case "status":
            let status = ShimInstaller.status(paths: paths)
            if jsonMode {
                try? printJSON(status)
                return 0
            }
            printShimStatus(status)
            return 0

        case "--help", "-h":
            print("Usage: csub shim [install | status | uninstall] [--json]")
            return 0

        default:
            printError("Unknown shim subcommand '\(sub)'. Use: install, status, or uninstall.")
            return 1
        }
    }

    // MARK: - doctor

    private struct DoctorJSONOutput: Codable {
        let shim: ShimInstaller.ShimStatus
        let switching: Integration.Status
        let switchingConnected: Bool
        let configDir: String
        let profilesCount: Int
        let activeProfileId: String?
        let profilesWithStatusLine: [String]
        let profilesMissingStatusLine: [String]
    }

    private func runDoctor(args: [String]) -> Int32 {
        let jsonMode = args.contains("--json")
        let shimStatus = ShimInstaller.status(paths: paths)
        let profiles = (try? store.loadProfiles().profiles) ?? []
        let active = try? store.loadActiveProfileId()

        var wired: [String] = []
        var missing: [String] = []
        for p in profiles where p.provider == .claude {
            if let cmd = ClaudeSettingsManager.inspectStatusLine(profileConfigDir: URL(fileURLWithPath: p.configDir)),
               ClaudeSettingsManager.isCSubStatusLineCommand(cmd) {
                wired.append(p.id)
            } else {
                missing.append(p.id)
            }
        }

        if jsonMode {
            let integration = Integration.status(paths: paths, profiles: profiles)
            let out = DoctorJSONOutput(
                shim: shimStatus,
                switching: integration,
                switchingConnected: integration.isConnected && !store.isOff,
                configDir: paths.configDir.path,
                profilesCount: profiles.count,
                activeProfileId: active,
                profilesWithStatusLine: wired,
                profilesMissingStatusLine: missing
            )
            try? printJSON(out)
            return 0
        }

        print("csub doctor")
        print(String(repeating: "─", count: 60))
        printShimStatus(shimStatus, showCallerPath: false)
        let integration = Integration.status(paths: paths, profiles: profiles)
        if let resolved = Integration.claudeResolvedInLoginShell() {
            let viaShim = CSubPaths.canonicalPath(resolved, home: paths.homeDirectory)
                == CSubPaths.canonicalPath(paths.shimExecutable.path, home: paths.homeDirectory)
            print("New terminal    : claude is \(resolved) (\(viaShim ? "OK, through the launcher" : "NOT the launcher"))")
        }
        if integration.hasCodexAccounts {
            print("Real codex      : \(shimStatus.realCodexPath ?? "NOT FOUND")")
            print("Codex launcher  : \(paths.shimExecutable(for: .codex).path) (\(shimStatus.codexShimInstalled ? "installed" : "not installed"))")
            if let resolved = Integration.resolvedInLoginShell("codex") {
                let viaShim = CSubPaths.canonicalPath(resolved, home: paths.homeDirectory)
                    == CSubPaths.canonicalPath(paths.shimExecutable(for: .codex).path, home: paths.homeDirectory)
                print("New terminal    : codex is \(resolved) (\(viaShim ? "OK, through the launcher" : "NOT the launcher"))")
            }
            if !integration.t3CodexManagedInstances.isEmpty {
                print("T3 Code Codex   : managed by T3 Code (own install and sign-in), not switched by csub")
            }
        }
        if profiles.contains(where: { $0.provider == .antigravity }) {
            if let agy = AntigravityCLI.findBinary(paths: paths) {
                print("Real agy        : \(agy)")
                let signIn = AntigravityCLI.signIn(binary: agy, paths: paths)
                let who = signIn.map { $0.isSignedIn ? "signed in as \($0.email ?? "?")\($0.detail.map { " (\($0))" } ?? "")" : "signed out" } ?? "did not answer"
                let active = try? store.loadActiveProfileId(provider: .antigravity)
                print("agy sign-in     : \(who)\(active.map { ", account \($0)" } ?? "") (one sign-in for the Mac; switching signs it in again)")
            } else {
                print("Real agy        : NOT FOUND (https://antigravity.google/docs/install)")
            }
        }
        if store.isOff {
            print("Switching       : OFF (S8 was quit, or csub off): claude and codex start with their own default folders")
            print("                  Turn it on: open S8, or csub on")
        } else if integration.isConnected {
            print("Switching       : connected (Terminal, scripts and T3 Code follow the selected account)")
        } else {
            print("Switching       : NOT connected")
            for problem in integration.problems {
                print("                  - \(problem)")
            }
            print("                  Fix: csub setup")
        }
        let running = SessionRegistry.countsByProfile(paths: paths)
        if !running.isEmpty {
            print("Running now     : \(running.keys.sorted().map { "\(running[$0]!) on \($0)" }.joined(separator: ", "))")
        }
        print("State dir       : \(paths.configDir.path)")
        let activeCodex = try? store.loadActiveProfileId(provider: .codex)
        print("Profiles        : \(profiles.count) (active: \(active ?? "none")\(integration.hasCodexAccounts ? ", OpenAI: \(activeCodex ?? "none")" : ""))")
        if !profiles.isEmpty {
            print("statusLine wired: \(wired.isEmpty ? "none" : wired.joined(separator: ", "))")
            if !missing.isEmpty {
                print("Missing wiring  : \(missing.joined(separator: ", "))")
            }
        }
        return 0
    }

    // MARK: - setup

    private func runSetup(args: [String]) -> Int32 {
        if args.contains("--help") || args.contains("-h") {
            print("""
            Usage: csub setup

            Connects switching, so the selected account applies to new Claude sessions:
              - installs the claude and codex launchers (~/.local/share/csub/bin)
              - adds their PATH line to ~/.zprofile and ~/.zshrc
              - points T3 Code's Claude binary (and a Codex it does not manage itself) at the launchers
              - links each Claude account folder to the sessions, skills, plugins and settings in ~/.claude
              - links each OpenAI account folder to the settings, skills, plugins and MCP servers in ~/.codex

            Safe to run again. It never logs out, and never reads or copies credentials.
            """)
            return 0
        }
        do {
            let steps = try Integration.connect(store: store, csubExecutablePath: preferredCsubExecutablePath())
            print("csub setup")
            for step in steps {
                print("  - \(step)")
            }
            let profiles = try store.loadProfiles().profiles
            let integration = Integration.status(paths: paths, profiles: profiles)
            if integration.isConnected {
                let tools = integration.hasCodexAccounts ? "`claude` and `codex` sessions" : "`claude` sessions"
                print("\nSwitching is connected: new \(tools) in Terminal, scripts and T3 Code use the selected account.")
                print("Open a new terminal window for the PATH line to apply. Running sessions keep their account until restarted.")
                return 0
            }
            printConnectionWarning(integration)
            return 1
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    /// Stderr, so `--json` output on stdout stays parseable.
    /// Off: the launchers start the tools with their own defaults, so nothing csub shows applies.
    private let offNotice = """
        csub is off: new claude and codex sessions start with their own default folders (~/.claude, ~/.codex), pins are ignored and no rule runs.
          Turn it on: open S8, or run: csub on
        """

    /// For `status --json`: off counts as not connected, since a switch reaches no session.
    private var offProblem: [String] {
        store.isOff ? ["csub is off (S8 was quit, or csub off): claude and codex start with their own default folders. Turn it on: open S8, or csub on."] : []
    }

    private func runOnOff(off: Bool) -> Int32 {
        do {
            try store.setOff(off)
            if off {
                print("csub is off. New claude and codex sessions start with their own default folders (~/.claude, ~/.codex), as before csub; pins are ignored and no rule runs.")
                print("Nothing is removed. Running sessions keep their account. Turn it on again: open S8, or run: csub on")
            } else {
                print("csub is on. New sessions use the selected account again; pins and rules apply.")
            }
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    private func printConnectionWarning(_ integration: Integration.Status) {
        if store.isOff {
            FileHandle.standardError.write(Data(("warning: " + offNotice + "\n").utf8))
            return
        }
        guard !integration.isConnected else { return }
        var lines = ["warning: switching is not connected, so new sessions may stay on the old account:"]
        lines += integration.problems.map { "  - \($0)" }
        lines.append("  Fix: csub setup")
        FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }


    // MARK: - pins

    /// The folder a pin command means: the one given, else the project (main checkout) of the
    /// current folder.
    private func pinFolder(_ given: String?) -> String {
        if let given { return CSubPaths.expandTilde(given, home: paths.homeDirectory) }
        return ProjectPins.projectRoot(of: FileManager.default.currentDirectoryPath, paths: paths)
    }

    private func tildePath(_ path: String) -> String {
        let home = paths.homeDirectory.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func runPin(args: [String]) -> Int32 {
        guard let account = args.first, !account.hasPrefix("-") else {
            print("Usage: csub pin <account> [folder]")
            print("New sessions started in the folder, or in any git worktree of it, use the account, whatever account is selected.")
            print("Without a folder: the project (git repository) of the current folder.")
            return args.first == "--help" || args.first == "-h" ? 0 : 1
        }
        do {
            guard let profile = try store.profile(matching: account) else {
                throw CSubError.profileNotFound(account)
            }
            let pin = try ProjectPins.pin(folder: pinFolder(args.dropFirst().first), to: profile, paths: paths)
            let tool = profile.provider == .claude ? "Claude Code" : "Codex"
            print("Pinned \(tildePath(pin.folder)) to \(profile.name).")
            print("New \(tool) sessions started there, or in a worktree of it, use \(profile.name) whatever account is selected. Running sessions keep their account.")
            print("When \(profile.name) runs out, the rules apply there too (csub rules): the project uses another account until \(profile.name) has quota again.")
            printConnectionWarning(Integration.status(paths: paths, profiles: (try store.loadProfiles()).profiles))
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    private func runUnpin(args: [String]) -> Int32 {
        var provider: Provider?
        var folder: String?
        for arg in args {
            switch arg {
            case "--chatgpt", "--openai", "--codex": provider = .codex
            case "--claude": provider = .claude
            case "--help", "-h":
                print("Usage: csub unpin [folder] [--claude | --chatgpt]")
                return 0
            default: folder = arg
            }
        }
        do {
            let target = pinFolder(folder)
            let removed = try ProjectPins.unpin(folder: target, provider: provider, paths: paths)
            if removed.isEmpty {
                print("\(tildePath(ProjectPins.canonicalFolder(target, paths: paths))) is not pinned. See: csub pins")
                return 1
            }
            for pin in removed {
                print("Unpinned \(tildePath(pin.folder)) from \(pin.profileId). New sessions there use the selected account.")
            }
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    private struct PinJSON: Codable {
        let folder: String
        let profileId: String
        let provider: Provider
        /// The account new sessions there use now: the pinned one, or the one the rules moved the
        /// project to while that is out. `fableProfileId`: its Fable sessions, when another one.
        let usingProfileId: String
        let fableProfileId: String?
    }

    /// "→ personal until work has quota again", when the rules moved the pinned project.
    private func pinRouteNote(_ pin: ProjectPin, state: RuleState) -> String {
        let route = state.pinRoute(for: pin.profileId)
        var notes: [String] = []
        if route.useId != pin.profileId { notes.append("→ \(route.useId) until \(pin.profileId) has quota again") }
        if let fableId = route.fableId { notes.append("Fable sessions → \(fableId)") }
        return notes.isEmpty ? "" : "  " + notes.joined(separator: "; ")
    }

    private func runPins(args: [String]) -> Int32 {
        let pins = ProjectPins.loadAll(paths: paths)
        let states = Dictionary(uniqueKeysWithValues: Provider.allCases.map { ($0, store.loadRuleState(provider: $0)) })
        if args.contains("--json") {
            do {
                try printJSON(pins.map { pin -> PinJSON in
                    let route = (states[pin.provider] ?? RuleState()).pinRoute(for: pin.profileId)
                    return PinJSON(folder: pin.folder, profileId: pin.profileId, provider: pin.provider, usingProfileId: route.useId, fableProfileId: route.fableId)
                })
                return 0
            } catch {
                printError(error.localizedDescription)
                return 1
            }
        }
        if pins.isEmpty {
            print("No pinned projects. Pin one with: csub pin <account> [folder]")
        }
        for provider in Provider.allCases {
            let mine = pins.filter { $0.provider == provider }
            guard !mine.isEmpty else { continue }
            print("\(provider.displayName) (\(provider.toolName))")
            for pin in mine.sorted(by: { $0.folder < $1.folder }) {
                print("  \(tildePath(pin.folder).rightPadded(to: 44)) \(pin.profileId)\(pinRouteNote(pin, state: states[provider] ?? RuleState()))")
            }
        }
        // Which account a session started here would use.
        let here = FileManager.default.currentDirectoryPath
        var lines: [String] = []
        for provider in Provider.allCases {
            guard let profiles = try? store.loadProfiles().profiles.filter({ $0.provider == provider }), !profiles.isEmpty else { continue }
            if let pin = ProjectPins.match(folder: here, provider: provider, paths: paths) {
                let route = (states[provider] ?? RuleState()).pinRoute(for: pin.profileId)
                let moved = route.useId == pin.profileId ? "" : "; \(pin.profileId), its pinned account, is out"
                let fable = route.fableId.map { ", \($0) for Fable sessions" } ?? ""
                lines.append("  \(provider.toolName): \(route.useId)\(fable) (pinned to \(tildePath(pin.folder))\(moved))")
            } else if let active = try? store.loadActiveProfileId(provider: provider) {
                lines.append("  \(provider.toolName): \(active) (\(provider.keepsAccountsInFolders ? "the selected account" : "the account agy is signed in as"))")
            }
        }
        if store.isOff {
            print("")
            print(offNotice)
        } else if !lines.isEmpty {
            print("")
            print("A new session in \(tildePath(ProjectPins.canonicalFolder(here, paths: paths))) uses:")
            lines.forEach { print($0) }
        }
        return 0
    }

    // MARK: - history

    private func runHistory(args: [String]) -> Int32 {
        var query: String?
        var jsonMode = false
        for arg in args {
            switch arg {
            case "--json": jsonMode = true
            case "--help", "-h":
                print("Usage: csub history [account] [--json]")
                print("This week's weekly use per day and where it is heading, from the readings kept in ~/.config/csub/history.")
                return 0
            default: query = arg
            }
        }
        do {
            let now = Date()
            var snapshots: [ProfileSnapshot] = []
            for provider in Provider.allCases {
                snapshots += try store.status(provider: provider, now: now).snapshots
            }
            if let query {
                guard let profile = try store.profile(matching: query) else { throw CSubError.profileNotFound(query) }
                snapshots = snapshots.filter { $0.profile.id == profile.id }
            }
            if jsonMode {
                var all: [String: [ProfileUsage]] = [:]
                for snap in snapshots {
                    all[snap.profile.id] = UsageHistory.load(profileId: snap.profile.id, paths: paths)
                }
                try printJSON(all)
                return 0
            }
            if snapshots.isEmpty {
                print("No accounts yet. Add one with: csub add <name>")
                return 0
            }
            let calendar = Calendar.current
            for snap in snapshots where snap.profile.provider == .codex && !UsageHistory.isBackfilled(profileId: snap.profile.id, paths: paths) {
                print("Reading the Codex session logs of \(snap.profile.name) once…")
                let readings = CodexUsage.readings(codexHome: URL(fileURLWithPath: snap.profile.configDir, isDirectory: true), since: now.addingTimeInterval(-UsageHistory.retention))
                UsageHistory.backfill(readings, profileId: snap.profile.id, paths: paths, now: now)
            }
            for snap in snapshots {
                let readings = UsageHistory.load(profileId: snap.profile.id, paths: paths)
                print("\(snap.profile.name) (\(snap.profile.provider.displayName))")
                guard let resetsAt = snap.sevenDay.resetsAt, snap.sevenDay.isKnown, !snap.sevenDay.isExpired else {
                    print("  No weekly reading yet.\n")
                    continue
                }
                // Weekly use at the end of each calendar day of this week, from the kept readings.
                let start = resetsAt.addingTimeInterval(-UsagePace.week)
                let bars = Array("▁▂▃▄▅▆▇█")
                var line = ""
                var labels = ""
                var day = calendar.startOfDay(for: start)
                while day < resetsAt {
                    let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
                    labels += String(calendar.shortWeekdaySymbols[calendar.component(.weekday, from: day) - 1].prefix(2)) + " "
                    let used = readings.filter { $0.updatedAt >= max(day, start) && $0.updatedAt < next }
                        .compactMap { reading -> Double? in
                            guard let w = reading.sevenDay, let r = w.resetsAt, abs(r.timeIntervalSince(resetsAt)) < 3600 else { return nil }
                            return w.usedPercentage
                        }.max()
                    if day > now {
                        line += "·  "
                    } else if let used {
                        line += String(bars[min(bars.count - 1, Int(used / 100 * Double(bars.count)))]) + "  "
                    } else {
                        line += "   "
                    }
                    day = next
                }
                print("  \(labels)  weekly \(CSubFormatting.formatPercent(snap.sevenDay.usedPercentage)) used, resets in \(CSubFormatting.formatCountdown(until: resetsAt, now: now))")
                print("  \(line)")
                if let pace = UsagePace.forecast(for: snap, now: now) {
                    print("  \(UsagePace.sentence(pace, now: now))")
                }
                let since = readings.first.map { "since \(CSubFormatting.formatAge(since: $0.updatedAt, now: now).replacingOccurrences(of: " ago", with: "")) ago" } ?? "none yet"
                print("  \(readings.count) reading\(readings.count == 1 ? "" : "s") kept (\(since)).\n")
            }
            return 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - agents

    /// The list of the app's Agents tab: this week's Claude Code and Codex sessions, running first.
    private func runAgents(args: [String]) -> Int32 {
        if args.contains("--help") || args.contains("-h") {
            print("Usage: csub agents [--all]\n\nClaude Code and Codex sessions of the last 7 days, running and finished (the 12 latest; --all for 30).\nHand one to another account or tool with the line under it.")
            return 0
        }
        guard let profiles = try? store.loadProfiles().profiles else { printError("Could not read the accounts."); return 1 }
        var cache = AgentSessions.Cache()
        let now = Date()
        let agents = AgentSessions.list(profiles: profiles, running: SessionRegistry.running(paths: paths), paths: paths, now: now,
                                        limit: args.contains("--all") ? 30 : 12, cache: &cache)
        if agents.isEmpty {
            print("No Claude Code or Codex sessions in the last 7 days.")
            return 0
        }
        for (title, group) in [("Running", agents.filter(\.isActive)), ("Finished", agents.filter { !$0.isActive })] where !group.isEmpty {
            print(title)
            for agent in group {
                let session = agent.session
                let account = session.profileId.flatMap { id in profiles.first { $0.id == id }?.name }
                let time = agent.isActive ? "since \(CSubFormatting.formatClock(agent.running?.startedAt ?? session.updatedAt, now: now))"
                    : "last active \(CSubFormatting.formatClock(session.updatedAt, now: now))"
                print("  \(session.tool.toolName.rightPadded(to: 12)) \(session.title ?? "(no title)")")
                print("  \("".rightPadded(to: 12)) \([tildePath(session.cwd), account, time].compactMap { $0 }.joined(separator: " · "))")
                print("  \("".rightPadded(to: 12)) csub handoff --folder \(TerminalApp.shellQuote(session.cwd)) --session \(session.sessionId.prefix(8))")
            }
        }
        return 0
    }

    // MARK: - handoff

    private func printHandoffHelp() {
        print("""
        Usage: csub handoff [claude | codex | <account>] [options]
               csub handoff list | show <id> | resume <id> [--to <account>] [--terminal]

        Hands the latest Claude Code or Codex session in this folder to another account or tool:
        writes a note, saves the code to a handoff/<time> branch (your files and index stay as they
        are) and starts the other tool here with the note as its first prompt. Without a target:
        the best place (another account of the same tool with room, else the other tool).

          --session <id>        The session to hand off (default: the latest in this folder)
          --from claude|codex   Only look at that tool's sessions
          --folder <dir>        The folder the session runs in (default: here)
          --note session        The session writes its own note (uses some of its quota)
          --note transcript     csub builds the note from the transcript (no quota)
          --note-file <file>    Use this note, written by the session (the /handoff skill)
          --no-snapshot         Do not save the code to a branch
          --print               Write the note and print the prompt; start nothing
          --terminal            Start the other tool in a new Terminal window
        """)
    }

    private func runHandoff(args: [String]) -> Int32 {
        switch args.first {
        case "list": return runHandoffList(args: Array(args.dropFirst()))
        case "show": return runHandoffShow(args: Array(args.dropFirst()))
        case "resume", "open": return runHandoffResume(args: Array(args.dropFirst()), here: args.first == "open")
        case "--help", "-h", "help": printHandoffHelp(); return 0
        default: break
        }

        var targetQuery: String?
        var sessionId: String?
        var fromTool: Provider?
        var folder = FileManager.default.currentDirectoryPath
        var noteChoice: HandoffRecord.NoteKind?
        var noteFile: String?
        var snapshot = true
        var printOnly = false
        var newTerminal = false
        var i = 0
        func value() -> String? { i += 1; return i < args.count ? args[i] : nil }
        while i < args.count {
            switch args[i] {
            case "--session": sessionId = value()
            case "--from":
                switch value() {
                case "claude": fromTool = .claude
                case "codex", "chatgpt", "openai": fromTool = .codex
                default: printError("--from takes claude or codex"); return 1
                }
            case "--folder": if let v = value() { folder = CSubPaths.expandTilde(v, home: paths.homeDirectory) }
            case "--note":
                switch value() {
                case "session": noteChoice = .session
                case "transcript": noteChoice = .transcript
                default: printError("--note takes session or transcript"); return 1
                }
            case "--note-file": noteFile = value()
            case "--no-snapshot": snapshot = false
            case "--print": printOnly = true
            case "--terminal": newTerminal = true
            default:
                if args[i].hasPrefix("-") { printError("Unknown option '\(args[i])'. See: csub handoff --help"); return 1 }
                targetQuery = args[i]
            }
            i += 1
        }

        do {
            let profiles = try store.loadProfiles().profiles
            let root = ProjectPins.projectRoot(of: folder, paths: paths)
            let folders = root == ProjectPins.canonicalFolder(folder, paths: paths) ? [folder] : [folder, root]
            var session: HandoffSession?
            for dir in folders where session == nil {
                session = sessionId.map { HandoffSessions.session(id: $0, in: dir, profiles: profiles, paths: paths) }
                    ?? HandoffSessions.latest(in: dir, tool: fromTool, profiles: profiles, paths: paths)
            }
            guard let session else {
                printError("No \(fromTool?.toolName ?? "Claude Code or Codex") session found for \(folder)\(sessionId.map { " with id \($0)" } ?? "").")
                return 1
            }
            let sourceProfile = handoffSourceProfile(session, profiles: profiles)
            let targets = HandoffTargets.options(for: session, sourceProfileId: sourceProfile?.id, store: store)
            let target: HandoffTarget?
            switch targetQuery?.lowercased() {
            // Antigravity takes work only when named: `agy`, `antigravity` or its account.
            case nil: target = targets.first(where: \.isBest) ?? targets.first { $0.isAvailable && $0.profile.provider.keepsAccountsInFolders }
            case "claude": target = bestTarget(targets, tool: .claude)
            case "codex", "chatgpt", "openai": target = bestTarget(targets, tool: .codex)
            case "agy", "antigravity": target = bestTarget(targets, tool: .antigravity)
            case let query?:
                target = targets.first { $0.profile.id.lowercased() == query || $0.profile.name.lowercased() == query }
            }
            guard let target else {
                let isAgy = targetQuery.map { query in
                    ["agy", "antigravity"].contains(query.lowercased())
                        || (try? store.profile(matching: query))?.provider == .antigravity
                } ?? false
                printError(isAgy
                    ? "Antigravity takes a handoff on the account agy is signed in as: switch to it first (csub switch <name>), or check csub status."
                    : targetQuery.map { "No account '\($0)' to hand off to (it is the session's own account, not signed in, or unknown)." } ?? "No other signed-in account to hand off to.")
                return 1
            }

            var note: HandoffRecord.NoteKind
            var noteText: String?
            if let noteFile {
                note = .session
                noteText = try String(contentsOfFile: CSubPaths.expandTilde(noteFile, home: paths.homeDirectory), encoding: .utf8)
            } else if let noteChoice {
                note = noteChoice
            } else if target.note == .resume {
                note = .resume
            } else {
                // The session writes its note when its account has room; else the transcript does.
                let sourceOK = sourceProfile.flatMap { profile in
                    try? store.status(provider: profile.provider).snapshots.first { $0.profile.id == profile.id }
                }.map { $0.isAvailable && $0.remainingHeadroom >= 10 } ?? false
                note = sourceOK ? .session : .transcript
            }

            let from = sourceProfile.map { "\(session.tool.toolName) · \($0.name)" } ?? session.tool.toolName
            print("Handing off \(session.title.map { "“\($0)”" } ?? session.sessionId) (\(from)) to \(target.profile.provider.toolName) · \(target.profile.name)")
            let record = try HandoffBuilder.run(
                .init(session: session, sourceProfile: sourceProfile, target: target.profile, note: note, noteText: noteText, snapshot: snapshot),
                store: store
            ) { step in
                switch step {
                case .note(let text): print("  Note: \(text)")
                case .snapshot(let text): print("  Code: \(text)")
                case .saved(let record): print("  Kept: \(HandoffStore.noteURL(record, paths: paths).path)")
                }
            }
            if let reason = record.fallbackReason {
                print("  (The session could not write its note: \(reason). It was built from the transcript.)")
            }

            if printOnly {
                print("")
                print(HandoffNote.prompt(record: record, note: HandoffStore.note(record, paths: paths) ?? "", paths: paths))
                return 0
            }
            return startHandoff(record, target: nil, newTerminal: newTerminal || isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0)
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    private func bestTarget(_ targets: [HandoffTarget], tool: Provider) -> HandoffTarget? {
        let mine = targets.filter { $0.profile.provider == tool }
        return mine.first(where: \.isBest) ?? mine.filter(\.isAvailable).max { ($0.remaining ?? 0) < ($1.remaining ?? 0) } ?? mine.first
    }

    /// The account a session ran on: Codex keeps sessions per account; for Claude Code, the
    /// session's own account when run from inside it, else a running session in that folder, else
    /// the selected account.
    private func handoffSourceProfile(_ session: HandoffSession, profiles: [Profile]) -> Profile? {
        if let id = session.profileId { return profiles.first { $0.id == id } }
        let env = ProcessInfo.processInfo.environment
        if env["CLAUDECODE"] != nil {
            if let dir = env["CLAUDE_CONFIG_DIR"], !dir.isEmpty, let profile = try? store.profile(forConfigDir: dir) { return profile }
            if let profile = try? store.profile(forConfigDir: paths.defaultClaudeDir.path) { return profile }
        }
        let cwd = ProjectPins.canonicalFolder(session.cwd, paths: paths)
        if let running = SessionRegistry.running(paths: paths).last(where: { note in
            note.cwd.map { ProjectPins.canonicalFolder($0, paths: paths) } == cwd && profiles.first { $0.id == note.profileId }?.provider == session.tool
        }) {
            return profiles.first { $0.id == running.profileId }
        }
        return (try? store.loadActiveProfileId(provider: session.tool)).flatMap { id in profiles.first { $0.id == id } }
    }

    /// Starts the receiving tool: here (this process becomes it) or in a new Terminal window.
    private func startHandoff(_ record: HandoffRecord, target: Profile?, newTerminal: Bool) -> Int32 {
        do {
            if newTerminal {
                var command = "cd \(TerminalApp.shellQuote(record.folder)) && \(TerminalApp.shellQuote(preferredCsubExecutablePath())) handoff open \(TerminalApp.shellQuote(record.id))"
                if let target { command += " --to \(TerminalApp.shellQuote(target.id))" }
                try TerminalApp.run(command)
                print("Opened Terminal: \(record.toTool.toolName) in \(record.folder).")
                return 0
            }
            let command = try HandoffLauncher.command(for: record, target: target, store: store)
            let profileId = target?.id ?? record.toProfileId
            print("Starting \((target?.provider ?? record.toTool).toolName) on \(profileId)…")
            fflush(stdout)
            HandoffLauncher.exec(command, profileId: profileId, paths: paths)
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    private func runHandoffList(args: [String]) -> Int32 {
        let records = HandoffStore.list(paths: paths)
        if args.contains("--json") {
            do { try printJSON(records); return 0 } catch { printError(error.localizedDescription); return 1 }
        }
        if records.isEmpty {
            print("No handoffs yet. In a folder with a Claude Code or Codex session: csub handoff")
            return 0
        }
        let name = { (id: String?) in id.flatMap { try? store.profile(matching: $0)?.name } ?? id ?? "?" }
        for record in records {
            print("\(record.id)  \(record.fromTool.displayName) · \(name(record.fromProfileId)) → \(record.toTool.displayName) · \(name(record.toProfileId))  [\(record.note.rawValue)]")
            print("    \(record.title)\(record.snapshot.map { " · \($0.branch)" } ?? "")")
        }
        return 0
    }

    private func runHandoffShow(args: [String]) -> Int32 {
        guard let id = args.first, let record = HandoffStore.record(id, paths: paths), let note = HandoffStore.note(record, paths: paths) else {
            printError("Usage: csub handoff show <id>  (see csub handoff list)")
            return 1
        }
        print(note)
        return 0
    }

    /// `resume`: start the receiver of an earlier handoff again; `open`: the same in this terminal,
    /// which is what the panel and `--terminal` run.
    private func runHandoffResume(args: [String], here: Bool) -> Int32 {
        var id: String?
        var to: String?
        var newTerminal = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--to": i += 1; to = i < args.count ? args[i] : nil
            case "--terminal": newTerminal = true
            default: id = args[i]
            }
            i += 1
        }
        guard let id, let record = HandoffStore.record(id, paths: paths) else {
            printError("Usage: csub handoff resume <id> [--to <account>] [--terminal]  (see csub handoff list)")
            return 1
        }
        var target: Profile?
        if let to {
            guard let profile = try? store.profile(matching: to) else {
                printError(CSubError.profileNotFound(to).localizedDescription)
                return 1
            }
            target = profile
        }
        let terminal = !here && (newTerminal || isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0)
        return startHandoff(record, target: target, newTerminal: terminal)
    }

    // MARK: - refresh

    /// Asks Claude Code for the current usage of the named Claude accounts (all without a name)
    /// with the official `claude -p /usage`, then shows what it saved.
    private func runRefresh(args: [String]) -> Int32 {
        if args.contains("--help") || args.contains("-h") {
            print("Usage: csub refresh [account ...]")
            print("Runs the official `claude -p /usage` for each Claude account, so Claude Code saves a fresh reading (no model quota).")
            print("For Antigravity, runs the official `agy usage` for the account agy is signed in as: the only one it can read.")
            print("S8 does this on its own for an account with a session running and a reading older than 10 minutes.")
            return 0
        }
        do {
            let profiles = try store.loadProfiles().profiles
            let all = profiles.filter { $0.provider == .claude }
            var chosen: [Profile] = []
            var agyAsked: [Profile] = []
            for query in args {
                guard let profile = try store.profile(matching: query) else {
                    printError(CSubError.profileNotFound(query).localizedDescription)
                    return 1
                }
                switch profile.provider {
                case .claude: chosen.append(profile)
                case .antigravity: agyAsked.append(profile)
                case .codex:
                    printError("'\(query)' is a ChatGPT account. It needs no refresh: Codex logs its limits with every turn.")
                    return 1
                }
            }
            if args.isEmpty { chosen = all }
            let readAgy = !agyAsked.isEmpty || (args.isEmpty && profiles.contains { $0.provider == .antigravity })
            var failed = 0
            if readAgy {
                print("Asking agy for the signed-in account's usage…", terminator: " ")
                fflush(stdout)
                if let outcome = agyRefresh(readUsage: true) {
                    if let id = outcome.activeProfileId {
                        print(profiles.first { $0.id == id }?.name ?? id)
                        printAntigravityUsage(outcome)
                    } else if let email = outcome.unknownEmail {
                        print("signed in as \(email), which is none of your accounts")
                    } else {
                        print("agy is signed out")
                    }
                    for profile in agyAsked where profile.id != outcome.activeProfileId {
                        print("  \(profile.name) is not the account agy is signed in as, so it keeps its last reading. To read it: csub switch \(profile.id)")
                    }
                } else {
                    failed += 1
                    print("agy was not found or did not answer")
                }
            }
            for profile in chosen {
                print("Asking Claude Code for \(profile.name)'s usage…", terminator: " ")
                fflush(stdout)
                if UsageRefresher.refresh(profile, paths: paths) {
                    let snap = try store.status(provider: .claude).snapshots.first { $0.profile.id == profile.id }
                    let five = snap.map { $0.fiveHour.isKnown ? "\(CSubFormatting.formatPercent($0.fiveHour.remainingPercentage)) left" : $0.hasNoFiveHourLimit ? "no limit" : "no reading" } ?? "?"
                    let week = snap.map { "\(CSubFormatting.formatPercent($0.sevenDay.remainingPercentage)) left" } ?? "?"
                    print("5-hour \(five), weekly \(week)")
                } else {
                    failed += 1
                    print("no new reading (not signed in, offline, or read less than five minutes ago)")
                }
            }
            let asked = chosen.count + (readAgy ? 1 : 0)
            return failed == asked && asked > 0 ? 1 : 0
        } catch {
            printError(error.localizedDescription)
            return 1
        }
    }

    // MARK: - rules

    private func runRules(args: [String]) -> Int32 {
        let sub = args.first ?? "show"
        switch sub {
        case "show", "--json":
            let rules = store.loadRules()
            if args.contains("--json") {
                try? printJSON(rules)
                return 0
            }
            let profiles = (try? store.loadProfiles().profiles) ?? []
            let onOut: String
            switch rules.onOut {
            case .switchToBest: onOut = "switch to the best account automatically (soonest weekly reset first)"
            case .switchInOrder: onOut = "switch in my order automatically"
            case .notifyOnly: onOut = "ask before switching (suggest the best account; you switch)"
            }
            print("Rules (~/.config/csub/rules.json)")
            print("  Counts as out at : \(CSubFormatting.formatPercent(rules.thresholdPercent)) used (5-hour/weekly switches the account; Fable-only routes only Fable sessions)")
            print("  Then             : \(onOut)")
            print("  Switch back      : \(rules.switchBack ? "on" : "off") (after a rule switched, return once that account has quota again)")
            print("  Notify           : \(rules.notify ? "on" : "off")")
            print("  Reset reminders  : \(rules.remindResets ? "on" : "off") (an hour before a weekly or model limit resets, or a 5-hour limit that ran out; S8 posts them)")
            if let fableId = try? store.loadFableProfileId(), let active = try? store.loadActiveProfileId(), fableId != active {
                print("  Fable route      : \(fableId) (other Claude models stay on \(active))")
            }
            if profiles.contains(where: { $0.provider == .antigravity }) {
                print("  Antigravity      : never switched by a rule (a switch signs agy in again in the browser); reset reminders apply")
            }
            for provider in Provider.allCases where provider.keepsAccountsInFolders {
                let mine = profiles.filter { $0.provider == provider }
                guard !mine.isEmpty else { continue }
                let label = "Order (\(provider.displayName))".padding(toLength: 17, withPad: " ", startingAt: 0)
                print("  \(label): \(rules.resolvedOrder(profiles: mine).joined(separator: ", "))")
                if let event = store.loadRuleState(provider: provider).lastEvent {
                    print("  Last event       : \(event.message) (\(CSubFormatting.formatAge(since: event.at)))")
                }
            }
            return 0

        case "set":
            guard args.count >= 3 else {
                printError("Usage: csub rules set <threshold|on-out|switch-back|notify|remind|order> <value>")
                return 1
            }
            var rules = store.loadRules()
            let key = args[1], value = args[2]
            switch key {
            case "threshold":
                guard let pct = Double(value.replacingOccurrences(of: "%", with: "")), (50...100).contains(pct) else {
                    printError("threshold must be 50 to 100")
                    return 1
                }
                rules.thresholdPercent = pct
            case "on-out":
                guard let choice = Rules.OnOut(rawValue: value) else {
                    printError("on-out must be best, order or notify")
                    return 1
                }
                rules.onOut = choice
            case "switch-back", "notify", "remind":
                guard ["on", "off"].contains(value) else {
                    printError("\(key) must be on or off")
                    return 1
                }
                switch key {
                case "notify": rules.notify = value == "on"
                case "remind": rules.remindResets = value == "on"
                default: rules.switchBack = value == "on"
                }
            case "order":
                let ids = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                let all = (try? store.loadProfiles().profiles) ?? []
                let known = Set(all.map(\.id))
                if let unknown = ids.first(where: { !known.contains($0) }) {
                    printError(CSubError.profileNotFound(unknown).localizedDescription)
                    return 1
                }
                // The accounts not named keep their places after the named ones, so ordering one
                // tool's accounts leaves the other tool's order as it was.
                rules.order = ids + rules.resolvedOrder(profiles: all).filter { !ids.contains($0) }
            default:
                printError("Unknown rule '\(key)'. Use threshold, on-out, switch-back, notify, remind or order.")
                return 1
            }
            do {
                try store.saveRules(rules)
                return runRules(args: ["show"])
            } catch {
                printError(error.localizedDescription)
                return 1
            }

        case "check":
            do {
                if store.isOff {
                    print(offNotice)
                    return 0
                }
                var acted = false
                for provider in Provider.allCases {
                    // One thing per check: the selected account first, then each pinned account.
                    for _ in 0..<8 {
                        guard let event = try RuleEngine.apply(store: store, provider: provider) else { break }
                        print("\(provider.displayName): \(event.message)")
                        acted = true
                    }
                }
                if !acted {
                    print("Nothing to do: the selected and pinned accounts have quota, or the rules say to stay.")
                }
                return 0
            } catch {
                printError(error.localizedDescription)
                return 1
            }

        default:
            print("""
            Usage:
              csub rules [--json]                       Show the rules
              csub rules set threshold <50-100>         When an account counts as out (% used)
              csub rules set on-out best|order|notify   What happens then
              csub rules set switch-back on|off         Return once the account it left has quota again
              csub rules set notify on|off              Notify when a rule switches or every account is out
              csub rules set remind on|off              Remind an hour before a limit resets
              csub rules set order <id,id,...>          The order for on-out = order, and for Fable sessions
              csub rules check                          Apply the rules now (also runs after every Claude Code turn)
            """)
            return sub == "--help" || sub == "-h" || sub == "help" ? 0 : 1
        }
    }

    // MARK: - skills

    private func runSkills(args: [String]) -> Int32 {
        let catalog = SkillCatalog.load(paths: paths)
        if args.contains("--json") {
            try? printJSON(catalog)
            return 0
        }
        print("Skills every account loads (\(catalog.count))")
        func section(_ title: String, _ skills: [SkillInfo]) {
            guard !skills.isEmpty else { return }
            print("\n\(title) · \(skills.count)")
            for skill in skills {
                print("  \(skill.name.rightPadded(to: 28)) \(skill.summary.prefix(70))")
            }
        }
        section("Personal (~/.claude/skills)", catalog.personal)
        section("Synced from claude.ai", catalog.synced)
        for plugin in catalog.plugins {
            section("Plugin \(plugin.name)\(plugin.enabled ? "" : " (off)")", plugin.skills)
        }
        return 0
    }

    // MARK: - mcp

    private func runMCP(args: [String]) -> Int32 {
        let sub = args.first ?? "list"
        // MCP sign-ins are listed for Claude accounts; OpenAI accounts share ~/.codex/config.toml.
        let profiles = ((try? store.loadProfiles().profiles) ?? []).filter { $0.provider == .claude }
        switch sub {
        case "list", "--json":
            let catalog = MCPCatalog.load(paths: paths, profiles: profiles)
            if args.contains("--json") {
                try? printJSON(catalog)
                return 0
            }
            let mark: [MCPAccountState: String] = [.signedIn: "ok", .needsSignIn: "SIGN IN", .notAdded: "not added", .local: "local"]
            print("MCP servers (sign-ins stay per account; csub never reads them)")
            for server in catalog.servers {
                let kind = server.plugin.map { "plugin \($0)" } ?? server.transport
                let cells = profiles.map { "\($0.id): \(mark[server.states[$0.id] ?? .notAdded] ?? "?")" }.joined(separator: "   ")
                print("  \(server.name.rightPadded(to: 18)) \(kind.rightPadded(to: 14)) \(cells)")
            }
            for profile in profiles {
                let used = catalog.connectors.byProfile[profile.id] ?? []
                let needs = catalog.connectors.needsSignIn[profile.id] ?? []
                print("  claude.ai connectors on \(profile.id): \(used.count)\(needs.isEmpty ? "" : ", needs sign-in: \(needs.joined(separator: ", "))")")
            }
            let pending = profiles.filter { !catalog.needingSignIn(profileId: $0.id).isEmpty }
            for profile in pending {
                print("\nSign in once on \(profile.id): csub mcp login \(profile.id)")
            }
            return 0

        case "login":
            return runMCPLogin(args: Array(args.dropFirst()), profiles: profiles)

        case "add":
            return runMCPAdd(args: Array(args.dropFirst()), profiles: profiles)

        default:
            print("""
            Usage:
              csub mcp [--json]                          Servers and their sign-in state per account
              csub mcp login <account> [server ...]      Sign in once with the official `claude mcp login`
                                                         (default: every server that account still needs)
              csub mcp add <server> --to <account>       Copy a server to an account without its sign-in
            """)
            return sub == "--help" || sub == "-h" || sub == "help" ? 0 : 1
        }
    }

    private func runMCPLogin(args: [String], profiles: [Profile]) -> Int32 {
        guard let query = args.first, let profile = try? store.profile(matching: query) else {
            printError("Usage: csub mcp login <account> [server ...]")
            return 1
        }
        guard let realClaude = ShimInstaller.findRealClaudeBinary(paths: paths) else {
            printError(CSubError.realClaudeNotFound.localizedDescription)
            return 1
        }
        let catalog = MCPCatalog.load(paths: paths, profiles: profiles)
        var names = Array(args.dropFirst())
        if names.isEmpty {
            names = catalog.needingSignIn(profileId: profile.id).map(\.loginName)
                + (catalog.connectors.needsSignIn[profile.id] ?? []).map { "claude.ai \($0)" }
        }
        guard !names.isEmpty else {
            print("\(profile.name) has no MCP server waiting for a sign-in.")
            return 0
        }

        let environment = claudeEnvironment(for: profile)

        var failed: [String] = []
        for (index, name) in names.enumerated() {
            print("\n[\(index + 1)/\(names.count)] Signing \(profile.name) in to \(name)…")
            fflush(stdout)
            guard let status = runInTerminal(realClaude, ["mcp", "login", name], environment: environment) else {
                printError("Could not start \(realClaude).")
                return 1
            }
            if status == 0 {
                try? MCPLogins.record(paths: paths, profileId: profile.id, server: name)
            } else {
                failed.append(name)
            }
        }
        print("")
        if failed.isEmpty {
            print("Done: \(profile.name) is signed in to \(names.count == 1 ? names[0] : "\(names.count) servers"). Switching to it will not ask again.")
            return 0
        }
        print("Not signed in: \(failed.joined(separator: ", ")). Run csub mcp login \(profile.id) to try again.")
        return 1
    }

    private func runMCPAdd(args: [String], profiles: [Profile]) -> Int32 {
        guard let server = args.first, let toIndex = args.firstIndex(of: "--to"), toIndex + 1 < args.count,
              let target = try? store.profile(matching: args[toIndex + 1]) else {
            printError("Usage: csub mcp add <server> --to <account>")
            return 1
        }
        let definition = profiles.lazy.compactMap { profile -> [String: Any]? in
            let dir = URL(fileURLWithPath: profile.configDir, isDirectory: true)
            let file = paths.isDefaultClaudeDir(profile.configDir) ? paths.defaultClaudeJson : dir.appendingPathComponent(".claude.json")
            guard let data = try? Data(contentsOf: file),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return (root["mcpServers"] as? [String: Any])?[server] as? [String: Any]
        }.first
        guard let definition else {
            printError("No account has an MCP server named '\(server)'.")
            return 1
        }
        // Only the shape of the server travels: no env, headers or other fields that can hold secrets.
        let safe = definition.filter { ["type", "url", "command", "args"].contains($0.key) }
        guard let json = try? JSONSerialization.data(withJSONObject: safe, options: [.sortedKeys, .withoutEscapingSlashes]),
              let jsonText = String(data: json, encoding: .utf8),
              let realClaude = ShimInstaller.findRealClaudeBinary(paths: paths) else {
            printError("Could not prepare the server definition.")
            return 1
        }
        let environment = claudeEnvironment(for: target)
        guard runInTerminal(realClaude, ["mcp", "add-json", "--scope", "user", server, jsonText], environment: environment) == 0 else {
            return 1
        }
        let dropped = definition.keys.filter { !safe.keys.contains($0) }.sorted()
        if !dropped.isEmpty {
            print("Not copied: \(dropped.joined(separator: ", ")). Add them on \(target.name) if the server needs them.")
        }
        return 0
    }

    /// The environment that makes the official `claude` act on this account's folder. An account
    /// at ~/.claude runs without CLAUDE_CONFIG_DIR, so HOME says which home that is (it differs
    /// from the user's only under CSUB_HOME, and then must not touch the real ~/.claude.json).
    private func claudeEnvironment(for profile: Profile) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if paths.isDefaultClaudeDir(profile.configDir) {
            environment.removeValue(forKey: "CLAUDE_CONFIG_DIR")
            environment["HOME"] = paths.homeDirectory.path
        } else {
            environment["CLAUDE_CONFIG_DIR"] = profile.configDir
        }
        return environment
    }

    // MARK: - Child processes

    /// Runs the official tool as part of this terminal's foreground job and returns its exit code.
    ///
    /// Not `Process`: Foundation starts children in a process group of their own, which in a
    /// terminal is a background job. The first time such a child switches the keyboard to raw
    /// mode or reads a key (Claude Code does both as it starts) the system stops it, silently,
    /// and the sign-in looks like it does nothing. `posix_spawn` without a new group keeps it in
    /// ours. ^C reaches the whole job: it ends the tool, and csub carries on with the next step.
    private func runInTerminal(_ executable: String, _ arguments: [String], environment: [String: String]) -> Int32? {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGINT)
        sigaddset(&defaults, SIGQUIT)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        let previousInt = signal(SIGINT, SIG_IGN)
        let previousQuit = signal(SIGQUIT, SIG_IGN)
        defer {
            signal(SIGINT, previousInt)
            signal(SIGQUIT, previousQuit)
        }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, nil, &attributes, argv, envp) == 0 else { return nil }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    // MARK: - resolve-dir

    private func runResolveDir(args: [String]) -> Int32 {
        guard let id = args.first, !id.isEmpty else {
            return 1
        }
        if let profile = try? store.profile(matching: id) {
            print(profile.configDir)
            return 0
        }
        return 1
    }

    // MARK: - Helpers

    private func printShimStatus(_ status: ShimInstaller.ShimStatus, showCallerPath: Bool = true) {
        print("Shim path       : \(status.shimPath) (\(status.shimInstalled ? "installed" : "not installed"))")
        print("Real claude     : \(status.realClaudePath ?? "NOT FOUND")")
        let verLabel: String
        if let v = status.claudeVersion {
            verLabel = "\(v) (\(status.supportsRateLimits ? "rate_limits OK >= 2.1.80" : "NEEDS >= 2.1.80"))"
        } else {
            verLabel = "unknown"
        }
        print("Claude version  : \(verLabel)")
        if showCallerPath {
            print("PATH (this shell): \(status.shimFirstOnPath ? "OK (launcher first)" : "launcher NOT ahead of the real claude; a new terminal window picks up the PATH line")")
        }
        if let t3 = status.t3CodeBinaryPath {
            let state = (status.t3CodePointsToShim == true) ? "OK (points to shim)" : "points directly to \(t3) (update to \(status.shimPath))"
            print("T3 Code binary  : \(state)")
        }
    }

    private func preferredCsubExecutablePath() -> String {
        let localBin = paths.homeDirectory.appendingPathComponent(".local/bin/csub").path
        if FileManager.default.isExecutableFile(atPath: localBin) {
            return localBin
        }
        let arg0 = CommandLine.arguments.first ?? "csub"
        if arg0.hasPrefix("/") {
            return URL(fileURLWithPath: arg0).standardizedFileURL.path
        }
        return localBin
    }

    private func isDefaultClaudeDir(_ dir: String) -> Bool {
        CSubPaths.canonicalPath(dir, home: paths.homeDirectory)
            == CSubPaths.canonicalPath(paths.defaultClaudeDir.path, home: paths.homeDirectory)
    }

    private func printJSON<T: Encodable>(_ value: T) throws {
        let data = try CSubJSON.makeEncoder().encode(value)
        if let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    private func printError(_ message: String) {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    }

    private func printHelp() {
        print("""
        csub \(csubVersion) — ToS-safe subscription switcher for Claude Code, Codex (OpenAI) and Antigravity (agy) on macOS

        Usage:
          csub add <name> [--chatgpt | --antigravity] [--display-name <label>] [--dir <path>] [--email <email>] [--copy-mcp] [--no-login] [--set-active]
          csub login <name> [--email <email>]
          csub status [--json] [--threshold <pct>]
          csub best [--fable] [--chatgpt] [--json] [--threshold <pct>] [--exclude-active]
          csub switch <name> [--fable] [--json]     An Antigravity account: signs agy out and in again in the browser
          csub switch --best [--fable] [--chatgpt] [--threshold <pct>] [--json]
          csub switch --clear-fable
          csub remove <name> [--purge]
          csub statusline [--profile <id>] [--chain <cmd>]
          csub setup                 Connect Terminal and T3 Code so a switch applies
          csub off | on              Off: claude and codex start with their own default folders, as before csub (Quit S8 does the same)
          csub rules [set <rule> <value> | check]   What happens when an account runs out
          csub pin <account> [folder]   New sessions in the folder (or a worktree of it) use this account
          csub unpin [folder]        Remove a folder's pin
          csub pins [--json]         Pinned projects, and which account a session here would use
          csub history [account]     This week's use per day and where it is heading
          csub handoff [claude | codex | agy | <account>]   Hand this folder's session to another account or tool
          csub handoff list | show <id> | resume <id>  Earlier handoffs
          csub agents [--all]        This week's Claude Code and Codex sessions, running and finished
          csub refresh [account ...]  Ask Claude Code (official /usage) and agy (agy usage) for current usage
          csub skills [--json]       Skills every account loads
          csub mcp [login <account> | add <server> --to <account>]   MCP servers and sign-ins per account
          csub shim [install | status | uninstall] [--json]
          csub doctor [--json]

        State files (~/.config/csub/, no secrets):
          profiles.json  Registered profiles and CLAUDE_CONFIG_DIR paths
          active         Single-line active profile id
          active-dir     Config folder of the active profile (read by the launcher)
          active-fable(-dir)  Optional Claude account for Fable sessions when active is out of Fable
          active-codex(-dir)  The same for ChatGPT (Codex) accounts
          active-antigravity(-dir)  The Antigravity account agy is signed in as, as last seen
          codex-accounts.json  E-mail and plan the official codex app server reported, per ChatGPT account
          antigravity-accounts.json  Who agy login --status named, and each Antigravity account's Google e-mail and plan
          sessions/      One note per running session: which account it started on
          rules.json     What happens when an account runs out
          rule-state.json  What the rules did last
          mcp-logins.json  MCP sign-ins csub mcp login completed (server names and times only)
          usage.json     Cached 5h / 7d usage from official Claude Code statusLine
          history/       Every usage reading per account, kept two weeks (for the chart and the pace)
          pins, pins-codex  Pinned project folders (read by the launchers)
          off               Present while csub is off
          pin-routes, pin-routes-codex  The account a pinned project uses while its own is out (written by the rules)
          handoffs/      Handoff notes and records (0600: notes quote the transcript, secrets redacted)
        """)
    }
}

let exitCode = CLI().run(arguments: CommandLine.arguments)
exit(exitCode)

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: " ", count: length - count) + self
    }

    func rightPadded(to length: Int) -> String {
        count >= length ? self : self + String(repeating: " ", count: length - count)
    }
}
