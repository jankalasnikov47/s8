import SwiftUI
import AppKit
import CSubCore

// MARK: - Design tokens

enum Metric {
    static let width: CGFloat = 360
    static let panelPadding: CGFloat = 12
    static let panelRadius: CGFloat = 30
    /// Close to the panel radius minus its padding, so the corners stay concentric.
    static let groupRadius: CGFloat = 22
    static let rowRadius: CGFloat = 18
    static let rowHeight: CGFloat = 44
}

enum Tint {
    /// Lime (Pen G10–G12): the app's own colour since it switches Claude and OpenAI accounts.
    static let accent = dynamic(
        light: NSColor(srgbRed: 0.518, green: 0.800, blue: 0.086, alpha: 1),
        dark: NSColor(srgbRed: 0.639, green: 0.902, blue: 0.208, alpha: 1)
    )
    /// The accent as text: lighter on dark glass, darker on light glass, for contrast.
    static let accentText = dynamic(
        light: NSColor(srgbRed: 0.247, green: 0.384, blue: 0.071, alpha: 1),
        dark: NSColor(srgbRed: 0.745, green: 0.949, blue: 0.392, alpha: 1)
    )
    /// Text and marks on an accent fill: white is too faint on lime.
    static let accentInk = Color(red: 0.102, green: 0.180, blue: 0.020)
    static let green = Color(nsColor: .systemGreen)
    static let orange = Color(nsColor: .systemOrange)
    static let red = Color(nsColor: .systemRed)

    /// Text stays neutral until quota runs low; the bar is always coloured.
    static func quota(remaining: Double) -> Color {
        if remaining <= 5 { return red }
        if remaining <= 25 { return orange }
        return .primary
    }

    static func bar(remaining: Double) -> Color {
        if remaining <= 5 { return red }
        if remaining <= 25 { return orange }
        return green
    }
}

/// The tinted layers that sit on the glass panel.
enum Layer {
    static let group = dynamic(light: NSColor(white: 1, alpha: 0.55), dark: NSColor(white: 1, alpha: 0.08))
    static let groupEdge = dynamic(light: NSColor(white: 1, alpha: 0.8), dark: NSColor(white: 1, alpha: 0.12))
    static let selected = dynamic(light: NSColor(white: 1, alpha: 0.85), dark: NSColor(white: 1, alpha: 0.14))
    static let separator = dynamic(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.12))
    static let track = dynamic(light: NSColor(white: 0, alpha: 0.12), dark: NSColor(white: 1, alpha: 0.14))
    /// Tints the panel's glass so small text stays readable over a busy desktop.
    static let panelTint = dynamic(light: NSColor(white: 1, alpha: 0.45), dark: NSColor(srgbRed: 0.08, green: 0.085, blue: 0.105, alpha: 0.55))

    /// A bright top edge fading down the sides: the specular rim of a glass shape.
    static let edge = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.5), location: 0),
            .init(color: .white.opacity(0.08), location: 0.45),
            .init(color: .white.opacity(0.22), location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

func dynamic(light: NSColor, dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    })
}

// MARK: - Building blocks

/// The panel's drop shadow, cut out under the panel so it does not darken the glass. The
/// window's own shadow cannot be used: for a glass shape it comes out as the window's rectangle.
struct OuterShadow<S: Shape>: View {
    let shape: S

    var body: some View {
        shape
            .fill(.black)
            .shadow(color: .black.opacity(0.30), radius: 18, y: 10)
            .mask {
                Rectangle()
                    .padding(-80)
                    .overlay { shape.blendMode(.destinationOut) }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// A lighter layer on the panel that holds rows.
struct LayerGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .background(Layer.group)
            .clipShape(RoundedRectangle(cornerRadius: Metric.groupRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Metric.groupRadius, style: .continuous)
                    .strokeBorder(Layer.groupEdge, lineWidth: 1)
            )
    }
}

struct SectionLabel: View {
    let text: String
    /// A quiet fact on the right, such as how old the readings are.
    let trailing: String?

    init(_ text: String, trailing: String? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
    }
}

struct RowSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Layer.separator)
            .frame(height: 1)
            .padding(.leading, 14)
    }
}

/// A row that brightens while pressed and, on the Mac, lightly on hover.
struct RowButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    var highlightsOnHover = true

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, cornerRadius: cornerRadius, highlightsOnHover: highlightsOnHover)
    }

    private struct RowBody: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let highlightsOnHover: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(
                    Color.primary.opacity(configuration.isPressed ? 0.12 : (isHovered && highlightsOnHover ? 0.05 : 0)),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .onHover { isHovered = $0 }
        }
    }
}

