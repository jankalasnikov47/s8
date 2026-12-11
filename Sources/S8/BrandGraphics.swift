import SwiftUI
import AppKit
import CSubCore

enum ClaudePalette {
    /// Signature Anthropic / Claude warm terracotta accent.
    static let terracotta = Color(red: 0.851, green: 0.467, blue: 0.341)
    static let terracottaNS = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1.0)

    static func quotaColor(remainingPercentage: Double) -> Color {
        if remainingPercentage <= 5 { return .red }
        if remainingPercentage <= 25 { return .orange }
        return Color(red: 0.20, green: 0.76, blue: 0.46)
    }

    static func quotaNSColor(remainingPercentage: Double) -> NSColor {
        if remainingPercentage <= 5 { return .systemRed }
        if remainingPercentage <= 25 { return .systemOrange }
        return NSColor(srgbRed: 0.20, green: 0.76, blue: 0.46, alpha: 1.0)
    }
}

/// Each provider's own logo: the monochrome menu bar mark its desktop app ships (Claude.app's
/// `TrayIconTemplate`, ChatGPT.app's `chatgptTemplate`), read from the installed app at run time
/// so no logo is copied into this app. Nil when that app is not installed.
@MainActor
enum ProviderMark {
    private static var cache: [Provider: NSImage?] = [:]

    static func image(for provider: Provider) -> NSImage? {
        if let cached = cache[provider] { return cached }
        let (bundleIds, name): ([String], String)
        switch provider {
        case .claude:
            (bundleIds, name) = (["com.anthropic.claudefordesktop"], "TrayIconTemplate")
        case .codex:
            // ChatGPT.app is `com.openai.codex` since it took in Codex; `com.openai.chat` before.
            (bundleIds, name) = (["com.openai.codex", "com.openai.chat"], "chatgptTemplate")
        case .antigravity:
            // The Antigravity CLI ships no monochrome mark to borrow: the name says which it is.
            cache[provider] = .some(nil)
            return nil
        }
        let image = bundleIds.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .compactMap { Bundle(url: $0)?.image(forResource: name) }
            .first
        image?.isTemplate = true
        cache[provider] = image
        return image
    }
}

/// The provider's logo in the current foreground style. Without the desktop app: the drawn
/// Claude spark, or nothing for OpenAI (the name next to it still says which it is).
struct ProviderLogo: View {
    let provider: Provider
    var size: CGFloat = 14
    var color: Color = .primary

