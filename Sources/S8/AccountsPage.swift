import SwiftUI
import AppKit
import CSubCore

/// The Accounts tab (Pen boards G01–G05, G10–G12): Claude or OpenAI, the account to use for new
/// sessions, its limits, the best next account, and adding an account.
struct AccountsPage: View {
    @ObservedObject var model: AppModel
    @State private var showingAddForm = false
    @State private var newProfileName = ""
    @State private var copyMCPOnAdd = true
    /// The account whose limits are shown, when it is not the selected one (Pen G13). Looking
    /// never switches: the circle on the left or the Use button does.
    @State private var viewedId: String?
    /// Edit mode: each row's circle becomes a remove button; `removingId` is the row asking to
    /// confirm. Asked on the row, not in an alert: the panel never becomes the active window.
    @State private var isEditing = false
    @State private var removingId: String?
    @FocusState private var isNameFieldFocused: Bool
    @Namespace private var selectionCapsule

    private var provider: Provider { model.provider }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProviderSwitch(selection: $model.provider) { model.state($0).remainingPercent }

            if model.isOff {
                Callout(
                    icon: "power",
                    tint: Tint.orange,
                    title: "S8 is off",
                    message: "New \(provider.toolName) sessions start with its own default account, and no rule runs.",
                    actionTitle: "Turn On",
                    action: { model.turnOn() }
                )
            }

            if let integration = model.integration, !integration.isConnected(for: provider), !model.snapshots.isEmpty {
                Callout(
                    icon: "exclamationmark.triangle.fill",
                    tint: Tint.orange,
                    title: "Switching is not connected",
                    message: integration.problems(for: provider).joined(separator: " ") + " New sessions stay on the old account until this is fixed.",
                    actionTitle: "Connect",
                    action: { model.connect() }
                )
            }

            if model.snapshots.isEmpty {
                emptyState
            } else {
                accountsSection
            }

            if showingAddForm {
                addAccountSection
            } else if !model.snapshots.isEmpty {
                if let shown = shownSnapshot, shown.isSignedIn {
                    limitsSection(for: shown)
                    historyFootnote(for: shown)
                }
                if let shown = shownSnapshot, !shown.isActive, shown.isSignedIn {
                    useViewedAccount(shown)
                } else {
                    switchToBest
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: model.activeProfileId)
        .animation(.snappy(duration: 0.28), value: showingAddForm)
        .animation(.snappy(duration: 0.25), value: isEditing)
        .animation(.snappy(duration: 0.25), value: removingId)
        .onChange(of: model.provider) {
            showingAddForm = false
            newProfileName = ""
            viewedId = nil
            stopEditing()
        }
        .onChange(of: model.activeProfileId) { viewedId = nil }
        .onChange(of: model.isPresented) {
            if !model.isPresented {
                viewedId = nil
                stopEditing()
            }
        }
    }

    /// The account the limits are shown for: the one being looked at, else the selected one.
    private var shownSnapshot: ProfileSnapshot? {
        viewedId.flatMap { id in model.snapshots.first { $0.profile.id == id } } ?? model.activeSnapshot
    }

    // MARK: - Accounts (single choice)

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                SectionLabel(provider == .claude ? "Use for new Claude sessions" : "Use for new Codex sessions")
                Button(isEditing ? "Done" : "Edit") {
                    if isEditing { stopEditing() } else { startEditing() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Tint.accentText)
                .padding(.trailing, 10)
                .help(isEditing ? "Done removing accounts" : "Remove accounts")
                .accessibilityLabel(isEditing ? "Done editing accounts" : "Edit accounts")
            }

