import Foundation
import AppKit

public enum PrivateBrowser {
    public struct Target: Equatable, Sendable {
        public let bundleIdentifier: String
        public let appName: String
        public let appPath: String
        public let privateFlag: String

        public init(bundleIdentifier: String, appName: String, appPath: String, privateFlag: String) {
            self.bundleIdentifier = bundleIdentifier
            self.appName = appName
            self.appPath = appPath
            self.privateFlag = privateFlag
        }
    }

    public static let supportedBrowsers: [Target] = [
        Target(bundleIdentifier: "com.google.chrome", appName: "Google Chrome", appPath: "/Applications/Google Chrome.app", privateFlag: "--incognito"),
        Target(bundleIdentifier: "com.brave.browser", appName: "Brave Browser", appPath: "/Applications/Brave Browser.app", privateFlag: "--incognito"),
        Target(bundleIdentifier: "com.microsoft.edgemac", appName: "Microsoft Edge", appPath: "/Applications/Microsoft Edge.app", privateFlag: "--inprivate"),
        Target(bundleIdentifier: "org.mozilla.firefox", appName: "Firefox", appPath: "/Applications/Firefox.app", privateFlag: "--private-window"),
        Target(bundleIdentifier: "com.vivaldi.vivaldi", appName: "Vivaldi", appPath: "/Applications/Vivaldi.app", privateFlag: "--incognito"),
        Target(bundleIdentifier: "org.chromium.chromium", appName: "Chromium", appPath: "/Applications/Chromium.app", privateFlag: "--incognito"),
    ]

    public static func helperPath(paths: CSubPaths = .live()) -> URL {
        paths.shimDir.appendingPathComponent("csub-open-private")
    }

    @discardableResult
    public static func ensureHelperScript(
        paths: CSubPaths = .live(),
        csubExecutablePath: String
    ) throws -> URL {
        let escaped = csubExecutablePath.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/sh
        # Opens OAuth login URL in a private/incognito window so existing browser cookies are not reused.
        exec '\(escaped)' open-private "$@"
        """ + "\n"
        let url = helperPath(paths: paths)
        try AtomicFile.writeString(script, to: url, permissions: 0o755)
        return url
    }

    /// Resolves the best installed browser that supports opening a private/incognito window via CLI flags,
    /// preferring the user's default HTTPS browser.
    public static func resolvePrivateTarget(
        defaultBundleId: String? = detectDefaultHTTPSBrowserBundleId(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Target? {
        if let defaultBundleId = defaultBundleId?.lowercased(),
           let matched = supportedBrowsers.first(where: { $0.bundleIdentifier == defaultBundleId && fileExists($0.appPath) }) {
            return matched
        }
        return supportedBrowsers.first(where: { fileExists($0.appPath) })
    }

    public static func detectDefaultHTTPSBrowserBundleId() -> String? {
        guard let probe = URL(string: "https://claude.ai"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: probe),
              let bundle = Bundle(url: appURL) else {
            return nil
        }
        return bundle.bundleIdentifier?.lowercased()
    }

    /// Validates that `raw` is an HTTP(S) URL so `open-private` never forwards local file paths,
    /// non-web schemes or CLI flags to `/usr/bin/open` or the browser.
    public static func validatedBrowserURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host,
              !host.isEmpty else {
            throw CSubError.ioError("Refusing to open non-HTTP(S) URL in private browser.")
        }
        return url.absoluteString
    }

    /// Opens `urlString` in a fresh private/incognito browser window (falling back to default `open`).
    @discardableResult
    public static func openInPrivateWindow(_ urlString: String) throws -> String {
        let safeURL = try validatedBrowserURL(urlString)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")

        if let target = resolvePrivateTarget() {
            // `-n` ensures macOS passes `--args` even when the browser is already running.
            process.arguments = ["-na", target.appPath, "--args", target.privateFlag, safeURL]
            try process.run()
            process.waitUntilExit()
            return target.appName
        } else {
            process.arguments = [safeURL]
            try process.run()
            process.waitUntilExit()
            return "Default Browser"
        }
    }
}
