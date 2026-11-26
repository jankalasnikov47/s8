import Foundation

/// Usage of an OpenAI (Codex) account, from the rate limits the official Codex CLI writes into the
/// session logs of its `CODEX_HOME` (`sessions/YYYY/MM/DD/rollout-*.jsonl`, `token_count` events).
///
/// Nothing is fetched: these are the numbers Codex itself received during the account's last turn.
/// Every account keeps its own `sessions` folder, so a reading always belongs to that account.
public enum CodexUsage {
    /// The newest reading in `codexHome/sessions`: the logs changed in the last `days` days, most
    /// recently written first (a long session started days ago can hold the newest numbers).
    public static func latest(codexHome: URL, now: Date = Date(), days: Int = 8, maxFiles: Int = 40) -> ProfileUsage? {
        for candidate in recentLogs(codexHome: codexHome, since: now.addingTimeInterval(-Double(days) * 86_400)).prefix(maxFiles) {
            if let usage = lastReading(in: candidate) {
                return usage
            }
        }
        return nil
    }

    /// Every reading in the logs written since `since`, oldest first: the usage history of an
    /// account csub had not seen yet. Reads whole logs, so it runs once, off the main thread.
    public static func readings(codexHome: URL, since: Date) -> [ProfileUsage] {
        let needle = Data("\"token_count\"".utf8)
        var out: [ProfileUsage] = []
        for log in recentLogs(codexHome: codexHome, since: since) {
            guard let data = try? Data(contentsOf: log, options: .alwaysMapped) else { continue }
            for line in data.split(separator: 0x0A) where line.range(of: needle) != nil {
                if let usage = parse(line: String(decoding: line, as: UTF8.self)), usage.updatedAt >= since {
                    out.append(usage)
                }
            }
        }
        return out.sorted { $0.updatedAt < $1.updatedAt }
    }

    /// Session logs changed since `since`, most recently written first (a long session started
    /// days ago can hold the newest numbers).
    static func recentLogs(codexHome: URL, since oldest: Date) -> [URL] {
        let sessions = codexHome.appendingPathComponent("sessions", isDirectory: true)
        var candidates: [(url: URL, changed: Date)] = []

        // Day folders, newest first: sessions/2026/11/24/rollout-2026-11-24T19-58-58-<id>.jsonl
        outer: for year in sortedNames(in: sessions) {
            let yearURL = sessions.appendingPathComponent(year, isDirectory: true)
            for month in sortedNames(in: yearURL) {
                let monthURL = yearURL.appendingPathComponent(month, isDirectory: true)
                for day in sortedNames(in: monthURL) {
                    let dayURL = monthURL.appendingPathComponent(day, isDirectory: true)
                    if let date = dayDate(year: year, month: month, day: day), date < oldest.addingTimeInterval(-86_400) {
                        break outer
                    }
                    for file in sortedNames(in: dayURL) where file.hasSuffix(".jsonl") {
                        let url = dayURL.appendingPathComponent(file)
                        if let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, changed >= oldest {
                            candidates.append((url, changed))
                        }
                    }
                }
            }
        }
        return candidates.sorted { $0.changed > $1.changed }.map(\.url)
    }

