import Foundation
import ServiceManagement
import UserNotifications
import Darwin
import CSubCore

/// Watches `~/.config/csub` for atomic file replacements and fires `onChange` on the main queue.
final class ConfigDirectoryWatcher: @unchecked Sendable {
    private let directoryURL: URL
    private let onChange: @Sendable () -> Void
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "com.csub.bar.watcher", qos: .utility)

    init(directoryURL: URL, onChange: @escaping @Sendable () -> Void) {
        self.directoryURL = directoryURL
        self.onChange = onChange
    }

    func start() {
        stop()
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let descriptor = open(directoryURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        self.fd = descriptor

        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: queue
        )
        let callback = self.onChange
        dispatchSource.setEventHandler {
            callback()
        }
        dispatchSource.setCancelHandler {
            close(descriptor)
        }
        self.source = dispatchSource
        dispatchSource.resume()
    }

    func stop() {
        if let source {
            source.cancel()
            self.source = nil
            self.fd = -1
        } else if fd >= 0 {
            close(fd)
            fd = -1
        }
    }

    deinit {
        stop()
    }
}

/// The Switch button on a rule's notification: the user approves each switch (rules ask first).
final class NotificationActions: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let category = "csub.suggestion"
    static let switchAction = "switch"
    static let handoffAction = "handoff"
    static let signInCategory = "csub.signin"
    static let signInAction = "signin"
    /// Called on the main actor with the profile id the notification proposed.
    @MainActor var onSwitch: ((String) -> Void)?
    /// Called on the main actor with the profile id proposed for Fable-only routing.
    @MainActor var onRouteFable: ((String) -> Void)?
    /// Called with the account projects are pinned to, the account proposed for them while that
    /// one is out, and whether only their Fable sessions move.
    @MainActor var onRoutePinned: ((String, String, Bool) -> Void)?
    /// Called with the account that ran out: hand its running work to another account or tool.
    @MainActor var onHandoff: ((String) -> Void)?
    /// Called with an account whose login Claude Code reports gone: sign it in again.
    @MainActor var onSignIn: ((String) -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.signInAction, let profileId = info["signInProfileId"] as? String {
            await MainActor.run { onSignIn?(profileId) }
            return
        }
        if response.actionIdentifier == Self.handoffAction, let outId = info["outProfileId"] as? String {
            await MainActor.run { onHandoff?(outId) }
            return
        }
        guard response.actionIdentifier == Self.switchAction, let profileId = info["profileId"] as? String else { return }
        if let pinnedId = info["pinnedProfileId"] as? String {
            let fable = info["scope"] as? String == "fable"
            await MainActor.run { onRoutePinned?(pinnedId, profileId, fable) }
        } else if info["scope"] as? String == "fable" {
            await MainActor.run { onRouteFable?(profileId) }
        } else {
            await MainActor.run { onSwitch?(profileId) }
        }
    }

    /// The app has no Dock icon and is rarely frontmost; show the banner either way.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// One provider's accounts: who is selected, their limits and the best one to use next.
struct ProviderState {
    var activeProfileId: String?
    /// Separate Claude account for Fable sessions when split-routing is active (always nil for Codex).
    var fableProfileId: String?
    var snapshots: [ProfileSnapshot] = []
    var selection: SelectionResult?

    var activeSnapshot: ProfileSnapshot? { snapshots.first(where: \.isActive) }
    var fableSnapshot: ProfileSnapshot? {
        guard let fableProfileId, fableProfileId != activeProfileId else { return nil }
        return snapshots.first { $0.profile.id == fableProfileId }
    }

    /// The selected account's share left, when it has usage yet.
    var remainingPercent: Double? {
        guard let active = activeSnapshot, active.fiveHour.isKnown || active.sevenDay.isKnown else { return nil }
        return active.remainingHeadroom
    }
}

