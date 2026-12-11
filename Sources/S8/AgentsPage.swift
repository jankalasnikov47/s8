import SwiftUI
import AppKit
import CSubCore

/// One row of the Agents tab (Pen A01): a Claude Code or Codex session, running or finished.
struct AgentItem: Identifiable, Equatable {
    var id: String { agent.id }
    let agent: AgentSession
    /// The account it ran on; nil when its transcript names none of the accounts here.
    let profile: Profile?
    /// The latest handoff made from it.
    let handoff: HandoffRecord?

    var session: HandoffSession { agent.session }
    var folderName: String { URL(fileURLWithPath: session.cwd).lastPathComponent }
    var title: String { session.title ?? "Session in \(agent.project)" }
}

/// One handoff being made, step by step (Pen G21).
struct HandoffProgress {
    enum State { case later, now, done, skipped }

    let source: AgentItem
    let target: HandoffTarget
    var noteState: State
    var noteDetail: String
    var codeState: State
    var codeDetail: String
    var opening: State = .later
    var record: HandoffRecord?
    var error: String?

    init(source: AgentItem, target: HandoffTarget, note: HandoffRecord.NoteKind, snapshot: Bool) {
        self.source = source
        self.target = target
        noteState = note == .resume ? .skipped : .now
        noteDetail = note == .resume ? "Not needed: Claude Code resumes this session" : note == .session ? "Asking the session…" : "Reading the transcript…"
        codeState = snapshot ? .later : .skipped
        codeDetail = snapshot ? "To a handoff branch" : "Not saved"
    }

    var isRunning: Bool { error == nil && opening != .done }

    mutating func apply(_ step: HandoffBuilder.Step) {
        switch step {
        case .note(let text):
            let working = text.hasPrefix("asking")
            noteState = working ? .now : (noteState == .skipped ? .skipped : .done)
            noteDetail = text.prefix(1).uppercased() + text.dropFirst()
        case .snapshot(let text):
            codeState = text.hasPrefix("saving") ? .now : .done
            codeDetail = text.hasPrefix("saving") ? "Saving…" : text.prefix(1).uppercased() + text.dropFirst()
        case .saved(let record):
            self.record = record
            if codeState != .done {
                codeState = .skipped
                codeDetail = record.snapshot == nil && codeDetail != "Not saved" ? "Not a git repository, or nothing to save" : codeDetail
            }
            if noteState == .now { noteState = .done }
            opening = .now
        }
    }
}

/// The Agents tab (Pen boards A01–A02): the Claude Code and Codex sessions of the last week,
/// running and finished, each with its tool's mark; the form that hands one to another account or
/// tool (A02), and the handoff's progress (G21).
struct AgentsPage: View {
    @ObservedObject var model: AppModel
    @State private var formSource: AgentItem?
    @State private var showsAllFinished = false
    @State private var targets: [HandoffTarget] = []
    @State private var targetId: String?
    @State private var note: HandoffRecord.NoteKind = .transcript
    @State private var snapshot = true

    var body: some View {
        Group {
            if let progress = model.handoffProgress {
                progressView(progress)
            } else if let source = formSource {
                form(source)
            } else {
                list
            }
        }
        .animation(.snappy(duration: 0.28), value: formSource?.id)
        .onAppear {
            model.loadAgents()
            takePending()
        }
        .onChange(of: model.pendingHandoffProfileId) { takePending() }
        .onChange(of: model.agents) { takePending() }
        .onChange(of: model.isPresented) {
            if model.isPresented {
                model.loadAgents()
            } else if model.handoffProgress == nil {
                formSource = nil
                showsAllFinished = false
            }
        }
    }

    /// A notification's Hand off… names the account that ran out: open its newest running session.
    private func takePending() {
        guard let id = model.pendingHandoffProfileId, let agents = model.agents else { return }
        model.pendingHandoffProfileId = nil
        if let item = agents.first(where: { $0.profile?.id == id && $0.agent.isActive }) {
            open(item)
        }
    }

    private func open(_ item: AgentItem) {
        targets = model.handoffTargets(for: item)
        // Antigravity is listed but never picked for you: it is chosen by name only.
        targetId = (targets.first(where: \.isBest) ?? targets.first { $0.isAvailable && $0.profile.provider.keepsAccountsInFolders })?.id
        // The session writes the cleanest note, when its account is known and has room for it.
        note = account(item).map { $0.isAvailable && $0.remainingHeadroom >= 10 } ?? false ? .session : .transcript
        snapshot = true
        withAnimation(.snappy(duration: 0.28)) { formSource = item }
    }

