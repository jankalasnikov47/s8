import SwiftUI
import AppKit
import CSubCore

enum PopoverTab: String, CaseIterable, Identifiable {
    case accounts, rules, agents, mcp

    var id: Self { self }

    var tabTitle: String {
        switch self {
        case .accounts: return "Accounts"
        case .rules: return "Rules"
        case .agents: return "Agents"
        case .mcp: return "MCP"
        }
    }

    var icon: String {
        switch self {
        case .accounts: return "person.2"
        case .rules: return "arrow.triangle.branch"
        case .agents: return "terminal"
        case .mcp: return "powerplug"
        }
    }

    var heading: (title: String, subtitle: String) {
        switch self {
        case .accounts: return ("Subscriptions", "Claude Code")
        case .rules: return ("Rules", "Which account is used, and when it switches")
        case .agents: return ("Agents", "Claude Code and Codex sessions")
        case .mcp: return ("MCP Servers", "Claude Code, sign in once per account")
        }
    }
}

/// The popover: one Liquid Glass panel with a large title, the page of the selected tab,
/// and a floating glass tab bar. Groups inside are plain tinted layers, because glass
/// stacked on glass turns to mud.
struct MenuBarPopoverView: View {
    @ObservedObject var model: AppModel
    @State private var tab: PopoverTab = .accounts
    @State private var scroll = ScrollPosition(edge: .top)
    @Namespace private var tabCapsule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Opening springs out of the menu bar, like an iOS menu; closing is quicker and does not bounce.
    static let openAnimation = Animation.spring(duration: 0.38, bounce: 0.22)
    static let closeAnimation = Animation.easeIn(duration: 0.16)
    static let closeDuration: TimeInterval = 0.17
    /// Clear space around the glass inside the window, where the panel's shadow is drawn.
    static let shadowMargin: CGFloat = 32
    static let windowWidth = Metric.width + 2 * shadowMargin
    /// The panel that hosts the popover follows the content's height.
    private let onHeightChange: ((CGFloat) -> Void)?

    init(model: AppModel, onHeightChange: ((CGFloat) -> Void)? = nil) {
        self.model = model
        self.onHeightChange = onHeightChange
    }

    /// The tallest page body that still leaves room for the header and the tab bar.
    private var pageMaxHeight: CGFloat {
        max(260, model.availableHeight - 170)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metric.panelRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            header

            if let error = model.errorMessage {
                Callout(icon: "exclamationmark.octagon.fill", tint: Tint.red, title: "Something went wrong", message: error)
            }

            FittedScroll(maxHeight: pageMaxHeight, position: $scroll) {
                page
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            tabBar
        }
        .padding(Metric.panelPadding)
        .frame(width: Metric.width)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular.tint(Layer.panelTint), in: shape)
        .overlay(alignment: .top) {
            if let notice = model.statusNotice {
                Toast(text: notice)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(OuterShadow(shape: shape))
        // Folded away: a little smaller, pulled up towards the menu bar item, and transparent.
        // Reduce Motion keeps only the fade.
        .scaleEffect(model.isPresented || reduceMotion ? 1 : 0.9, anchor: .top)
        .offset(y: model.isPresented || reduceMotion ? 0 : -10)
        .opacity(model.isPresented ? 1 : 0)
        .padding(Self.shadowMargin)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange?($0) }
        .onAppear { model.refresh() }
        .onChange(of: tab) { _, next in
            scroll.scrollTo(edge: .top)
            if next == .mcp { model.loadCatalogs() }
        }
        .animation(.spring(duration: 0.35), value: model.statusNotice)
        // A notification's Hand off… opens the Agents tab.
        .onChange(of: model.pendingHandoffProfileId) { if model.pendingHandoffProfileId != nil { tab = .agents } }
        .onAppear { if model.pendingHandoffProfileId != nil { tab = .agents } }
    }

    @ViewBuilder
    private var page: some View {
        switch tab {
        case .accounts: AccountsPage(model: model)
        case .rules: RulesPage(model: model)
        case .agents: AgentsPage(model: model)
        case .mcp: MCPPage(model: model)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.heading.title)
                    .font(.system(size: 22, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                model.refresh()
                model.refreshReadings()
                if tab == .mcp { model.loadCatalogs() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 32, height: 32)
                    .background(Layer.group, in: Circle())
                    .overlay(Circle().strokeBorder(Layer.edge, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Refresh, and ask Claude Code and agy for the accounts' current usage")
            .accessibilityLabel("Refresh")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.top, 4)
    }

    private var subtitle: String {
        guard tab == .accounts else { return tab.heading.subtitle }
        switch model.provider {
        case .claude: return tab.heading.subtitle
        case .codex: return "Codex, signed in with ChatGPT"
        case .antigravity: return "Antigravity CLI (agy), one sign-in at a time"
        }
    }

    // MARK: - Tab bar

    /// The floating glass tab bar of iOS 26: the selected tab is a lighter capsule that slides.
    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(PopoverTab.allCases) { item in
                let selected = item == tab
                Button {
                    withAnimation(.snappy(duration: 0.3)) { tab = item }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon)
                            .font(.system(size: 16, weight: .medium))
                            .frame(height: 20)
                        Text(item.tabTitle)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? AnyShapeStyle(Tint.accentText) : AnyShapeStyle(.secondary))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background {
                        if selected {
                            Capsule()
                                .fill(Layer.selected)
                                .overlay(Capsule().strokeBorder(Layer.edge, lineWidth: 1))
                                .matchedGeometryEffect(id: "tab", in: tabCapsule)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.tabTitle)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Layer.group, in: Capsule())
        .overlay(Capsule().strokeBorder(Layer.edge, lineWidth: 1))
    }
}