@MainActor
final class AppModel: ObservableObject {
    /// The provider the Accounts page shows (Pen G10–G12); each keeps its own selected account.
    @Published var provider: Provider {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: "accountsProvider") }
    }
    @Published private(set) var states: [Provider: ProviderState] = [:]
    @Published private(set) var now: Date = Date()
    /// Whether a switch reaches new sessions at all (launcher on PATH, T3 Code, shared folders).
    @Published private(set) var integration: Integration.Status?
    /// Sessions running right now, by profile id. They keep their account until restarted.
    @Published private(set) var runningByProfile: [String: Int] = [:]
    /// The same, without sessions in pinned projects: those stay on their account after a restart.
    @Published private(set) var movableByProfile: [String: Int] = [:]
    /// Folders whose new sessions use one account (Pen G16), both tools.
    @Published private(set) var pins: [ProjectPin] = []
    /// csub is off (`csub off` while S8 runs): the tools start with their own default folders.
    @Published private(set) var isOff = false
    /// What the rules did last per tool: where they moved pinned projects whose account is out.
    @Published private(set) var ruleStates: [Provider: RuleState] = [:]
    /// Claude Code and Codex sessions of the last week, running first, for the Agents tab (Pen
    /// A01). Nil until the tab is opened: they are read then, and kept fresh while the panel is open.
    @Published private(set) var agents: [AgentItem]?
    /// The handoff being made, step by step (Pen G21).
    @Published var handoffProgress: HandoffProgress?
    /// Set by a notification's Hand off… button: the account that ran out.
    @Published var pendingHandoffProfileId: String?
    /// Claude accounts whose reading is being refreshed with the official `/usage` right now.
    @Published private(set) var refreshingReadings: Set<String> = []
    @Published var launchAtLogin: Bool = false
    @Published var statusNotice: String?
    @Published var errorMessage: String?
    @Published private(set) var rules = Rules()
    @Published private(set) var mcp: MCPCatalog?
    /// Height the panel may take on the screen it opens on; set by the status bar controller.
    @Published var availableHeight: CGFloat = 800
    /// Drives the open and close animation; the controller sets it inside `withAnimation`.
    @Published var isPresented = false

    private let store: CSubStore
    private var watcher: ConfigDirectoryWatcher?
    private var refreshTimer: Timer?
    private var noticeDismissWorkItem: DispatchWorkItem?
    /// The last rule event already shown per provider, so a restart does not repeat old notifications.
    private var seenEventIds: [Provider: String] = [:]
    /// OpenAI accounts whose e-mail and plan are being asked from the official app server.
    private var refreshingCodexAccounts: Set<String> = []
    /// Kept here: the notification center holds its delegate weakly.
    private let notificationActions = NotificationActions()
    /// Usage readings per account for the chart, read again after each refresh.
    private var historyCache: [String: [ProfileUsage]] = [:]
    /// OpenAI accounts whose older Codex session logs are being read into the history.
    private var backfillingHistory: Set<String> = []
    /// Reset reminders already posted: "<profile id>|<limit>" to the reset they were for.
    private var sentReminders: [String: Date] = (UserDefaults.standard.dictionary(forKey: "sentResetReminders") as? [String: Date]) ?? [:]
    /// Opens the panel again, for after the folder chooser (set by the status bar controller).
    var reopenPanel: (() -> Void)?
    /// When each account was last asked for a fresh reading, so a failing one is not asked in a loop.
    private var readingAttempts: [String: Date] = [:]
    /// What the Agents tab read from each transcript, the running sessions it last saw, and when.
    private var agentCache = AgentSessions.Cache()
    private var agentPids: Set<Int32> = []
    private var agentsCheckedAt: Date?
    private var readingAgents = false
    /// Claude accounts whose login Claude Code reports gone (`claude auth status`), though their
    /// `.claude.json` still names the account; and when that was last asked.
    private var signedOutClaude: Set<String> = []
    private var loginsCheckedAt: Date?
    private var checkingLogins = false
    /// Who agy is signed in as and each Antigravity account's Google account, as last asked.
    @Published private(set) var agyState = AntigravityState()
    /// `agy` is installed (nil until looked for).
    @Published private(set) var agyFound: Bool?
    /// agy processes running (sessions, editors, remote control): a switch moves them all.
    @Published private(set) var agyRunning = 0
    /// agy is being asked who is signed in, and for that account's quota.
    @Published private(set) var checkingAgy = false
    private var agyCheckedAt: Date?
    /// Refresh was pressed while agy was being asked: ask again, in full, once that is done.
    private var agyRecheckQueued = false
    /// When a Google Cloud account's quota (none) was last asked for.
    private var agyNoQuotaReadAt: Date?

    init(paths: CSubPaths = .live()) {
        self.store = CSubStore(paths: paths)
        self.provider = UserDefaults.standard.string(forKey: "accountsProvider").flatMap(Provider.init(rawValue:)) ?? .claude
        Self.repointLoginItemIfMoved()
        // Opening S8 turns csub on again after "Quit S8".
        try? store.setOff(false)
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        for provider in Provider.allCases {
            seenEventIds[provider] = store.loadRuleState(provider: provider).lastEvent?.id
        }
        // Notifications need the app bundle; a bare build (swift run) has none.
        if Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.setNotificationCategories([
                UNNotificationCategory(
                    identifier: NotificationActions.category,
                    actions: [
                        UNNotificationAction(identifier: NotificationActions.switchAction, title: "Switch", options: []),
                        UNNotificationAction(identifier: NotificationActions.handoffAction, title: "Hand off…", options: []),
                    ],
                    intentIdentifiers: []
                ),
                UNNotificationCategory(
                    identifier: NotificationActions.signInCategory,
                    actions: [UNNotificationAction(identifier: NotificationActions.signInAction, title: "Sign In…", options: [])],
                    intentIdentifiers: []
                ),
            ])
            notificationActions.onSignIn = { [weak self] profileId in self?.signInInTerminal(profileId: profileId) }
            notificationActions.onSwitch = { [weak self] profileId in self?.switchTo(profileId: profileId) }
            notificationActions.onRouteFable = { [weak self] profileId in self?.routeFable(to: profileId) }
            notificationActions.onRoutePinned = { [weak self] pinnedId, profileId, fable in
                self?.routePinnedProjects(of: pinnedId, to: profileId, fable: fable)
            }
            notificationActions.onHandoff = { [weak self] profileId in
                self?.pendingHandoffProfileId = profileId
                self?.reopenPanel?()
            }
            center.delegate = notificationActions
        }
        refresh()
        startWatching()
        startCountdownTimer()
    }

    // MARK: - The provider on the Accounts page

    private var current: ProviderState { states[provider] ?? ProviderState() }
    var activeProfileId: String? { current.activeProfileId }
    var fableProfileId: String? { current.fableProfileId }
    var fableSnapshot: ProfileSnapshot? { current.fableSnapshot }
    var snapshots: [ProfileSnapshot] { current.snapshots }
    var selection: SelectionResult? { current.selection }

    func state(_ provider: Provider) -> ProviderState { states[provider] ?? ProviderState() }

    /// Claude accounts: the Skills and MCP tabs are about Claude Code.
    var claudeProfiles: [Profile] { state(.claude).snapshots.map(\.profile) }

    func profiles(_ provider: Provider) -> [Profile] { state(provider).snapshots.map(\.profile) }

    func profileName(_ id: String) -> String {
        states.values.lazy.flatMap(\.snapshots).first { $0.profile.id == id }?.profile.name ?? id
    }

    /// Accounts other than the selected one (or the active Fable route) that still have sessions
    /// running, outside pinned projects (a restart moves those; pinned ones stay where they are).
    var sessionsOnOtherAccounts: [(name: String, count: Int)] {
        snapshots
            .filter { !$0.isActive && $0.profile.id != fableProfileId }
            .compactMap { snap in movableByProfile[snap.profile.id].map { (snap.profile.name, $0) } }
    }

    func pins(_ provider: Provider) -> [ProjectPin] { pins.filter { $0.provider == provider } }

    /// The account a pinned project's new sessions use now: its own, or the one the rules moved
    /// it to while that is out; and the one for its Fable sessions when that is another.
    func route(of pin: ProjectPin) -> (useId: String, fableId: String?) {
        (ruleStates[pin.provider] ?? RuleState()).pinRoute(for: pin.profileId)
    }

    /// "storefront uses personal (work is out)", for the line under the accounts.
    func pinSummary(_ pin: ProjectPin) -> String {
        let route = route(of: pin)
        if route.useId != pin.profileId {
            return "\(pin.name) uses \(profileName(route.useId)) (\(profileName(pin.profileId)) is out)"
        }
        if let fableId = route.fableId {
            return "\(pin.name) uses \(profileName(pin.profileId)), \(profileName(fableId)) for Fable"
        }
        return "\(pin.name) uses \(profileName(pin.profileId))"
    }

    /// A path as the panel shows it: "~/…" under csub's home folder.
    func tildePath(_ path: String) -> String {
        let home = ProjectPins.realPath(store.paths.homeDirectory.path) ?? store.paths.homeDirectory.path
        let full = ProjectPins.realPath(path) ?? path
        return full.hasPrefix(home + "/") ? "~" + full.dropFirst(home.count) : path
    }

    /// This week's readings of an account, for the chart (Pen G15).
    func history(for profileId: String) -> [ProfileUsage] {
        if let cached = historyCache[profileId] { return cached }
        let readings = UsageHistory.load(profileId: profileId, paths: store.paths, since: Date().addingTimeInterval(-UsagePace.week - 86_400))
        historyCache[profileId] = readings
        return readings
    }

    var activeSnapshot: ProfileSnapshot? {
        current.activeSnapshot
    }

    /// One reading per provider that has a selected account, Claude first (Pen G10: menu bar).
    var menuBarReadings: [(provider: Provider, snapshot: ProfileSnapshot, remaining: Double?)] {
        Provider.allCases.compactMap { provider in
            let state = state(provider)
            return state.activeSnapshot.map { (provider, $0, state.remainingPercent) }
        }
    }

    var bestSnapshot: ProfileSnapshot? {
        guard let bestId = selection?.selectedProfileId else { return nil }
        return snapshots.first(where: { $0.profile.id == bestId })
    }

    var duplicateEmails: Set<String> {
        var counts: [String: Int] = [:]
        for snap in snapshots {
            if let email = snap.accountEmail?.lowercased(), !email.isEmpty {
                counts[email, default: 0] += 1
            }
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    func isDuplicateAccount(_ snapshot: ProfileSnapshot) -> Bool {
        guard let email = snapshot.accountEmail?.lowercased(), !email.isEmpty else { return false }
        return duplicateEmails.contains(email)
    }

    /// The other accounts signed in to the same login as this one. csub cannot tell which of them
    /// was signed in by mistake, so each row names the login and the others; the one whose name
    /// does not fit the e-mail is the one to sign in again.
    func accountsSharingLogin(with snapshot: ProfileSnapshot) -> [String] {
        guard let email = snapshot.accountEmail?.lowercased(), !email.isEmpty else { return [] }
        return snapshots.filter { $0.profile.id != snapshot.profile.id && $0.accountEmail?.lowercased() == email }.map(\.profile.name)
    }

    /// Never for Antigravity: S8 does not move agy between Google accounts to get around a limit.
    var canSwitchToBest: Bool {
        guard provider.keepsAccountsInFolders, let bestId = selection?.selectedProfileId else { return false }
        return bestId != activeProfileId
    }

    func refresh() {
        now = Date()
        rules = store.loadRules()
        isOff = store.isOff
        // The status line applies the Claude rules after each turn; this covers windows that
        // reset while no session is running, OpenAI accounts, and the app being the only thing open.
        for provider in Provider.allCases {
            do {
                try RuleEngine.apply(store: store, provider: provider, now: now, signedOut: provider == .claude ? signedOutClaude : [])
            } catch {
                errorMessage = error.localizedDescription
            }
            announceRuleEvent(provider)
        }
        do {
            var next: [Provider: ProviderState] = [:]
            let rawFableId = try? store.loadFableProfileId()
            for provider in Provider.allCases {
                let result = try store.status(provider: provider, now: now, thresholdPercent: rules.thresholdPercent,
                                              signedOut: provider == .claude ? signedOutClaude : [])
                let effectiveFable: String? = (provider == .claude && rawFableId != nil && rawFableId != result.activeProfileId && result.snapshots.contains { $0.profile.id == rawFableId }) ? rawFableId : nil
                next[provider] = ProviderState(activeProfileId: result.activeProfileId, fableProfileId: effectiveFable, snapshots: result.snapshots, selection: result.selection)
            }
            states = next
            historyCache = [:]
            integration = Integration.status(paths: store.paths, profiles: try store.loadProfiles().profiles)
            agyState = AntigravityAccounts.load(paths: store.paths)
            let sessions = SessionRegistry.running(paths: store.paths)
            runningByProfile = sessions.reduce(into: [:]) { $0[$1.profileId, default: 0] += 1 }
            movableByProfile = sessions.filter { !$0.isPinned }.reduce(into: [:]) { $0[$1.profileId, default: 0] += 1 }
            pins = ProjectPins.loadAll(paths: store.paths)
            ruleStates = Dictionary(uniqueKeysWithValues: Provider.allCases.map { ($0, store.loadRuleState(provider: $0)) })
            if agents != nil, isPresented { refreshAgents(sessions) }
            if mcp != nil {
                mcp = MCPCatalog.load(paths: store.paths, profiles: claudeProfiles)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        refreshCodexAccountsIfNeeded()
        backfillCodexHistoryIfNeeded()
        postResetReminders()
        refreshStaleReadings()
        checkLoginsIfDue()
        checkAgyIfDue()
    }

    /// Asks the official agy who it is signed in as (`agy login --status`) and, when that is one of
    /// the Antigravity accounts, its quota (`agy usage --json`, uses no model quota): every five
    /// minutes, every minute while the panel is open, and at once on Refresh. agy keeps no usage
    /// on disk to read instead.
    private func checkAgyIfDue(force: Bool = false) {
        guard !profiles(.antigravity).isEmpty || provider == .antigravity else { return }
        if checkingAgy {
            if force { agyRecheckQueued = true }
            return
        }
        let interval: TimeInterval = isPresented ? 60 : 300
        guard force || agyCheckedAt.map({ Date().timeIntervalSince($0) >= interval }) ?? true else { return }
        checkingAgy = true
        agyCheckedAt = Date()
        let store = self.store
        let active = state(.antigravity).activeSnapshot
        // A Google Cloud project has no quota to read: asked again every half hour, or on Refresh.
        let noQuota = active.flatMap { agyState.accounts[$0.profile.id]?.hasNoQuota } == true
        let stale = active?.lastUpdatedAt.map { Date().timeIntervalSince($0) >= 120 } ?? true
        let noQuotaDue = agyNoQuotaReadAt.map { Date().timeIntervalSince($0) >= 1800 } ?? true
        let readUsage = force || (stale && (!noQuota || noQuotaDue))
        if readUsage, noQuota { agyNoQuotaReadAt = Date() }
        Task.detached(priority: .utility) {
            let binary = AntigravityCLI.findBinary(paths: store.paths)
            if let binary {
                AntigravitySync.refresh(store: store, binary: binary, readUsage: readUsage)
            }
            let running = binary == nil ? 0 : AntigravityCLI.runningCount()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.checkingAgy = false
                // The next check counts from now: a slow agy is not asked again back to back.
                self.agyCheckedAt = Date()
                // A fixture home shows what it holds: agy is not missing there, only not asked.
                self.agyFound = binary != nil ? true : AntigravityCLI.isFixture() ? nil : false
                self.agyRunning = running
                if self.agyRecheckQueued {
                    self.agyRecheckQueued = false
                    self.checkAgyIfDue(force: true)
                }
                self.refresh()
            }
        }
    }

    /// The Google account an Antigravity account signs in as, when it signed in once.
    func agyEmail(_ profileId: String) -> String? { agyState.accounts[profileId]?.email }

    /// agy is signed in as a Google account none of the Antigravity accounts use.
    var agyUnknownSignIn: String? {
        guard let email = agyState.signedInEmail, state(.antigravity).activeProfileId == nil else { return nil }
        return email
    }

    /// Asks Claude Code whether each Claude account's login still works: every five minutes, every
    /// minute while the panel is open, and every 30 seconds while one is signed out (so its row
    /// clears soon after it is signed in again). When Anthropic stops renewing a login,
    /// `.claude.json` still names the account, so without this it looks fine while every session
    /// on it fails.
    private func checkLoginsIfDue() {
        let interval: TimeInterval = !signedOutClaude.isEmpty ? 30 : isPresented ? 60 : 300
        guard !checkingLogins, loginsCheckedAt.map({ now.timeIntervalSince($0) >= interval }) ?? true else { return }
        checkingLogins = true
        loginsCheckedAt = now
        let profiles = claudeProfiles
        let paths = store.paths
        Task.detached(priority: .utility) {
            let out = ClaudeLogin.signedOut(profiles, paths: paths)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.checkingLogins = false
                guard out != self.signedOutClaude else { return }
                let newly = out.subtracting(self.signedOutClaude)
                self.signedOutClaude = out
                self.refresh()
                self.announceSignedOut(newly)
            }
        }
    }

    /// One notice per account that lost its login, with a Sign In action that opens the official
    /// sign-in for that account's own folder (`csub login <id>`), never whichever one is selected.
    private func announceSignedOut(_ ids: Set<String>) {
        for id in ids.sorted() {
            let pinned = pins.filter { $0.profileId == id && $0.provider == .claude }.map(\.name)
            let fails = id == state(.claude).activeProfileId ? "New Claude Code sessions fail"
                : pinned.isEmpty ? "Claude Code sessions on it fail" : "Claude Code sessions in \(pinned.joined(separator: ", ")) fail"
            let message = "\(id) is signed out. \(fails) until it is signed in again."
            showNotice(message)
            guard rules.notify, Bundle.main.bundleIdentifier != nil else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(id) is signed out"
            content.body = "\(fails) until it is signed in again."
            content.categoryIdentifier = NotificationActions.signInCategory
            content.userInfo = ["signInProfileId": id]
            let request = UNNotificationRequest(identifier: "signed-out-\(id)-\(Int(now.timeIntervalSince1970))", content: content, trigger: nil)
            Task {
                let center = UNUserNotificationCenter.current()
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
                try? await center.add(request)
            }
        }
    }

    /// The Refresh button: ask Claude Code for every Claude account's usage, not only stale ones,
    /// and agy for the signed-in Antigravity account's.
    func refreshReadings() {
        refreshStaleReadings(everyAccount: true)
        checkAgyIfDue(force: true)
    }

    /// A session in T3 Code does not always make Claude Code save a fresh reading for its account
    /// (a pinned session ran 35 minutes on a reading 4.5 hours old). For an account with a session
    /// running and a reading older than ten minutes, run the official `claude -p /usage` off the
    /// main thread; Claude Code saves the reading and the next `refresh` shows it.
    private func refreshStaleReadings(everyAccount: Bool = false) {
        let due = UsageRefresher.due(
            snapshots: state(.claude).snapshots, runningByProfile: runningByProfile,
            lastAttempt: readingAttempts, now: now, everyAccount: everyAccount
        ).filter { !refreshingReadings.contains($0.id) }
        guard !due.isEmpty else { return }
        let paths = store.paths
        for profile in due {
            readingAttempts[profile.id] = now
            refreshingReadings.insert(profile.id)
        }
        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for profile in due {
                    group.addTask { UsageRefresher.refresh(profile, paths: paths) }
                }
            }
            await MainActor.run { [weak self] in
                due.forEach { self?.refreshingReadings.remove($0.id) }
                self?.refresh()
            }
        }
    }

    /// Reads the older Codex session logs of an OpenAI account into its history once, off the
    /// main thread: they hold its readings from before csub kept any.
    private func backfillCodexHistoryIfNeeded() {
        let paths = store.paths
        let pending = profiles(.codex).filter {
            !backfillingHistory.contains($0.id) && !UsageHistory.isBackfilled(profileId: $0.id, paths: paths)
        }
        guard !pending.isEmpty else { return }
        pending.forEach { backfillingHistory.insert($0.id) }
        Task.detached(priority: .background) {
            let now = Date()
            for profile in pending {
                let home = URL(fileURLWithPath: profile.configDir, isDirectory: true)
                let readings = CodexUsage.readings(codexHome: home, since: now.addingTimeInterval(-UsageHistory.retention))
                UsageHistory.backfill(readings, profileId: profile.id, paths: paths, now: now)
            }
            await MainActor.run { [weak self] in
                pending.forEach { self?.backfillingHistory.remove($0.id) }
                self?.historyCache = [:]
                self?.objectWillChange.send()
            }
        }
    }

    /// "personal: weekly limit resets in 1h" (Pen G17), once per reset and account.
    private func postResetReminders() {
        guard rules.remindResets, Bundle.main.bundleIdentifier != nil else { return }
        let snapshots = Provider.allCases.flatMap { state($0).snapshots }
        let due = ResetReminders.unsent(
            ResetReminders.due(snapshots: snapshots, now: now, thresholdPercent: rules.thresholdPercent),
            sent: sentReminders
        )
        guard !due.isEmpty else { return }
        for reminder in due {
            sentReminders[reminder.key] = reminder.resetsAt
        }
        // Forget resets that are long past.
        sentReminders = sentReminders.filter { $0.value > now.addingTimeInterval(-7 * 86_400) }
        UserDefaults.standard.set(sentReminders, forKey: "sentResetReminders")
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            for reminder in due {
                let content = UNMutableNotificationContent()
                content.title = reminder.title
                content.body = reminder.body
                content.threadIdentifier = "csub.reset"
                try? await center.add(UNNotificationRequest(identifier: "\(reminder.key)|\(Int(reminder.resetsAt.timeIntervalSince1970))", content: content, trigger: nil))
            }
        }
    }

    // MARK: - Handoff

    /// Reads the sessions for the Agents tab, when it is opened or the panel opens on it.
    func loadAgents() {
        refreshAgents(SessionRegistry.running(paths: store.paths), maxAge: 10)
    }

    /// Lists the sessions off the main thread (transcripts are large): when the running sessions
    /// change, or the list is older than `maxAge` seconds.
    private func refreshAgents(_ sessions: [RunningSession], maxAge: TimeInterval = 20) {
        let pids = Set(sessions.map(\.pid))
        if agents != nil, pids == agentPids, let at = agentsCheckedAt, Date().timeIntervalSince(at) < maxAge { return }
        guard !readingAgents else { return }
        readingAgents = true
        agentPids = pids
        agentsCheckedAt = Date()
        let paths = store.paths
        let profiles = Provider.allCases.flatMap { self.profiles($0) }
        let known = agentCache
        Task.detached(priority: .userInitiated) {
            var cache = known
            let list = AgentSessions.list(profiles: profiles, running: sessions, paths: paths, cache: &cache)
            let handoffs = HandoffStore.list(paths: paths, limit: 200)
            let items = list.map { agent in
                AgentItem(agent: agent,
                          profile: agent.session.profileId.flatMap { id in profiles.first { $0.id == id } },
                          handoff: handoffs.first { $0.fromTool == agent.session.tool && $0.fromSessionId == agent.session.sessionId })
            }
            let read = cache
            await MainActor.run { [weak self] in
                self?.agentCache = read
                self?.agents = items
                self?.readingAgents = false
            }
        }
    }

    func handoffTargets(for item: AgentItem) -> [HandoffTarget] {
        HandoffTargets.options(for: item.session, sourceProfileId: item.profile?.id, store: store, now: now)
    }

    /// Makes the handoff off the main thread, step by step, then opens the receiving tool in Terminal.
    func startHandoff(_ source: AgentItem, to target: HandoffTarget, note: HandoffRecord.NoteKind, snapshot: Bool) {
        guard handoffProgress?.isRunning != true else { return }
        let store = self.store
        let request = HandoffBuilder.Request(session: source.session, sourceProfile: source.profile, target: target.profile,
                                             note: target.note == .resume ? .resume : note, snapshot: snapshot)
        handoffProgress = HandoffProgress(source: source, target: target, note: request.note, snapshot: snapshot)
        Task.detached(priority: .userInitiated) {
            do {
                let record = try HandoffBuilder.run(request, store: store) { step in
                    Task { @MainActor [weak self] in self?.handoffProgress?.apply(step) }
                }
                await MainActor.run { [weak self] in
                    self?.handoffProgress?.record = record
                    self?.handoffProgress?.opening = .now
                }
                try TerminalLauncher.launchHandoff(record, paths: store.paths)
                await MainActor.run { [weak self] in
                    self?.handoffProgress?.opening = .done
                    // The session's row now says where it went.
                    self?.agentsCheckedAt = nil
                    self?.refresh()
                }
            } catch {
                await MainActor.run { [weak self] in self?.handoffProgress?.error = error.localizedDescription }
            }
        }
    }

    /// Starts the receiver of an earlier handoff again.
    func resumeHandoff(_ record: HandoffRecord) {
        do {
            try TerminalLauncher.launchHandoff(record, paths: store.paths)
            showNotice("Opening \(record.toTool.toolName) in Terminal")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func handoffNoteURL(_ record: HandoffRecord) -> URL { HandoffStore.noteURL(record, paths: store.paths) }

    func handoffPrompt(_ record: HandoffRecord) -> String {
        HandoffNote.prompt(record: record, note: HandoffStore.note(record, paths: store.paths) ?? "", paths: store.paths)
    }

    // MARK: - Project pins

    func pin(folder: String, to profileId: String) {
        do {
            guard let profile = try store.profile(matching: profileId) else { throw CSubError.profileNotFound(profileId) }
            let pin = try ProjectPins.pin(folder: folder, to: profile, paths: store.paths)
            refresh()
            showNotice("\(pin.name) now uses \(profile.name)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func unpin(_ pin: ProjectPin) {
        do {
            try ProjectPins.unpin(folder: pin.folder, provider: pin.provider, paths: store.paths)
            refresh()
            showNotice("\(pin.name) follows the selected account again")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// "Switch" on a notification about pinned projects whose account ran out: they use the
    /// proposed account until their own has quota again (with `fable`, their Fable sessions do).
    func routePinnedProjects(of pinnedId: String, to profileId: String, fable: Bool) {
        do {
            try store.routePinnedProjects(of: pinnedId, to: profileId, fable: fable)
            refresh()
            let projects = ProjectPins.label(pins.filter { $0.profileId == pinnedId })
            showNotice("\(fable ? "Fable sessions" : "New sessions") in \(projects) now use \(profileName(profileId))")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Asks the official `codex app-server` for the e-mail and plan of OpenAI accounts signed in
    /// since the last check, off the main thread; `refresh` shows the answer.
    private func refreshCodexAccountsIfNeeded() {
        let paths = store.paths
        let stale = profiles(.codex).filter {
            !refreshingCodexAccounts.contains($0.id) && CodexAccounts.inspect(profile: $0, paths: paths).needsRefresh
        }
        guard !stale.isEmpty, let codex = ShimInstaller.findRealCodexBinary(paths: paths) else { return }
        stale.forEach { refreshingCodexAccounts.insert($0.id) }
        Task.detached(priority: .utility) {
            for profile in stale {
                CodexAccounts.refresh(profile: profile, paths: paths, codexBinary: codex)
            }
            await MainActor.run { [weak self] in
                stale.forEach { self?.refreshingCodexAccounts.remove($0.id) }
                self?.refresh()
            }
        }
    }

    /// Skills and MCP servers are read when their page is opened, then kept fresh by `refresh`.
    func loadCatalogs() {
        mcp = MCPCatalog.load(paths: store.paths, profiles: claudeProfiles)
    }

    // MARK: - Rules

    func updateRules(_ change: (inout Rules) -> Void) {
        var next = rules
        change(&next)
        do {
            try store.saveRules(next)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Moves an account to `index` in its provider's order; the other provider's places stay.
    func moveInOrder(_ profileId: String, to index: Int, provider: Provider) {
        let mine = Set(profiles(provider).map(\.id))
        let all = Provider.allCases.flatMap { profiles($0) }
        updateRules { rules in
            var full = rules.resolvedOrder(profiles: all)
            var sub = full.filter { mine.contains($0) }
            guard let from = sub.firstIndex(of: profileId) else { return }
            sub.remove(at: from)
            sub.insert(profileId, at: min(max(index, 0), sub.count))
            var next = sub.makeIterator()
            full = full.map { mine.contains($0) ? (next.next() ?? $0) : $0 }
            rules.order = full
        }
    }

    private func announceRuleEvent(_ provider: Provider) {
        guard let event = store.loadRuleState(provider: provider).lastEvent, event.id != seenEventIds[provider] else { return }
        seenEventIds[provider] = event.id
        showNotice(event.message)
        // Notifications need the app bundle; a bare build (swift run) only shows the toast.
        guard rules.notify, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        switch event.kind {
        case .allOut: content.title = "Every \(provider.displayName) account is out"
        case .allFableOut: content.title = "Every \(provider.displayName) account is out of Fable"
        default: content.title = "\(provider.displayName) subscription"
        }
        content.body = event.message
        if let suggested = event.suggestedProfileId {
            // "Switch" on the notification approves the switch or Fable route the rule proposes.
            content.categoryIdentifier = NotificationActions.category
            var info: [String: String] = ["profileId": suggested, "outProfileId": event.profileId ?? ""]
            if event.kind == .fableRanOut {
                info["scope"] = "fable"
            }
            // About pinned projects: "Switch" moves those, not the selected account.
            if let pinnedId = event.pinnedProfileId {
                info["pinnedProfileId"] = pinnedId
            }
            content.userInfo = info
        }
        let request = UNNotificationRequest(identifier: event.id, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    // MARK: - MCP

    /// Opens Terminal running the official `claude mcp login` for this account (`csub mcp login`).
    func signInMCP(profileId: String, servers: [String] = []) {
        do {
            try TerminalLauncher.launchMCPLogin(profileId: profileId, servers: servers, paths: store.paths)
            showNotice("Sign in to the servers in your browser")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Copies a server to an account with the official `claude mcp add-json` (no sign-in, no env).
    func addMCP(server: String, to profileId: String) {
        let csub = TerminalLauncher.resolveCsubPath(paths: store.paths)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: csub)
        process.arguments = ["mcp", "add", server, "--to", profileId]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if process.terminationStatus == 0 {
            loadCatalogs()
            showNotice("Added \(server) to \(profileName(profileId))")
        } else {
            let text = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            errorMessage = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Could not add \(server)." : text
        }
    }

    /// "Quit S8": turns csub off first, so everything is back to the tools' own defaults at once:
    /// new `claude` and `codex` sessions use their default folders and no rule runs. Nothing is
    /// removed; opening S8 again restores the selection, the pins and the rules.
    func turnOff() {
        try? store.setOff(true)
    }

    func turnOn() {
        do {
            try store.setOff(false)
            refresh()
            showNotice("S8 is on. New sessions follow your choice.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Wires Terminal, T3 Code and the account folders so a switch applies (`csub setup`).
    func connect() {
        do {
            try Integration.connect(store: store, csubExecutablePath: TerminalLauncher.resolveCsubPath(paths: store.paths))
            refresh()
            if integration?.isConnected == true {
                showNotice("Connected. New sessions follow your choice.")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func switchTo(profileId: String) {
        // agy has one sign-in for the Mac: using another account signs it in again, in Terminal
        // and the browser (`csub login`), where it asks first while agy sessions are running.
        if profiles(.antigravity).contains(where: { $0.id == profileId }) {
            signInInTerminal(profileId: profileId)
            return
        }
        do {
            let outcome = try store.switchToProfile(query: profileId)
            refresh()
            if outcome.switched {
                showNotice("New sessions now use \(outcome.activeProfileName)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func switchToBest() {
        do {
            let outcome = try store.switchToBest(provider: provider, now: Date())
            refresh()
            if outcome.switched {
                showNotice("New sessions now use \(outcome.activeProfileName)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func routeFable(to profileId: String) {
        do {
            let outcome = try store.switchFableToProfile(query: profileId)
            refresh()
            if outcome.activeProfileId == state(.claude).activeProfileId {
                showNotice("Fable sessions now follow \(outcome.activeProfileName)")
            } else {
                showNotice("New Fable sessions now use \(outcome.activeProfileName)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearFableRoute() {
        do {
            try store.clearFableRoute()
            refresh()
            if let active = state(.claude).activeSnapshot {
                showNotice("Fable sessions now follow \(active.profile.name)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// `useCurrentSignIn`: an Antigravity account that is the Google account agy is signed in as.
    func addSubscriptionInTerminal(name: String, copyMCP: Bool, useCurrentSignIn: Bool = false) -> Bool {
        do {
            try TerminalLauncher.launchAddProfile(name: name, provider: provider, copyMCP: copyMCP && provider == .claude,
                                                  useCurrentSignIn: useCurrentSignIn && provider == .antigravity, paths: store.paths)
            showNotice(useCurrentSignIn && provider == .antigravity ? "Adding the account agy is signed in as…" : "Opening the browser to sign in…")
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func signInInTerminal(profileId: String) {
        do {
            try TerminalLauncher.launchLogin(profileId: profileId, paths: store.paths)
            if profiles(.antigravity).contains(where: { $0.id == profileId }) {
                let who = agyEmail(profileId) ?? profileName(profileId)
                showNotice("In Terminal: agy signs out, then pick \(who) in the browser")
            } else {
                showNotice("Opening the browser to sign in to \(profileId)…")
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeProfile(profileId: String) {
        do {
            let outcome = try store.removeProfile(query: profileId, purgeDirectory: false)
            refresh()
            showNotice("Removed \(outcome.removed.name). Its folder stays on disk.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The login item remembers where the app was when it was turned on. After a rename (CSubBar.app,
    /// then Baton.app, now S8.app) or any move within /Applications it would start a copy that is gone, so the
    /// installed copy registers itself again once. Copies run from elsewhere (dist/ for checks)
    /// never touch it.
    private static func repointLoginItemIfMoved() {
        let key = "loginItemAppPath"
        let here = Bundle.main.bundlePath
        guard Bundle.main.bundleIdentifier != nil, here.hasPrefix("/Applications/"),
              UserDefaults.standard.string(forKey: key) != here else { return }
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
            try? SMAppService.mainApp.register()
        }
        UserDefaults.standard.set(here, forKey: key)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorMessage = nil
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorMessage = "Launch at Login requires S8.app installed in /Applications (\(error.localizedDescription))."
        }
    }

    private func showNotice(_ message: String) {
        statusNotice = message
        noticeDismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.statusNotice = nil
        }
        noticeDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    private func startWatching() {
        let dirWatcher = ConfigDirectoryWatcher(directoryURL: store.paths.configDir) { [weak self] in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        dirWatcher.start()
        self.watcher = dirWatcher
    }

    private func startCountdownTimer() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }
}
