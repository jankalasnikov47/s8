import SwiftUI
import AppKit
import CSubCore

/// The Rules tab (Pen boards G06, G16): pinned projects, when an account counts as out and what
/// happens then. `RuleEngine` applies them after every Claude Code turn and whenever the app refreshes.
struct RulesPage: View {
    @ObservedObject var model: AppModel
    /// The order row being dragged and how far (Pen G14). SwiftUI's drag and drop does not start
    /// in this panel, so rows move with a plain drag gesture and the others make room.
    @State private var draggingId: String?
    @State private var dragOffset: CGFloat = 0
    /// One row plus the separator under it.
    private let rowStep = Metric.rowHeight + 1

    private func order(_ provider: Provider) -> [String] { model.rules.resolvedOrder(profiles: model.profiles(provider)) }

    /// Providers with accounts the rules and pins apply to, Claude first; an account only ever
    /// switches within its provider. Antigravity is never switched by a rule: it signs agy in again.
    private var providersWithAccounts: [Provider] {
        Provider.allCases.filter { $0.keepsAccountsInFolders && !model.profiles($0).isEmpty }
    }

    private var hasAntigravityAccounts: Bool { !model.profiles(.antigravity).isEmpty }

    private var orderSummary: String {
        let used = providersWithAccounts
        guard used.count > 1 else {
            return order(used.first ?? .claude).map(model.profileName).joined(separator: ", then ")
        }
        return "per tool, in the order below"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !providersWithAccounts.isEmpty {
                projectsSection
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("When an account runs out")
                LayerGroup {
                    HStack(spacing: 8) {
                        Text("Counts as out at")
                            .font(.system(size: 14))
                        Spacer(minLength: 6)
                        thresholdStepper
                    }
                    .padding(.horizontal, 14)
                    .frame(height: Metric.rowHeight)
                    RowSeparator()
                    choice(.notifyOnly, "Ask before switching", "Notifies you with the best account; you switch")
                    RowSeparator()
                    choice(.switchToBest, "Switch to the best account", "Automatically: soonest weekly reset first")
                    RowSeparator()
                    choice(.switchInOrder, "Switch in my order", "Automatically: " + orderSummary)
                }
                Footnote((providersWithAccounts.contains(.codex)
                         ? "Claude accounts are checked after every Claude Code turn, ChatGPT accounts while S8 runs; an account only switches to another of the same tool. "
                         : "Checked after every Claude Code turn. ")
                         + "When only Fable runs out, only Fable sessions move, always to the first account in your order with Fable left; other models stay on the current one. For other switches, an account whose 5-hour window has no reading is only suggested, never switched to on its own. A running session finishes on its account."
                         + (hasAntigravityAccounts
                            ? " Antigravity accounts are never switched by a rule: switching signs agy in again in the browser, and Google warns that moving between accounts to get around quota can flag them. Reset reminders still come."
                            : ""))
            }

            LayerGroup {
                ToggleRow(
                    title: "Switch back after the reset",
                    subtitle: "Return to the account it left once that has quota again",
                    isOn: binding(\.switchBack)
                )
                RowSeparator()
                ToggleRow(
                    title: "Notify me",
                    subtitle: "In macOS notifications, with a Switch button when it asks",
                    isOn: binding(\.notify)
                )
                RowSeparator()
                ToggleRow(
                    title: "Remind me before resets",
                    subtitle: "An hour before an account's weekly limit resets, or a 5-hour limit that ran out",
                    isOn: binding(\.remindResets)
                )
            }

            ForEach(providersWithAccounts.filter { order($0).count > 1 }, id: \.self) { provider in
                let ids = order(provider)
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(providersWithAccounts.count > 1 ? "Order · \(provider.displayName)" : "Order")
                    LayerGroup {
                        ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                            if index > 0 { RowSeparator().padding(.leading, 34) }
                            orderRow(id: id, index: index, order: ids, provider: provider)
                        }
                    }
                    Footnote("Drag a row to change the order. Used by Switch in my order, and always for Fable sessions.")
                }
            }

            LayerGroup {
                Toggle(
                    isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })
                ) {
                    Text("Launch at Login")
                        .font(.system(size: 14))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .tint(Tint.green)
                .padding(.horizontal, 14)
                .frame(height: Metric.rowHeight)
                RowSeparator()
                Button {
                    model.turnOff()
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("Quit S8")
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: Metric.rowHeight)
                }
                .buttonStyle(RowButtonStyle(cornerRadius: 0))
            }
            Footnote("Quitting turns S8 off at once: new Claude Code and Codex sessions start with their own default account and no rule runs, until you open S8 again. Nothing is removed.")
        }
        .animation(.snappy(duration: 0.25), value: model.rules)
    }

    // MARK: - Projects (Pen G16)

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Projects")
            LayerGroup {
                ForEach(model.pins) { pin in
                    pinRow(pin)
                    RowSeparator().padding(.leading, 45)
                }
                pinProjectMenu
            }
            Footnote("New sessions in a pinned folder, or in any worktree of it, use its account instead of the selected one. When that account runs out, the rules below apply to the project too: it uses another account until its own has quota again.")
        }
    }

    private func pinRow(_ pin: ProjectPin) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.system(size: 15))
                .foregroundStyle(Tint.accentText)
                .frame(width: 19)
            VStack(alignment: .leading, spacing: 2) {
                Text(pin.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Text(tildePath(pin.folder))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let moved = movedNote(pin) {
                    Text(moved)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Tint.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            Menu {
                ForEach(model.profiles(pin.provider)) { profile in
                    Button {
                        model.pin(folder: pin.folder, to: profile.id)
                    } label: {
                        if profile.id == pin.profileId {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
                Divider()
                Button("Remove Pin", role: .destructive) { model.unpin(pin) }
            } label: {
                HStack(spacing: 5) {
                    ProviderLogo(provider: pin.provider, size: 11, color: .secondary)
                        .frame(width: 12, height: 12)
                    Text(model.profileName(pin.profileId))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 9)
                .padding(.trailing, 8)
                .frame(height: 28)
                .background(Layer.track, in: Capsule())
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("The account new \(pin.provider.toolName) sessions in \(pin.name) use")
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, movedNote(pin) == nil ? 0 : 8)
        .frame(minHeight: 54)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(pin.name), pinned to \(model.profileName(pin.profileId))" + (movedNote(pin).map { ". \($0)" } ?? ""))
    }

    /// Under a pinned project whose account is out: the account the rules moved it to meanwhile.
    private func movedNote(_ pin: ProjectPin) -> String? {
        let route = model.route(of: pin)
        let own = model.profileName(pin.profileId)
        if route.useId != pin.profileId {
            let fable = route.fableId.map { ", \(model.profileName($0)) for Fable" } ?? ""
            return "Uses \(model.profileName(route.useId))\(fable) until \(own) has quota again"
        }
        if let fableId = route.fableId {
            return "Fable sessions use \(model.profileName(fableId)) until \(own) has Fable again"
        }
        return nil
    }

    /// "Pin a Project…": pick the account, then the folder.
    private var pinProjectMenu: some View {
        Menu {
            ForEach(providersWithAccounts, id: \.self) { provider in
                Section(providersWithAccounts.count > 1 ? "\(provider.displayName) account" : "Pin to") {
                    ForEach(model.profiles(provider)) { profile in
                        Button(profile.name) { choosePinFolder(for: profile) }
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Tint.accentInk)
                    .frame(width: 22, height: 22)
                    .background(Tint.accent, in: Circle())
                Text("Pin a Project…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Tint.accentText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Pin a project to an account")
    }

    /// The folder chooser takes the keyboard, so the panel closes; it opens again afterwards
    /// with the new pin listed.
    private func choosePinFolder(for profile: Profile) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Pin"
        panel.message = "New \(profile.provider.toolName) sessions in this folder, or in a worktree of it, will use \(profile.name)."
        let home = FileManager.default.homeDirectoryForCurrentUser
        let github = home.appendingPathComponent("Documents/GitHub", isDirectory: true)
        panel.directoryURL = FileManager.default.fileExists(atPath: github.path) ? github : home
        NSApp.activate()
        panel.begin { response in
            if response == .OK, let url = panel.url {
                model.pin(folder: url.path, to: profile.id)
            }
            model.reopenPanel?()
        }
    }

    private func tildePath(_ path: String) -> String { model.tildePath(path) }

    private func binding(_ key: WritableKeyPath<Rules, Bool>) -> Binding<Bool> {
        Binding(get: { model.rules[keyPath: key] }, set: { value in model.updateRules { $0[keyPath: key] = value } })
    }

    private func choice(_ value: Rules.OnOut, _ title: String, _ subtitle: String) -> some View {
        ChoiceRow(title: title, subtitle: subtitle, isSelected: model.rules.onOut == value) {
            model.updateRules { $0.onOut = value }
        }
    }

    private var thresholdStepper: some View {
        let value = model.rules.thresholdPercent
        return HStack(spacing: 2) {
            stepButton("minus", enabled: value > 50) { model.updateRules { $0.thresholdPercent = max(50, value - 5) } }
            Text("\(Int(value))% used")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 64)
            stepButton("plus", enabled: value < 100) { model.updateRules { $0.thresholdPercent = min(100, value + 5) } }
        }
        .padding(.horizontal, 3)
        .frame(height: 30)
        .background(Layer.track, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Counts as out at \(Int(value)) percent used")
        .accessibilityAdjustableAction { direction in
            model.updateRules { $0.thresholdPercent = min(100, max(50, value + (direction == .increment ? 5 : -5))) }
        }
    }

    private func stepButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    /// Where the dragged row would land, for a drag of `offset` points from `from`.
    private func target(from: Int, offset: CGFloat, count: Int) -> Int {
        min(max(from + Int((offset / rowStep).rounded()), 0), count - 1)
    }

    /// The dragged row follows the pointer; the rows it passes move one row the other way.
    private func offset(for id: String, index: Int, order: [String]) -> CGFloat {
        guard let draggingId, let from = order.firstIndex(of: draggingId) else { return 0 }
        if id == draggingId { return dragOffset }
        let to = target(from: from, offset: dragOffset, count: order.count)
        if from < to, index > from, index <= to { return -rowStep }
        if to < from, index >= to, index < from { return rowStep }
        return 0
    }

    private func orderRow(id: String, index: Int, order: [String], provider: Provider) -> some View {
        let isDragging = draggingId == id
        return HStack(spacing: 12) {
            Text("\(index + 1)")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Layer.track, in: Circle())
            Text(model.profileName(id))
                .font(.system(size: 14, weight: .medium))
            Spacer(minLength: 6)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isDragging ? .primary : .tertiary)
        }
        .padding(.horizontal, 14)
        .frame(height: Metric.rowHeight)
        .background {
            if isDragging {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Layer.selected)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Layer.edge, lineWidth: 1))
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            }
        }
        .contentShape(Rectangle())
        .offset(y: offset(for: id, index: index, order: order))
        .animation(isDragging ? nil : .snappy(duration: 0.2), value: offset(for: id, index: index, order: order))
        .zIndex(isDragging ? 1 : 0)
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    draggingId = id
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    let to = target(from: index, offset: value.translation.height, count: order.count)
                    withAnimation(.snappy(duration: 0.25)) {
                        draggingId = nil
                        dragOffset = 0
                        if to != index {
                            model.moveInOrder(id, to: to, provider: provider)
                        }
                    }
                }
        )
        .contextMenu {
            if index > 0 {
                Button("Move Up") { model.moveInOrder(id, to: index - 1, provider: provider) }
            }
            if index < order.count - 1 {
                Button("Move Down") { model.moveInOrder(id, to: index + 1, provider: provider) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(index + 1), \(model.profileName(id))")
        .accessibilityAdjustableAction { direction in
            let to = direction == .increment ? index + 1 : index - 1
            guard (0..<order.count).contains(to) else { return }
            model.moveInOrder(id, to: to, provider: provider)
        }
    }
}