    /// The limits of the account a session ran on.
    private func account(_ item: AgentItem) -> ProfileSnapshot? {
        guard let profile = item.profile else { return nil }
        return model.state(profile.provider).snapshots.first { $0.profile.id == profile.id }
    }

    /// "out" when the session's account is at its limit, "4% left" when it is low.
    private func limitNote(_ item: AgentItem) -> (text: String, tint: Color)? {
        guard let own = account(item), own.fiveHour.isKnown || own.sevenDay.isKnown else { return nil }
        if !own.isAvailable { return ("out", Tint.red) }
        return own.remainingHeadroom < 25 ? ("\(Int(own.remainingHeadroom.rounded()))% left", Tint.orange) : nil
    }

    // MARK: - Running and Finished (A01)

    /// Finished rows shown before "Show more".
    private static let finishedShown = 6

    @ViewBuilder
    private var list: some View {
        if let agents = model.agents {
            let running = agents.filter(\.agent.isActive)
            let finished = agents.filter { !$0.agent.isActive }
            VStack(alignment: .leading, spacing: 12) {
                if agents.isEmpty {
                    LayerGroup {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(Tint.accentText)
                            Text("No sessions this week")
                                .font(.system(size: 15, weight: .semibold))
                            Text("Claude Code and Codex sessions show up here, while they run and after they finish. Each one can be handed to another account or tool.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity)
                    }
                }
                if !running.isEmpty {
                    section("Running · \(running.count)", running)
                }
                if !finished.isEmpty {
                    let shown = showsAllFinished ? finished : Array(finished.prefix(Self.finishedShown))
                    section("Finished", shown, more: finished.count - shown.count)
                }
                if !agents.isEmpty {
                    Footnote("Hand off writes a note, saves the code and opens the other account or tool in the same folder.")
                }
            }
        } else {
            LayerGroup {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Looking for sessions…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: Metric.rowHeight)
            }
        }
    }