/// The primary action: a full-width capsule of accent-tinted system glass.
struct CapsuleButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Tint.accentInk)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .tint(Tint.accent)
    }
}

struct Badge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.2), in: Capsule())
            .fixedSize()
    }
}

/// A tinted card with an optional action, for states the user has to act on.
struct Callout: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(tint)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if let actionTitle, let action {
                CapsuleButton(title: actionTitle, action: action)
            }
        }
        .padding(14)
        .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: Metric.groupRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metric.groupRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.4), lineWidth: 1)
        )
    }
}

/// A short confirmation that drops in from the top and leaves by itself.
struct Toast: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Tint.green)
            Text(text)
                .lineLimit(1)
        }
        .font(.system(size: 12.5, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Layer.edge, lineWidth: 1))
    }
}

// MARK: - Page parts (Pen boards G06–G09)

/// A page body that scrolls only when it is taller than the screen allows. The ScrollView gets
/// an explicit height measured from its content: left to size itself, a ScrollView in a window
/// that hugs its content collapses to a strip.
struct FittedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @Binding var position: ScrollPosition
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollPosition($position)
        .scrollIndicators(contentHeight > maxHeight ? .automatic : .never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: max(1, min(contentHeight, maxHeight)))
    }
}

struct Footnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
    }
}

/// Title, a short subtitle under it, and a switch.
struct ToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(Tint.green)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

/// One option of a single choice, with the iOS trailing check mark.
struct ChoiceRow: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Tint.accentText)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .buttonStyle(RowButtonStyle(cornerRadius: 0))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The small rounded square that leads a row (skill, plugin, server).
struct GlyphTile: View {
    let systemImage: String
    var accent = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(accent ? AnyShapeStyle(Tint.accentText) : AnyShapeStyle(.primary))
            .frame(width: 28, height: 28)
            .background(
                accent ? AnyShapeStyle(Tint.accent.opacity(0.18)) : AnyShapeStyle(Layer.track),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
    }
}

/// An account's state for one MCP server: signed in, needs a sign-in, or not added.
struct AccountChip: View {
    let name: String
    let state: MCPAccountState

    private var style: (icon: String, tint: Color) {
        switch state {
        case .signedIn: return ("checkmark", Tint.green)
        case .needsSignIn: return ("key.fill", Tint.orange)
        case .notAdded, .local: return ("plus", .secondary)
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: style.icon)
                .font(.system(size: 8.5, weight: .bold))
            Text(name)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(style.tint)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(state == .notAdded ? AnyShapeStyle(Layer.track) : AnyShapeStyle(style.tint.opacity(0.18)), in: Capsule())
        .help(state == .signedIn ? "\(name): signed in" : state == .needsSignIn ? "\(name): needs a sign-in" : "\(name): not added")
    }
}

// MARK: - Provider switch (Pen G10–G12)

/// Claude or OpenAI: which tool's accounts the Accounts page shows. The reading next to each
/// name is that tool's selected account, share left.
struct ProviderSwitch: View {
    @Binding var selection: Provider
    let reading: (Provider) -> Double?
    @Namespace private var capsule

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Provider.allCases, id: \.self) { provider in
                let isSelected = provider == selection
                Button {
                    withAnimation(.snappy(duration: 0.3)) { selection = provider }
                } label: {
                    // Three tools share the width: the logo, then the share left give way first.
                    ViewThatFits(in: .horizontal) {
                        label(provider, isSelected: isSelected, logo: true, percent: true)
                        label(provider, isSelected: isSelected, logo: false, percent: true)
                        label(provider, isSelected: isSelected, logo: false, percent: false)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .contentShape(Capsule())
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Layer.selected)
                                .overlay(Capsule().strokeBorder(Layer.edge, lineWidth: 1))
                                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "provider", in: capsule)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(provider.displayName) accounts")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Layer.track, in: Capsule())
    }

    private func label(_ provider: Provider, isSelected: Bool, logo: Bool, percent: Bool) -> some View {
        HStack(spacing: 6) {
            if logo {
                ProviderLogo(provider: provider, size: 15, color: isSelected ? .primary : .secondary)
            }
            Text(provider.displayName)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize()
            if percent, let left = reading(provider) {
                Text("\(Int(left.rounded()))%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .secondary : .tertiary)
                    .fixedSize()
            }
        }
    }
}
