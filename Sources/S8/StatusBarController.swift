import AppKit
import Combine
import SwiftUI
import CSubCore

/// The menu bar item and the panel that hangs under it.
///
/// SwiftUI's `MenuBarExtra` window draws its own background with a fixed shape, so the design's
/// glass panel (30 pt corners, its own tint) cannot be drawn there. A transparent borderless
/// panel can: a glass shape inside it shows what is on screen behind the window.
@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel = PopoverPanel()
    private let hosting: NSHostingController<MenuBarPopoverView>
    private var subscriptions: Set<AnyCancellable> = []
    private var outsideClickMonitor: Any?
    /// The panel's top edge in screen coordinates; height changes grow downwards from it.
    private var anchorTop: CGFloat = 0

    init(model: AppModel) {
        self.model = model
        hosting = NSHostingController(rootView: MenuBarPopoverView(model: model))
        super.init()

        hosting.rootView = MenuBarPopoverView(model: model, onHeightChange: { [weak self] height in
            self?.setPanelHeight(height)
        })
        // No layout constraints from the content: the panel is sized here, top edge anchored.
        hosting.sizingOptions = []
        panel.contentView = hosting.view
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        model.reopenPanel = { [weak self] in
            guard let self, !self.isOpen else { return }
            self.open()
        }

        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        statusItem.button?.imagePosition = .imageLeading

        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLabel() }
            .store(in: &subscriptions)
        updateLabel()
    }

    /// One ring and reading per provider with a selected account (Pen G10): the account name
    /// too when there is only one, just the share left when Claude and OpenAI sit side by side.
    private func updateLabel() {
        guard let button = statusItem.button else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let readings = model.menuBarReadings
        func ring(_ reading: (provider: Provider, snapshot: ProfileSnapshot, remaining: Double?)) -> NSImage {
            MenuBarDonutRenderer.makeImage(remainingPercentage: reading.remaining, isSignedIn: reading.snapshot.isSignedIn)
        }
        func share(_ remaining: Double?) -> String {
            remaining.map { "\(Int($0.rounded()))%" } ?? "—"
        }

        guard let first = readings.first else {
            button.image = MenuBarDonutRenderer.makeImage(remainingPercentage: nil)
            button.attributedTitle = NSAttributedString(string: " csub", attributes: [.font: font])
            button.toolTip = "S8: no account selected"
            return
        }
        button.image = ring(first)
        if readings.count == 1 {
            let name = first.snapshot.profile.name
            let title = first.remaining == nil ? name : "\(name) \(share(first.remaining))"
            button.attributedTitle = NSAttributedString(string: " " + title, attributes: [.font: font])
        } else {
            let title = NSMutableAttributedString(string: " \(share(first.remaining))  ", attributes: [.font: font])
            for reading in readings.dropFirst() {
                let attachment = NSTextAttachment()
                attachment.image = ring(reading)
                attachment.bounds = NSRect(x: 0, y: -3, width: 15, height: 15)
                title.append(NSAttributedString(attachment: attachment))
                title.append(NSAttributedString(string: " \(share(reading.remaining))", attributes: [.font: font]))
            }
            button.attributedTitle = title
        }
        button.toolTip = readings
            .map { "\($0.provider.displayName): \($0.snapshot.profile.name), \($0.remaining.map { "\(Int($0.rounded()))% left" } ?? "no usage yet")" }
            .joined(separator: "\n")
    }

    // MARK: - Open and close

    /// Open, or opening: the panel stays visible for a moment while it animates closed.
    private var isOpen = false
    /// Bumped by every open, so a close animation that ends after a reopen leaves the panel up.
    private var generation = 0

    @objc private func toggle() {
        isOpen ? close() : open()
    }

    private func open() {
        isOpen = true
        generation += 1
        model.refresh()
        // The window is larger than the glass by a clear margin on every side (for the shadow),
        // so the glass itself is placed 6 pt under the menu bar and centred on the item.
        let margin = MenuBarPopoverView.shadowMargin
        let anchor = anchorRect()
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        // Glass from 6 pt under the menu bar to 12 pt above the screen's bottom edge or Dock.
        model.availableHeight = (min(anchor.minY, visible.maxY) - 6) - (visible.minY + 12)
        hosting.view.layoutSubtreeIfNeeded()
        let size = hosting.sizeThatFits(in: NSSize(width: MenuBarPopoverView.windowWidth, height: 10_000))

        anchorTop = min(anchor.minY, visible.maxY) - 6 + margin
        let x = min(max(anchor.midX - size.width / 2, visible.minX + 8 - margin), visible.maxX - size.width - 8 + margin)
        panel.setFrame(NSRect(x: x, y: anchorTop - size.height, width: size.width, height: size.height), display: true)

        statusItem.button?.highlight(true)
        panel.makeKeyAndOrderFront(nil)
        // The window is up with the content still folded away; the next frame springs it open.
        DispatchQueue.main.async { [model] in
            withAnimation(MenuBarPopoverView.openAnimation) { model.isPresented = true }
        }
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.close() }
            }
        }
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        statusItem.button?.highlight(false)
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        withAnimation(MenuBarPopoverView.closeAnimation) { model.isPresented = false }
        let closing = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + MenuBarPopoverView.closeDuration) { [weak self] in
            guard let self, !self.isOpen, self.generation == closing else { return }
            self.panel.orderOut(nil)
        }
    }

    /// The clicked menu bar item in screen coordinates. Every display shows a copy of the item,
    /// so the click's own window is preferred over the status item's.
    private func anchorRect() -> NSRect {
        let mouse = NSEvent.mouseLocation
        for window in [NSApp.currentEvent?.window, statusItem.button?.window].compactMap({ $0 }) {
            if window.frame.insetBy(dx: -2, dy: -2).contains(mouse) {
                return window.frame
            }
        }
        return statusItem.button?.window?.frame ?? NSRect(origin: mouse, size: .zero)
    }

    /// The add form, a warning card or another account changes the content height: the panel
    /// keeps its top edge under the menu bar and grows downwards.
    private func setPanelHeight(_ height: CGFloat) {
        guard panel.isVisible, abs(height - panel.frame.height) > 0.5 else { return }
        panel.setFrame(
            NSRect(x: panel.frame.minX, y: anchorTop - height, width: panel.frame.width, height: height),
            display: true
        )
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

/// A borderless, transparent panel that can still take the keyboard, for the name field.
private final class PopoverPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        // The shadow is drawn by the content: see OuterShadow.
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.transient, .canJoinAllSpaces, .fullScreenAuxiliary]
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }

    /// Escape.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
