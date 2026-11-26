import Foundation

/// Opens a new Terminal window running a shell command (sign-ins, handoffs).
public enum TerminalApp {
    public static func run(_ shellCommand: String) throws {
        // Pass the command as an explicit osascript argument instead of interpolating into
        // AppleScript source, so quotes, backslashes and newlines can never break out.
        let script = """
        on run argv
            tell application "Terminal"
                activate
                do script (item 1 of argv)
            end tell
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, "--", shellCommand]
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "osascript exited with \(process.terminationStatus)"
            throw CSubError.ioError("Failed to open Terminal: \(errText)")
        }
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