    private func section(_ title: String, _ items: [AgentItem], more: Int = 0) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            LayerGroup {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowSeparator().padding(.leading, 53) }
                    row(item)
                }
                if more > 0 {
                    RowSeparator().padding(.leading, 53)
                    Button {
                        withAnimation(.snappy(duration: 0.28)) { showsAllFinished = true }
                    } label: {
                        Text("Show \(more) more")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Tint.accentText)
                            .padding(.leading, 53)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle(cornerRadius: 0))
                }
            }
        }
    }

    private func row(_ item: AgentItem) -> some View {
        let active = item.agent.isActive
        let limit = active ? limitNote(item) : nil
        return HStack(spacing: 11) {
            ProviderLogo(provider: item.session.tool, size: 15, color: .primary)
                .frame(width: 30, height: 30)
                .background(Layer.track, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityLabel(item.session.tool.toolName)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                // When the row is too narrow, a running session drops its age, then a long project
                // or account name is cut; the limit always shows.
                ViewThatFits(in: .horizontal) {
                    detail(item, limit: limit, showsTime: true)
                    detail(item, limit: limit, showsTime: !active)
                    detail(item, limit: limit, showsTime: !active, cutsNames: true)
                }
                .font(.system(size: 12))
                if let record = item.handoff {
                    let place = "Handed to \(record.toTool.displayName) · \(model.profileName(record.toProfileId))"
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold))
                        ViewThatFits(in: .horizontal) {
                            Text("\(place), \(CSubFormatting.formatClock(record.createdAt, now: model.now))").fixedSize()
                            Text(place).lineLimit(1)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                open(item)
            } label: {
                if active {
                    let urgent = limit?.text == "out"
                    Text("Hand off…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(urgent ? AnyShapeStyle(Tint.accentInk) : AnyShapeStyle(Tint.accentText))
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(urgent ? AnyShapeStyle(Tint.accent) : AnyShapeStyle(Layer.track), in: Capsule())
                        .contentShape(Capsule())
                } else {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Tint.accentText)
                        .frame(width: 28, height: 28)
                        .background(Layer.track, in: Circle())
                        .contentShape(Circle())
                }
            }
            .buttonStyle(.plain)
            .help("Hand off to another account or tool")
            .accessibilityLabel("Hand off \(item.title)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Hand Off…") { open(item) }
            if let record = item.handoff {
                Divider()
                Button("Show Handoff Note") { NSWorkspace.shared.open(model.handoffNoteURL(record)) }
                Button("Copy Handoff Prompt") { copy(model.handoffPrompt(record)) }
                Button("Open \(record.toTool.toolName) Again in Terminal") { model.resumeHandoff(record) }
            }
        }
    }

    /// "● storefront · work · 2h · out": a green dot while it runs, the project, the account, the
    /// time, and the account's limit when that is out or low.
    private func detail(_ item: AgentItem, limit: (text: String, tint: Color)?, showsTime: Bool, cutsNames: Bool = false) -> some View {
        HStack(spacing: 0) {
            if item.agent.isActive {
                Circle().fill(Tint.green).frame(width: 6, height: 6).padding(.trailing, 5)
            }
            Text([item.agent.project, item.profile?.name].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: !cutsNames, vertical: false)
            if showsTime {
                Text(" · \(time(item))").foregroundStyle(.secondary).fixedSize()
            }
            if let limit {
                Text(" · \(limit.text)").fontWeight(.medium).foregroundStyle(limit.tint).fixedSize()
            }
        }
    }

    /// "2h" since it started while it runs, "40m ago" afterwards.
    private func time(_ item: AgentItem) -> String {
        item.agent.isActive ? age(item.agent.running?.startedAt ?? item.session.updatedAt) : ago(item.session.updatedAt)
    }

    // MARK: - The form (G20)

    private func form(_ source: AgentItem) -> some View {
        let target = targets.first { $0.id == targetId }
        let limit = limitLine(source)
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.28)) { formSource = nil }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                    ProviderLogo(provider: source.session.tool, size: 14, color: .primary)
                        .frame(width: 28, height: 28)
                        .background(Layer.track, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hand off “\(source.title)”").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(limit ?? [source.agent.project, source.session.tool.displayName, source.profile?.name].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(limit == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Tint.orange))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to the sessions")

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("To")
                if targets.isEmpty {
                    Callout(icon: "person.crop.circle.badge.questionmark", tint: Tint.orange, title: "No other account", message: "Add another Claude or ChatGPT account on the Accounts tab first.")
                } else {
                    LayerGroup {
                        VStack(spacing: 2) {
                            ForEach(targets) { option in targetRow(option, selected: option.id == targetId) }
                        }
                        .padding(4)
                    }
                }
            }

            if let target, target.note != .resume {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Note")
                    LayerGroup {
                        ChoiceRow(title: "Built from the transcript", subtitle: "No quota: goal, files touched, todos, git and the last turns", isSelected: note == .transcript) { note = .transcript }
                        // Asking the session needs its account.
                        if let profile = source.profile {
                            RowSeparator()
                            ChoiceRow(title: "Written by the session", subtitle: "The cleanest note; uses a little of \(profile.name)'s quota", isSelected: note == .session) { note = .session }
                        }
                    }
                }
            } else if let target {
                Footnote("No note: Claude Code resumes this exact session on \(target.profile.name), which shares its session history.")
            }

            LayerGroup {
                ToggleRow(title: "Save the code to a handoff branch",
                          subtitle: "A new branch handoff/<time>; your files, index and HEAD stay as they are",
                          isOn: $snapshot)
            }

            if let target {
                VStack(spacing: 7) {
                    CapsuleButton(title: "Hand off to \(target.profile.provider.toolName) · \(target.profile.name)") {
                        model.startHandoff(source, to: target, note: note, snapshot: snapshot)
                    }
                    Text("Opens \(target.profile.provider.toolName) in Terminal, in \(source.folderName). For T3 Code, copy the prompt afterwards.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private func targetRow(_ option: HandoffTarget, selected: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { targetId = option.id }
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Tint.accentInk)
                            .frame(width: 22, height: 22)
                            .background(Tint.accent, in: Circle())
                    } else {
                        Circle().strokeBorder(Color.primary.opacity(0.35), lineWidth: 1.5).frame(width: 22, height: 22)
                    }
                }
                ProviderLogo(provider: option.profile.provider, size: 13, color: .secondary)
                    .frame(width: 14, height: 14)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(option.profile.provider.displayName) · \(option.profile.name)")
                            .font(.system(size: 14, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                        if option.isBest { Badge(text: "Best", tint: Tint.green) }
                    }
                    Text(option.note == .resume ? "Resumes this exact session" : "New session with the note")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                // Before the spacer, so the badge on the right does not cut the line short.
                .layoutPriority(1)
                Spacer(minLength: 6)
                if !option.isAvailable {
                    Badge(text: "Limit reached", tint: Tint.red)
                } else if let remaining = option.remaining {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Int(remaining.rounded()))%")
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Tint.quota(remaining: remaining))
                        Text("left").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 54)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous)
                        .fill(Layer.selected)
                        .overlay(RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous).strokeBorder(Layer.edge, lineWidth: 1))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.profile.provider.displayName) \(option.profile.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// "storefront · Claude · work is at its limit" when the session's account is out or low (A02).
    private func limitLine(_ source: AgentItem) -> String? {
        guard let profile = source.profile, let note = limitNote(source) else { return nil }
        let place = "\(source.agent.project) · \(profile.provider.displayName) · \(profile.name)"
        return note.text == "out" ? "\(place) is at its limit" : "\(place) has \(note.text)"
    }

    // MARK: - Progress and done (G21)

    private func progressView(_ progress: HandoffProgress) -> some View {
        let tool = progress.target.profile.provider.toolName
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(progress.source.folderName) → \(progress.target.profile.provider.displayName) · \(progress.target.profile.name)")
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 10)

            LayerGroup {
                step(progress.noteState, "Note", progress.noteDetail)
                RowSeparator().padding(.leading, 42)
                step(progress.codeState, "Code", progress.codeDetail)
                RowSeparator().padding(.leading, 42)
                step(progress.error != nil ? .later : progress.opening, "Opening \(tool) in Terminal", tildePath(progress.source.session.cwd))
                RowSeparator().padding(.leading, 42)
                step(progress.record != nil ? .done : .later, "Kept with the session", progress.record.map { "~/.config/csub/handoffs/\($0.noteFile)" } ?? "")
            }

            if let error = progress.error {
                Callout(icon: "exclamationmark.octagon.fill", tint: Tint.red, title: "The handoff stopped", message: error)
            }

            if let record = progress.record {
                LayerGroup {
                    linkRow("Show Note", "doc.text") { NSWorkspace.shared.open(model.handoffNoteURL(record)) }
                    RowSeparator()
                    linkRow("Copy Prompt", "doc.on.doc") { copy(model.handoffPrompt(record)) }
                }
            }

            if !progress.isRunning {
                CapsuleButton(title: "Done") {
                    model.handoffProgress = nil
                    formSource = nil
                }
            }
            Footnote(progress.source.agent.isActive
                ? "The \(progress.source.session.tool.toolName) session\(progress.source.profile.map { " on \($0.name)" } ?? "") stays open with its account. Close it once \(tool) has taken over."
                : "The \(progress.source.session.tool.toolName) session stays as it was, in this list.")
        }
    }

    private func step(_ state: HandoffProgress.State, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.green)
                case .now: ProgressView().controlSize(.small)
                case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
                case .later: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 16))
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(state == .later ? .secondary : .primary)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func linkRow(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14))
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Tint.accentText)
            .padding(.horizontal, 14)
            .frame(height: Metric.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(cornerRadius: 0))
    }

    // MARK: - Helpers

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func tildePath(_ path: String) -> String { model.tildePath(path) }

    /// "now", "12m", "2h", "3d".
    private func age(_ date: Date) -> String {
        let minutes = Int(max(0, model.now.timeIntervalSince(date)) / 60)
        return minutes < 1 ? "now" : minutes < 60 ? "\(minutes)m" : minutes < 1440 ? "\(minutes / 60)h" : "\(minutes / 1440)d"
    }

    /// "just now", "40m ago", "3h ago", "yesterday", "Mon".
    private func ago(_ date: Date) -> String {
        let minutes = Int(max(0, model.now.timeIntervalSince(date)) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if Calendar.current.isDate(date, inSameDayAs: model.now) || minutes < 6 * 60 { return "\(minutes / 60)h ago" }
        if Calendar.current.isDateInYesterday(date) { return "yesterday" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }
}