            LayerGroup {
                VStack(spacing: 2) {
                    ForEach(model.snapshots) { snapshot in
                        let isFableRoute = provider == .claude && model.fableProfileId == snapshot.profile.id && !snapshot.isActive
                        AccountRow(
                            snapshot: snapshot,
                            isFableRoute: isFableRoute,
                            sharesLoginWith: model.accountsSharingLogin(with: snapshot),
                            isViewed: !snapshot.isActive && viewedId == snapshot.profile.id,
                            running: model.runningByProfile[snapshot.profile.id] ?? 0,
                            capsule: selectionCapsule,
                            isEditing: isEditing,
                            isRemoving: removingId == snapshot.profile.id,
                            onView: {
                                if isEditing {
                                    removingId = nil
                                } else if snapshot.isSignedIn {
                                    withAnimation(.snappy(duration: 0.25)) {
                                        viewedId = snapshot.isActive || viewedId == snapshot.profile.id ? nil : snapshot.profile.id
                                    }
                                } else {
                                    model.signInInTerminal(profileId: snapshot.profile.id)
                                }
                            },
                            onUse: {
                                if snapshot.isSignedIn {
                                    model.switchTo(profileId: snapshot.profile.id)
                                } else {
                                    model.signInInTerminal(profileId: snapshot.profile.id)
                                }
                            },
                            onUseForFable: {
                                if snapshot.isSignedIn {
                                    model.routeFable(to: snapshot.profile.id)
                                }
                            },
                            onClearFableRoute: { model.clearFableRoute() },
                            onSignIn: { model.signInInTerminal(profileId: snapshot.profile.id) },
                            onAskRemove: {
                                if !isEditing { startEditing() }
                                removingId = removingId == snapshot.profile.id ? nil : snapshot.profile.id
                            },
                            onRemove: {
                                removingId = nil
                                model.removeProfile(profileId: snapshot.profile.id)
                                if model.snapshots.isEmpty { stopEditing() }
                            }
                        )
                    }

                    if !isEditing {
                    Button {
                        showingAddForm.toggle()
                        if showingAddForm {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { isNameFieldFocused = true }
                        } else {
                            newProfileName = ""
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: showingAddForm ? "minus" : "plus")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Tint.accentInk)
                                .frame(width: 22, height: 22)
                                .background(Tint.accent, in: Circle())
                            Text(showingAddForm ? "Cancel" : "Add Account")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Tint.accentText)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 46)
                    }
                    .buttonStyle(RowButtonStyle(cornerRadius: Metric.rowRadius))
                    .accessibilityLabel(showingAddForm ? "Cancel adding an account" : "Add Account")
                    }
                }
                .padding(4)
            }

            (isEditing ? removalNote : accountsFooter)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
        }
    }

    private func startEditing() {
        isEditing = true
        removingId = nil
        showingAddForm = false
        newProfileName = ""
    }

    private func stopEditing() {
        isEditing = false
        removingId = nil
    }

    /// Under the list in edit mode: what removing does (`CSubStore.removeProfile`). The account
    /// leaves csub and S8; its folder and sign-in stay, so it can be added back.
    private var removalNote: Text {
        guard let id = removingId, let snapshot = model.snapshots.first(where: { $0.profile.id == id }) else {
            return Text("Removing an account leaves its folder and sign-in on disk.")
        }
        let profile = snapshot.profile
        let folder = model.tildePath(profile.configDir)
        let isOwnFolder = URL(fileURLWithPath: profile.configDir).deletingLastPathComponent().lastPathComponent.hasSuffix("-profiles")
            && URL(fileURLWithPath: profile.configDir).lastPathComponent == profile.id
        var parts = ["Remove \(profile.name)? Its folder \(folder) and its sign-in stay on disk; "
            + (isOwnFolder ? "adding \(profile.id) again brings it back."
                : "csub add \(profile.id)\(profile.provider == .codex ? " --chatgpt" : "") --dir \(folder) brings it back.")]
        let pinned = model.pins(provider).filter { $0.profileId == id }.map(\.name)
        if !pinned.isEmpty {
            parts.append("\(pinned.joined(separator: ", ")) \(pinned.count == 1 ? "is" : "are") no longer pinned to it.")
        }
        if snapshot.isActive, model.snapshots.count > 1 {
            parts.append("New sessions move to another account.")
        }
        let running = model.runningByProfile[id] ?? 0
        if running > 0 {
            parts.append(running == 1 ? "Its running session keeps running." : "Its \(running) running sessions keep running.")
        }
        return Text(parts.joined(separator: " "))
    }

    /// The line under the list (Pen R01): which account new sessions use and which projects are
    /// pinned elsewhere; then only what needs attention.
    private var accountsFooter: Text {
        guard let active = model.activeSnapshot else {
            return Text("Choose the account \(provider.toolName) starts new sessions with.")
        }
        let name = Text(active.profile.name).fontWeight(.semibold).foregroundStyle(.primary)
        let fablePart: Text = {
            guard provider == .claude, let fable = model.fableSnapshot else { return Text("") }
            let fableName = Text(fable.profile.name).fontWeight(.semibold).foregroundStyle(.primary)
            return Text("  ·  Fable uses \(fableName)")
        }()
        let exceptions = model.pins(provider)
            .filter { pin in
                let route = model.route(of: pin)
                return route.useId != active.profile.id || route.fableId != nil
            }
            .map(model.pinSummary)
        let pinned = exceptions.isEmpty ? Text("") : Text("  ·  \(Image(systemName: "pin.fill")) \(exceptions.joined(separator: ", "))")
        var text = Text("New sessions use \(name)\(fablePart)\(pinned)")
        let others = model.sessionsOnOtherAccounts
        if !others.isEmpty {
            let list = others.map { "\($0.count) on \($0.name)" }.joined(separator: ", ")
            let runningNote = Text("Still running: \(list). Restart those to move them.")
                .fontWeight(.medium)
                .foregroundStyle(Tint.orange)
            text = Text("\(text)\n\(runningNote)")
        }
        // T3 Code can run its own Codex, installed and signed in by T3 Code: no launcher reaches it.
        if provider == .codex, !(model.integration?.t3CodexManagedInstances.isEmpty ?? true) {
            text = Text("\(text)\nT3 Code runs its own Codex, which is not switched here.")
        }
        return text
    }

    // MARK: - Limits of the selected account

    private func limitsSection(for snapshot: ProfileSnapshot) -> some View {
        let hasData = snapshot.fiveHour.isKnown || snapshot.sevenDay.isKnown
        let threshold = model.rules.thresholdPercent
        let offered = snapshot.limitResets.map { ($0.resetsLeft ?? 0) > 0 || $0.keptOffered || $0.fiveHourOffered } ?? false
        func weeklyRow(_ label: String, _ id: String, _ window: EffectiveWindow) -> LimitRow {
            LimitRow(label: label, window: window, now: model.now, thresholdPercent: threshold,
                     forecast: UsagePace.forecast(limitName: id, window: window, readingAt: snapshot.lastUpdatedAt, now: model.now),
                     evenPace: UsagePace.evenPaceLeft(resetsAt: window.resetsAt, now: model.now))
        }
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Limits · \(snapshot.profile.name)",
                         trailing: model.refreshingReadings.contains(snapshot.profile.id) ? "reading now…" : hasData ? snapshot.lastUpdatedAt.map(readAge) : nil)
            LayerGroup {
                if hasData {
                    if snapshot.fiveHour.isKnown {
                        LimitRow(label: "5-hour", window: snapshot.fiveHour, now: model.now, thresholdPercent: threshold)
                        RowSeparator()
                    } else if provider == .claude, !snapshot.hasNoFiveHourLimit {
                        // Never reported: one quiet line, not an empty bar. An account whose reading
                        // lists every limit and no 5-hour one has none, and gets no row at all.
                        QuietRow(label: "5-hour", value: "no reading yet", isLimit: true,
                                 help: "Claude Code has not reported this account's 5-hour limit yet. It does after a session in the terminal, or when you press Refresh.")
                        RowSeparator()
                    }
                    weeklyRow("Weekly", "weekly", snapshot.sevenDay)
                    ForEach(snapshot.scopedLimits) { scoped in
                        RowSeparator()
                        weeklyRow(scoped.name, scoped.name, scoped.window)
                    }
                    if let resets = snapshot.limitResets, offered {
                        RowSeparator()
                        LimitResetsRow(resets: resets)
                    }
                    if snapshot.sevenDay.isKnown, !snapshot.sevenDay.isExpired, snapshot.sevenDay.resetsAt != nil {
                        RowSeparator()
                        UsageHistoryView(snapshot: snapshot, readings: model.history(for: snapshot.profile.id), now: model.now)
                    }
                    if let resets = snapshot.limitResets, !offered {
                        RowSeparator()
                        QuietRow(label: "Limit resets", value: resets.resetsLeft == 0 ? "None left" : "None offered", isLimit: false,
                                 help: "Claude Code's own limit resets (/limit-reset). None are offered to this account right now.")
                    }
                } else {
                    Text(provider == .claude
                         ? "No usage yet. It shows up after the first longer session on this account."
                         : "No usage yet. It shows up after the first codex turn on this account.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        }
    }

    /// "read 3 min ago": how old the numbers are.
    private func readAge(_ date: Date) -> String {
        let minutes = Int(max(0, model.now.timeIntervalSince(date)) / 60)
        if minutes < 1 { return "read just now" }
        if minutes < 60 { return "read \(minutes) min ago" }
        return minutes < 1440 ? "read \(minutes / 60) h ago" : "read \(minutes / 1440) d ago"
    }

    /// Under the limits: what the mark on a weekly bar means (Pen R01).
    @ViewBuilder
    private func historyFootnote(for snapshot: ProfileSnapshot) -> some View {
        if snapshot.isSignedIn, snapshot.sevenDay.isKnown, !snapshot.sevenDay.isExpired,
           UsagePace.evenPaceLeft(resetsAt: snapshot.sevenDay.resetsAt, now: model.now) != nil {
            Footnote("The mark on a bar is even pace: left of it, the limit runs out before it resets.")
        }
    }

    // MARK: - Use the account being looked at

    private func useViewedAccount(_ snapshot: ProfileSnapshot) -> some View {
        VStack(spacing: 7) {
            CapsuleButton(title: "Use \(snapshot.profile.name) for new sessions") {
                model.switchTo(profileId: snapshot.profile.id)
            }
            if let active = model.activeSnapshot {
                Text("Just looking: new sessions stay on \(active.profile.name)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Switch to best

    /// Proposes a switch only with a reason: the selected account is out, or both have full
    /// readings and the other's weekly quota should be used first. Never just because the
    /// selected account's 5-hour window has no reading.
    @ViewBuilder
    private var switchToBest: some View {
        if model.canSwitchToBest, let best = model.bestSnapshot, best.isSignedIn,
           model.activeSnapshot.map({ !$0.isAvailable || $0.isConfirmed }) ?? true {
            VStack(spacing: 7) {
                CapsuleButton(title: "Switch to \(best.profile.name)") { model.switchToBest() }
                Text(bestHint(for: best))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        } else if model.selection?.selectedProfileId == nil, let reason = model.selection?.reason {
            Callout(icon: "hourglass", tint: Tint.orange, title: "Every account is at its limit", message: reason)
        }
    }

    private func bestHint(for snapshot: ProfileSnapshot) -> String {
        if !snapshot.isConfirmed {
            return "Best known: its 5-hour window has no reading yet"
        }
        if let active = model.activeSnapshot, !active.isAvailable {
            return "\(active.profile.name) is out; \(snapshot.profile.name) has quota"
        }
        if let reset = snapshot.sevenDay.resetsAt {
            return "Best next: its week resets in \(CSubFormatting.formatCountdown(until: reset, now: model.now)), so use it first"
        }
        if let reset = snapshot.fiveHour.resetsAt {
            return "Best next: its 5-hour window resets in \(CSubFormatting.formatCountdown(until: reset, now: model.now))"
        }
        return "Best next: full quota available"
    }

    // MARK: - Add account

    private var addAccountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(provider == .claude ? "New account" : "New ChatGPT account")
            LayerGroup {
                TextField("Name, for example work", text: $newProfileName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($isNameFieldFocused)
                    .onSubmit { submitAddForm() }
                    .padding(.horizontal, 14)
                    .frame(height: Metric.rowHeight)
                RowSeparator()
                if provider == .claude {
                    Toggle(isOn: $copyMCPOnAdd) {
                        Text("Copy MCP servers")
                            .font(.system(size: 14))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .tint(Tint.green)
                    .padding(.horizontal, 14)
                    .frame(height: Metric.rowHeight)
                    RowSeparator()
                }
                Button {
                    submitAddForm()
                } label: {
                    Text(provider == .claude ? "Sign In" : "Sign In with ChatGPT")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(canSubmitAddForm ? AnyShapeStyle(Tint.accentText) : AnyShapeStyle(.tertiary))
                        .frame(maxWidth: .infinity)
                        .frame(height: Metric.rowHeight)
                }
                .buttonStyle(RowButtonStyle(cornerRadius: 0))
                .disabled(!canSubmitAddForm)
            }
            Text(provider == .claude
                 ? "Opens the official Claude sign-in in a private browser window. Each account signs in once and keeps its own MCP logins."
                 : "Opens the official Codex sign-in in your browser. Each account signs in once and keeps its own login; settings, skills, plugins and MCP servers are shared with ~/.codex.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
        }
    }

    private var canSubmitAddForm: Bool {
        !newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitAddForm() {
        let trimmed = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if model.addSubscriptionInTerminal(name: trimmed, copyMCP: copyMCPOnAdd) {
            showingAddForm = false
            newProfileName = ""
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        LayerGroup {
            VStack(spacing: 10) {
                ProviderLogo(provider: provider, size: 32, color: Tint.accentText)
                    .frame(width: 34, height: 34)
                Text(provider == .claude ? "No Claude accounts yet" : "No ChatGPT accounts yet")
                    .font(.system(size: 15, weight: .semibold))
                Text(provider == .claude
                     ? "Add each Claude subscription once. After that you switch here, without signing out."
                     : "Add each ChatGPT subscription you use with Codex once. After that you switch here, without signing out.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if !showingAddForm {
                    CapsuleButton(title: "Add Account") {
                        showingAddForm = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { isNameFieldFocused = true }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Account row

/// One choice in the account list. The bright capsule and the check mark are the selection;
/// the capsule slides to the row that was picked.
private struct AccountRow: View {
    let snapshot: ProfileSnapshot
    /// True when new Fable sessions are split-routed to this Claude account.
    let isFableRoute: Bool
    /// Other accounts signed in to the same login: usage and billing are not separate.
    let sharesLoginWith: [String]
    private var isDuplicate: Bool { !sharesLoginWith.isEmpty }
    /// Its limits are shown below, though it is not the selected account.
    let isViewed: Bool
    let running: Int
    let capsule: Namespace.ID
    /// Edit mode: the circle becomes a remove button; `isRemoving` shows the Remove confirmation.
    let isEditing: Bool
    let isRemoving: Bool
    /// The row: shows the account's limits, never switches.
    let onView: () -> Void
    /// The circle: makes it the account for new sessions.
    let onUse: () -> Void
    let onUseForFable: () -> Void
    let onClearFableRoute: () -> Void
    let onSignIn: () -> Void
    /// Asks to remove it (shows the confirmation); `onRemove` removes it.
    let onAskRemove: () -> Void
    let onRemove: () -> Void

    private var hasData: Bool {
        snapshot.fiveHour.isKnown || snapshot.sevenDay.isKnown
    }

    var body: some View {
        HStack(spacing: 0) {
            if isEditing {
                Button(action: onAskRemove) {
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Tint.red, in: Circle())
                        .rotationEffect(.degrees(isRemoving ? 90 : 0))
                        .frame(width: 34, height: 54)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove \(snapshot.profile.name)")
                .accessibilityLabel("Remove \(snapshot.profile.name)")
                .transition(.scale.combined(with: .opacity))
            } else {
            // The circle is its own button, so looking at a row never switches.
            Button(action: onUse) {
                selectionMark
                    .frame(width: 34, height: 54)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Not `.disabled`: that greys out the check mark of the selected account.
            .allowsHitTesting(!snapshot.isActive)
            .help(snapshot.isActive ? "Used for new sessions" : "Use \(snapshot.profile.name) for new sessions")
            .accessibilityLabel(snapshot.isActive ? "\(snapshot.profile.name), used for new sessions" : "Use \(snapshot.profile.name) for new sessions")
            }

            Button(action: onView) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(snapshot.profile.name)
                            .font(.system(size: 14, weight: snapshot.isActive ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let plan = snapshot.plan {
                            Badge(text: plan, tint: .secondary)
                        }
                        // Claude Code's own limit resets left (Pen G18), when it saved a count.
                        if let left = snapshot.limitResets?.resetsLeft, left > 0 {
                            Badge(text: left == 1 ? "1 reset" : "\(left) resets", tint: Tint.accentText)
                                .help("Limit resets left: run /limit-reset in Claude Code")
                        }
                        if isFableRoute {
                            Badge(text: "Fable", tint: Tint.accentText)
                                .help("New Fable sessions use this account")
                        }
                        if snapshot.isFableOnlyOut && snapshot.isSignedIn {
                            Badge(text: "Fable out", tint: Tint.orange)
                                .help("Fable weekly limit reached; other models still have quota")
                        }
                        if snapshot.isRecommended && !snapshot.isActive && snapshot.isSignedIn {
                            Badge(text: "Best next", tint: Tint.green)
                        }
                    }
                    subtitle
                }

                Spacer(minLength: 6)
                if !isRemoving {
                    trailing
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(cornerRadius: Metric.rowRadius, highlightsOnHover: !snapshot.isActive && !isViewed))
            .accessibilityLabel("Account \(snapshot.profile.name)")
            .accessibilityValue(snapshot.isActive ? "Used for new sessions" : isViewed ? "Limits shown" : "Not selected")
            .accessibilityHint("Shows its limits")

            // Beside the row's button, not inside it: a button in another's label never gets the click.
            if isRemoving {
                Button(action: onRemove) {
                    Text("Remove")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Tint.red, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)
                .help("Remove \(snapshot.profile.name) from csub")
                .accessibilityLabel("Remove \(snapshot.profile.name)")
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.leading, 6)
        .background {
            if snapshot.isActive {
                RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous)
                    .fill(Layer.selected)
                    .overlay(
                        RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous)
                            .strokeBorder(Layer.edge, lineWidth: 1)
                    )
                    .matchedGeometryEffect(id: "selected", in: capsule)
            } else if isViewed {
                RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous)
                    .strokeBorder(Tint.accentText, lineWidth: 1.5)
            }
        }
        .contextMenu {
            if !snapshot.isActive && snapshot.isSignedIn {
                Button("Use for New Sessions", action: onUse)
            }
            if snapshot.profile.provider == .claude && snapshot.isSignedIn {
                if isFableRoute {
                    Button("Follow Active Account for Fable", action: onClearFableRoute)
                } else if !snapshot.isActive {
                    Button("Use for Fable Sessions", action: onUseForFable)
                }
            }
            Button(snapshot.isSignedIn ? "Sign In Again…" : "Sign In…", action: onSignIn)
            Divider()
            Button("Remove Account…", role: .destructive, action: onAskRemove)
        }
    }

    @ViewBuilder
    private var selectionMark: some View {
        if snapshot.isActive {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Tint.accentInk)
                .frame(width: 22, height: 22)
                .background(Tint.accent, in: Circle())
                .transition(.scale.combined(with: .opacity))
        } else {
            Circle()
                .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1.5)
                .frame(width: 22, height: 22)
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        if !snapshot.isSignedIn {
            Text("Not signed in")
                .font(.system(size: 11.5))
                .foregroundStyle(Tint.orange)
        } else if isDuplicate {
            // Which login it is and who else has it, so the row whose name does not fit the
            // e-mail stands out as the one to sign in again.
            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.accountEmail ?? "Signed in")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Same login as \(sharesLoginWith.joined(separator: ", "))")
                    .lineLimit(1)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Tint.orange)
        } else {
            // A long e-mail and "2 running" do not always fit side by side. The name above
            // already says which account this is, so the e-mail is what gives way.
            ViewThatFits(in: .horizontal) {
                detailLine(truncates: false)
                detailLine(truncates: true)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
    }

    private func detailLine(truncates: Bool) -> some View {
        HStack(spacing: 5) {
            Text(snapshot.accountEmail ?? "Signed in")
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: !truncates, vertical: false)
            if running > 0 {
                Circle().fill(Tint.green).frame(width: 6, height: 6)
                    .padding(.leading, 2)
                Text("\(running) running")
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if !snapshot.isSignedIn || isDuplicate {
            Text("Sign In")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Tint.accentText)
        } else if !snapshot.isAvailable {
            Badge(text: "Limit reached", tint: Tint.red)
        } else if hasData {
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(Int(snapshot.remainingHeadroom.rounded()))%")
                    .font(.system(size: 16, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Tint.quota(remaining: snapshot.remainingHeadroom))
                Text("left")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("Not used yet")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Limit resets row

/// Claude Code's own limit resets (Pen G18): how many are left, or whether they are offered.
/// Read from what Claude Code keeps on disk; using one is `/limit-reset` in Claude Code.
private struct LimitResetsRow: View {
    let resets: LimitResets

    var body: some View {
        let summary = resets.summary()
        let hasSome = (resets.resetsLeft ?? 0) > 0
        // With a count, the row keeps to one line: "Use by 3 Dec · /limit-reset".
        let text = hasSome
            ? (value: summary.value, detail: (resets.soonestEnd.map { "Use by \(LimitResets.day($0)) · " } ?? "") + "/limit-reset in Claude Code")
            : summary
        HStack(spacing: 8) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hasSome ? AnyShapeStyle(Tint.accentText) : AnyShapeStyle(.secondary))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("Limit resets")
                    .font(.system(size: 13, weight: .medium))
                Text(text.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text(text.value)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(hasSome ? AnyShapeStyle(Tint.accentText) : AnyShapeStyle(.secondary))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Limit resets: \(text.value), \(text.detail)")
    }
}

// MARK: - Limit row

/// One limit (Pen boards R01, R02): the share left, a bar of it, when it resets as a time and a
/// countdown, and for weekly limits the verdict of the week's pace. The mark on the bar is even
/// pace: with the bar ending left of it, the limit runs out before it resets.
private struct LimitRow: View {
    let label: String
    let window: EffectiveWindow
    let now: Date
    /// The share used at which the rules count the limit as out.
    let thresholdPercent: Double
    /// Weekly limits carry the week's pace; the 5-hour one does not.
    var forecast: PaceForecast? = nil
    var evenPace: Double? = nil

    private var isOut: Bool { window.usedPercentage >= thresholdPercent }
    private var runsOut: Bool { forecast?.capAt != nil }

    private var tone: Color {
        if isOut { return Tint.red }
        if runsOut { return Tint.orange }
        return forecast != nil ? Tint.green : Tint.bar(remaining: window.remainingPercentage)
    }

    private var valueColor: Color {
        if isOut { return Tint.red }
        if runsOut { return Tint.orange }
        return Tint.quota(remaining: window.remainingPercentage)
    }

    private var reset: String {
        guard let resetsAt = window.resetsAt else { return "Not started" }
        return "Resets \(CSubFormatting.formatClock(resetsAt, now: now)) · in \(CSubFormatting.formatCountdown(until: resetsAt, now: now))"
    }

    private var verdict: String? {
        if isOut, let resetsAt = window.resetsAt {
            let clock = CSubFormatting.formatClock(resetsAt, now: now)
            return Calendar.current.isDate(resetsAt, inSameDayAs: now) ? "Back at \(clock)" : "Back \(clock)"
        }
        return forecast.map { UsagePace.verdict($0, now: now) }
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 6)
                Text(isOut ? "Out" : "\(CSubFormatting.formatPercent(window.remainingPercentage)) left")
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(valueColor)
            }
            GeometryReader { geo in
                let fraction = min(1, max(0, window.remainingPercentage / 100))
                ZStack(alignment: .leading) {
                    Capsule().fill(Layer.track).frame(height: 8)
                    Capsule().fill(tone).frame(width: max(8, geo.size.width * fraction), height: 8)
                    if let evenPace, !isOut {
                        // Dark edges keep the mark readable on the fill and on the empty track.
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.white)
                            .frame(width: 3, height: 14)
                            .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Color.black.opacity(0.55), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.35), radius: 1)
                            .offset(x: geo.size.width * min(1, max(0, evenPace / 100)) - 1.5)
                    }
                }
                .frame(height: 14)
            }
            .frame(height: 14)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(reset)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let verdict {
                    HStack(spacing: 5) {
                        Circle().fill(tone).frame(width: 7, height: 7)
                        Text(verdict)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tone)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(isOut ? "out" : "\(Int(window.remainingPercentage.rounded())) percent left"). \(reset). \(verdict ?? "")")
        .help(evenPace != nil ? "The mark is even pace: with the bar ending left of it, the limit runs out before it resets" : "")
    }
}

/// A fact that needs no bar: a limit without a reading, or no limit resets (Pen R02).
private struct QuietRow: View {
    let label: String
    let value: String
    /// A limit's own row keeps the limit's weight; a side note is quieter.
    let isLimit: Bool
    let help: String

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: isLimit ? 14 : 13, weight: isLimit ? .semibold : .medium))
                .foregroundStyle(isLimit ? .primary : .secondary)
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: isLimit ? 40 : 38)
        .contentShape(Rectangle())
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
        .accessibilityHint(help)
    }
}
