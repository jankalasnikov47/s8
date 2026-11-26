import AppKit
import CSubCore

@MainActor
final class S8AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // CSUB_APPEARANCE=light|dark forces one appearance, to check both without changing the system.
        switch ProcessInfo.processInfo.environment["CSUB_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        controller = StatusBarController(model: AppModel())
    }
}

@main
enum S8Main {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = S8AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