    /// The last `token_count` event with a filled-in rate limit in one session log.
    static func lastReading(in file: URL, tailBytes: Int = 1_048_576) -> ProfileUsage? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }

        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            if let usage = parse(line: String(line)) {
                return usage
            }
        }
        return nil
    }

    /// One log line: `{"timestamp": "...", "type": "event_msg", "payload": {"type": "token_count", "rate_limits": {...}}}`.
    public static func parse(line: String) -> ProfileUsage? {
        guard let data = line.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["payload"] as? [String: Any],
              payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any] else {
            return nil
        }
        let at = (root["timestamp"] as? String).flatMap(parseDate) ?? Date()
        var fiveHour: RateWindow?
        var sevenDay: RateWindow?
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percent"] as? NSNumber)?.doubleValue else {
                continue
            }
            let minutes = (window["window_minutes"] as? NSNumber)?.doubleValue
            var resetsAt: Date?
            if let epoch = (window["resets_at"] as? NSNumber)?.doubleValue {
                resetsAt = Date(timeIntervalSince1970: epoch)
            } else if let seconds = (window["resets_in_seconds"] as? NSNumber)?.doubleValue {
                resetsAt = at.addingTimeInterval(seconds)
            }
            let reading = RateWindow(usedPercentage: used, resetsAt: resetsAt)
            // ChatGPT plans have a 5-hour window (300 minutes) and a weekly one (10080).
            if let minutes, minutes <= 24 * 60 {
                fiveHour = reading
            } else {
                sevenDay = reading
            }
        }
        guard fiveHour != nil || sevenDay != nil else { return nil }
        return ProfileUsage(fiveHour: fiveHour, sevenDay: sevenDay, updatedAt: at)
    }

    private static func sortedNames(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted(by: >)
    }

    private static func dayDate(year: String, month: String, day: String) -> Date? {
        guard let y = Int(year), let m = Int(month), let d = Int(day) else { return nil }
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        return Calendar(identifier: .gregorian).date(from: components)
    }

    private static func parseDate(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

/// Who an OpenAI account is signed in as, kept in `~/.config/csub/codex-accounts.json`.
///
/// The e-mail and plan come from the official `codex app-server` (`account/read`), asked again
/// whenever the account's `auth.json` changes. Its contents are never read: only whether it exists
/// and when it changed.
public struct CodexAccountInfo: Codable, Equatable, Sendable {
    public var email: String?
    /// As Codex reports it: "plus", "pro", "prolite", "team", …
    public var plan: String?
    /// Modification time of `auth.json` when this was read; a new sign-in changes it.
    public var authChangedAt: Date?
    public var checkedAt: Date
}

public enum CodexAccounts {
    public struct Status: Sendable {
        public let isSignedIn: Bool
        public let email: String?
        public let plan: String?
        /// The details are missing or older than the account's last sign-in.
        public let needsRefresh: Bool
    }

    public static func authFile(for profile: Profile) -> URL {
        URL(fileURLWithPath: profile.configDir, isDirectory: true).appendingPathComponent("auth.json")
    }

    static func authChangedAt(_ profile: Profile) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: authFile(for: profile).path))?[.modificationDate] as? Date
    }

    /// Signed in when Codex keeps a login file in the folder; the details come from the cache.
    public static func inspect(profile: Profile, paths: CSubPaths) -> Status {
        let changed = authChangedAt(profile)
        let cached = load(paths: paths)[profile.id]
        // The cache keeps whole seconds (ISO 8601); the file system has fractions.
        let current = cached.flatMap { info -> CodexAccountInfo? in
            guard let stamp = info.authChangedAt, let changed, abs(stamp.timeIntervalSince(changed)) < 1 else { return nil }
            return info
        }
        return Status(
            isSignedIn: changed != nil,
            email: current?.email,
            plan: current?.plan,
            needsRefresh: changed != nil && current == nil
        )
    }

    /// Asks the official `codex app-server` of this account who it is signed in as, and keeps the answer.
    @discardableResult
    public static func refresh(profile: Profile, paths: CSubPaths, codexBinary: String) -> CodexAccountInfo? {
        let changed = authChangedAt(profile)
        guard changed != nil,
              let answer = CodexAppServer.readAccount(codexHome: profile.configDir, binary: codexBinary) else {
            return nil
        }
        let info = CodexAccountInfo(email: answer.email, plan: answer.plan, authChangedAt: changed, checkedAt: Date())
        try? AtomicFile.withFileLock(at: paths.usageLockFile) {
            var all = load(paths: paths)
            all[profile.id] = info
            try save(all, paths: paths)
        }
        return info
    }

    public static func forget(profileId: String, paths: CSubPaths) {
        try? AtomicFile.withFileLock(at: paths.usageLockFile) {
            var all = load(paths: paths)
            if all.removeValue(forKey: profileId) != nil {
                try save(all, paths: paths)
            }
        }
    }

    /// "prolite" → "Pro Lite", "plus" → "Plus".
    public static func planName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "prolite", "pro_lite", "pro-lite": return "Pro Lite"
        case "edu": return "Edu"
        default: return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    static func load(paths: CSubPaths) -> [String: CodexAccountInfo] {
        guard let data = try? Data(contentsOf: paths.codexAccountsFile), !data.isEmpty,
              let all = try? CSubJSON.makeDecoder().decode([String: CodexAccountInfo].self, from: data) else {
            return [:]
        }
        return all
    }

    static func save(_ all: [String: CodexAccountInfo], paths: CSubPaths) throws {
        try AtomicFile.write(CSubJSON.makeEncoder().encode(all), to: paths.codexAccountsFile, permissions: 0o644)
    }
}

/// A short conversation with the official `codex app-server` over stdio (JSON-RPC, one message per
/// line): `initialize`, then `account/read`. The same interface IDE integrations use. Never asks
/// for a token.
public enum CodexAppServer {
    public struct Account: Sendable {
        public let email: String?
        public let plan: String?
    }

    /// `codexHome` is always passed on, also for `~/.codex`: under a `CSUB_HOME` fixture an unset
    /// `CODEX_HOME` would make Codex read the real `~/.codex`.
    public static func readAccount(codexHome: String, binary: String, timeout: TimeInterval = 20) -> Account? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server"]
        var env = ProcessInfo.processInfo.environment
        env["CODEX_HOME"] = codexHome
        process.environment = env
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        final class Reply: @unchecked Sendable {
            var buffer = Data()
            var account: Account?
            var done = false
            let lock = NSLock()
        }
        let reply = Reply()
        let finished = DispatchSemaphore(value: 0)
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            reply.lock.lock()
            defer { reply.lock.unlock() }
            if chunk.isEmpty {
                if !reply.done { reply.done = true; finished.signal() }
                return
            }
            reply.buffer.append(chunk)
            while let newline = reply.buffer.firstIndex(of: 0x0A) {
                let line = reply.buffer.subdata(in: reply.buffer.startIndex..<newline)
                reply.buffer.removeSubrange(reply.buffer.startIndex...newline)
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      (message["id"] as? NSNumber)?.intValue == 2 else {
                    continue
                }
                let result = message["result"] as? [String: Any]
                let account = result?["account"] as? [String: Any]
                reply.account = Account(
                    email: (account?["email"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    plan: (account?["planType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                )
                if !reply.done { reply.done = true; finished.signal() }
            }
        }

        do {
            try process.run()
        } catch {
            return nil
        }
        func send(_ object: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
            input.fileHandleForWriting.write(data + Data("\n".utf8))
        }
        send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "csub", "title": "csub", "version": "0.1.0"]]])
        send(["method": "initialized"])
        send(["id": 2, "method": "account/read", "params": [String: Any]()])

        _ = finished.wait(timeout: .now() + timeout)
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        reply.lock.lock()
        defer { reply.lock.unlock() }
        return reply.account
    }
}