    var body: some View {
        if let image = ProviderMark.image(for: provider) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if provider == .claude {
            ClaudeSparkMark(color: color)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// Crisp vector rendering of the iconic Claude starburst mark.
struct ClaudeSparkMark: View {
    var color: Color = ClaudePalette.terracotta

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2
            let rayCount = 12

            for i in 0..<rayCount {
                let angle = (Double(i) / Double(rayCount)) * 2.0 * .pi - .pi / 2.0
                let isPrimary = i % 2 == 0
                let outerR = radius * (isPrimary ? 0.96 : 0.78)
                let innerR = radius * 0.14
                let halfWidthOuter = radius * (isPrimary ? 0.085 : 0.068)
                let halfWidthInner = radius * 0.055

                let cosA = cos(angle)
                let sinA = sin(angle)
                let perpX = -sinA
                let perpY = cosA

                var ray = Path()
                let p1 = CGPoint(
                    x: center.x + cosA * innerR + perpX * halfWidthInner,
                    y: center.y + sinA * innerR + perpY * halfWidthInner
                )
                let p2 = CGPoint(
                    x: center.x + cosA * outerR + perpX * halfWidthOuter,
                    y: center.y + sinA * outerR + perpY * halfWidthOuter
                )
                let tip = CGPoint(
                    x: center.x + cosA * (outerR + halfWidthOuter * 0.75),
                    y: center.y + sinA * (outerR + halfWidthOuter * 0.75)
                )
                let p3 = CGPoint(
                    x: center.x + cosA * outerR - perpX * halfWidthOuter,
                    y: center.y + sinA * outerR - perpY * halfWidthOuter
                )
                let p4 = CGPoint(
                    x: center.x + cosA * innerR - perpX * halfWidthInner,
                    y: center.y + sinA * innerR - perpY * halfWidthInner
                )

                ray.move(to: p1)
                ray.addLine(to: p2)
                ray.addQuadCurve(to: p3, control: tip)
                ray.addLine(to: p4)
                ray.closeSubpath()

                context.fill(ray, with: .color(color))
            }

            let coreR = radius * 0.21
            let coreRect = CGRect(
                x: center.x - coreR,
                y: center.y - coreR,
                width: coreR * 2,
                height: coreR * 2
            )
            context.fill(Path(ellipseIn: coreRect), with: .color(color))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Account badge featuring the Claude logo with subtle status ring.
struct ClaudeAccountBadge: View {
    let isActive: Bool
    let isSignedIn: Bool
    let isDuplicate: Bool
    var size: CGFloat = 28

    private var ringColor: Color {
        if !isSignedIn || isDuplicate { return .orange }
        if isActive { return ClaudePalette.terracotta }
        return Color.primary.opacity(0.08)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(ClaudePalette.terracotta.opacity(isActive ? 0.18 : 0.11))

            ClaudeSparkMark(color: ClaudePalette.terracotta)
                .frame(width: size * 0.62, height: size * 0.62)
                .opacity(isSignedIn ? 1.0 : 0.55)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(ringColor, lineWidth: isActive ? 1.4 : 0.7)
        )
    }
}

/// Reusable donut chart displaying remaining quota percentage (or `—` when not yet synced).
struct QuotaDonutView: View {
    let remainingPercentage: Double?
    var size: CGFloat = 34
    var lineWidth: CGFloat = 3.5
    var showSubtitle: Bool = false

    private var clampedFraction: Double {
        guard let remainingPercentage else { return 0 }
        return min(1.0, max(0.0, remainingPercentage / 100.0))
    }

    private var ringColor: Color {
        guard let remainingPercentage else { return Color.primary.opacity(0.2) }
        return ClaudePalette.quotaColor(remainingPercentage: remainingPercentage)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.10), lineWidth: lineWidth)

            if clampedFraction > 0 {
                Circle()
                    .trim(from: 0, to: clampedFraction)
                    .stroke(
                        ringColor,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }

            VStack(spacing: -1) {
                if let remainingPercentage {
                    Text("\(Int(remainingPercentage.rounded()))%")
                        .font(.system(size: showSubtitle ? size * 0.26 : size * 0.29, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(remainingPercentage <= 5 ? Color.red : Color.primary)
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)

                    if showSubtitle {
                        Text("left")
                            .font(.system(size: max(8, size * 0.17), weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("—")
                        .font(.system(size: showSubtitle ? size * 0.28 : size * 0.30, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tertiary)
                    if showSubtitle {
                        Text("sync")
                            .font(.system(size: max(7.5, size * 0.15), weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(width: size, height: size)
    }
}

/// Renders a sharp Retina donut chart `NSImage` for the macOS menu bar label.
enum MenuBarDonutRenderer {
    static func makeImage(remainingPercentage: Double?, isSignedIn: Bool = true) -> NSImage {
        let dimension: CGFloat = 15
        let size = NSSize(width: dimension, height: dimension)

        let image = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = 2.4
            let inset = lineWidth / 2 + 0.5
            let circleRect = rect.insetBy(dx: inset, dy: inset)
            let center = NSPoint(x: circleRect.midX, y: circleRect.midY)
            let radius = min(circleRect.width, circleRect.height) / 2

            // Track circle
            let trackPath = NSBezierPath(ovalIn: circleRect)
            trackPath.lineWidth = lineWidth
            NSColor.gray.withAlphaComponent(0.32).setStroke()
            trackPath.stroke()

            guard let remaining = remainingPercentage else {
                return true
            }

            let fraction = min(1.0, max(0.0, remaining / 100.0))
            guard fraction > 0.005 else {
                // Draw a tiny red dot at 12 o'clock when 0% left
                let dotRect = NSRect(x: center.x - 1.5, y: center.y + radius - 1.5, width: 3, height: 3)
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
                return true
            }

            let startAngle: CGFloat = 90
            let endAngle: CGFloat = 90 - CGFloat(fraction * 360.0)
            let arcPath = NSBezierPath()
            arcPath.appendArc(
                withCenter: center,
                radius: radius,
                startAngle: startAngle,
                endAngle: endAngle,
                clockwise: true
            )
            arcPath.lineWidth = lineWidth
            arcPath.lineCapStyle = .round

            let strokeColor: NSColor = isSignedIn
                ? ClaudePalette.quotaNSColor(remainingPercentage: remaining)
                : .systemOrange
            strokeColor.setStroke()
            arcPath.stroke()

            return true
        }

        image.isTemplate = false
        return image
    }
}
