import Foundation

// Google's Antigravity CLI (`agy`), through its official commands only.
//
// `agy` keeps one sign-in for the whole Mac (in the Keychain), not one per folder: there is no
// `CLAUDE_CONFIG_DIR` or `CODEX_HOME` to point at another account. So an Antigravity account in
// S8 is a Google account `agy` can be signed in as, and the selected one is whichever `agy` is
// signed in as right now. S8 asks the official `agy login --status` who that is, reads that
// account's quota with `agy usage --json`, and switches by running the official `agy logout` and
// `agy login` in Terminal, where you pick the Google account in the browser. It never reads,
// copies or swaps the sign-in itself.

/// Who `agy login --status` says is signed in.
public struct AntigravitySignIn: Equatable, Sendable {
    public var isSignedIn: Bool
    /// "Signed in as <email>": the Google account's e-mail.
    public var email: String?
    /// The part in brackets: the plan or kind of sign-in ("Google AI Pro", "Google Cloud /
    /// Enterprise, project: my-project").
    public var detail: String?

    public init(isSignedIn: Bool, email: String? = nil, detail: String? = nil) {
        self.isSignedIn = isSignedIn
        self.email = email
        self.detail = detail
    }

    /// A short label for the account's badge: "Pro", "Ultra", "Cloud".
    public var plan: String? { detail.flatMap(Self.planLabel) }

    /// A Google Cloud project (Enterprise or pay as you go) has no subscription quota to show.
    public var isCloudProject: Bool {
        guard let detail = detail?.lowercased() else { return false }
        return detail.contains("google cloud") || detail.contains("enterprise") || detail.contains("project:")
    }

    /// `agy login --status` prints "Signed in as <email>." or "Signed in as <email> (<detail>)."
    /// and exits 0 when signed in, 1 otherwise: the exit code decides, the line names who.
    public static func parse(output: String, exitCode: Int32) -> AntigravitySignIn {
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: "Signed in as ") else { continue }
            var rest = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            var detail: String?
            // "<who> (<detail>)." and possibly more after it: the brackets close at the last ")".
            if let open = rest.range(of: " ("), let close = rest.lastIndex(of: ")"), close > open.upperBound {
                detail = String(rest[open.upperBound..<close]).trimmingCharacters(in: .whitespaces)
                rest = String(rest[..<open.lowerBound])
            }
            while rest.hasSuffix(".") || rest.hasSuffix(",") { rest.removeLast() }
            let who = rest.trimmingCharacters(in: .whitespaces)
            let email = who.range(of: #"[A-Za-z0-9._%+'-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression).map { String(who[$0]) } ?? who
            // "Signed in as x … expired" with exit 1 is a sign-in that no longer works.
            return AntigravitySignIn(
                isSignedIn: exitCode == 0,
                email: email.isEmpty ? nil : email,
                detail: detail.flatMap { $0.isEmpty ? nil : $0 }
            )
        }
        return AntigravitySignIn(isSignedIn: exitCode == 0)
    }

    /// "Google AI Pro" → "Pro", "Google Cloud / Enterprise, project: x" → "Cloud".
    static func planLabel(_ detail: String) -> String? {
        let first = detail.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? detail
        let lowered = first.lowercased()
        if lowered.contains("google cloud") || lowered.contains("enterprise") { return "Cloud" }
        for prefix in ["Google AI ", "Google One AI ", "Google One ", "Gemini "] where first.hasPrefix(prefix) {
            let rest = String(first.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return first.isEmpty ? nil : first
    }
}

/// The quota of the signed-in account, from the official `agy usage --json` (the same as
/// `agy -p "/usage"`): model groups (Gemini, Claude and GPT, …), each with a 5-hour and a weekly
/// limit on Pro and Ultra plans, or a weekly one only on the free plan.
public enum AntigravityUsage {
    public enum Read: Equatable, Sendable {
        case reading(ProfileUsage)
        /// The account has no quota summary: a Google Cloud project (billed per use) or an API key.
        case noQuota(String)
        case failed(String)
    }

    /// One quota limit as `agy` reports it.
    struct Bucket: Equatable {
        var group: String
        var label: String
        /// The window's length; nil when neither its name nor its reset tells.
        var minutes: Int?
        var usedPercentage: Double
        var resetsAt: Date?
    }

    /// The 5-hour row takes windows of two to six hours; shorter ones are model limits of their own.
    static func isFiveHour(_ minutes: Int?) -> Bool { minutes.map { (2 * 60)...(6 * 60) ~= $0 } ?? false }
    static func isWeek(_ minutes: Int?) -> Bool { minutes.map { $0 >= 6 * 24 * 60 } ?? false }

    /// In a model group with one 5-hour or weekly limit known and one limit of unknown length, the
    /// unknown one is the other of the two.
    static func inferUnknownWindows(_ buckets: [Bucket], groups: [String]) -> [Bucket] {
        var out = buckets
        for group in groups {
            let indices = out.indices.filter { out[$0].group == group }
            let unknown = indices.filter { out[$0].minutes == nil }
            let known = indices.filter { out[$0].minutes != nil }
            guard unknown.count == 1, known.count == 1, let length = out[known[0]].minutes else { continue }
            if isFiveHour(length) {
                out[unknown[0]].minutes = 7 * 24 * 60
            } else if isWeek(length) {
                out[unknown[0]].minutes = 5 * 60
            }
        }
        return out
    }

    /// The JSON's shape is not documented, so this reads it loosely: every object with a
    /// `remaining_fraction` is a limit, named by its own `group_name` or by the object it sits in
    /// (a model group's `display_name`). Disabled limits and limits counted in requests only (no
    /// fraction) are left out. Nil when there is no limit at all.
    ///
    /// The model group with Gemini in its name (else the first) gives the 5-hour and weekly
    /// windows; the others' limits come as model limits, named "<group> · weekly" and so on.
    public static func parse(_ data: Data, now: Date = Date()) -> ProfileUsage? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var buckets: [Bucket] = []
        collect(root, group: nil, hint: nil, now: now, into: &buckets)
        guard !buckets.isEmpty else { return nil }

        var order: [String] = []
        for bucket in buckets where !order.contains(bucket.group) { order.append(bucket.group) }
        buckets = inferUnknownWindows(buckets, groups: order)
        let primary = order.first { $0.lowercased().contains("gemini") } ?? order[0]

        func tightest(_ list: [Bucket]) -> Bucket? { list.max { $0.usedPercentage < $1.usedPercentage } }
        var mine = buckets.filter { $0.group == primary }
        // Limits named by no group: the ones that say Gemini, when some do.
        if primary.isEmpty, mine.contains(where: { $0.label.lowercased().contains("gemini") }) {
            mine = mine.filter { $0.label.lowercased().contains("gemini") }
        }
        let five = tightest(mine.filter { isFiveHour($0.minutes) })
        let week = tightest(mine.filter { isWeek($0.minutes) })

        var scoped: [ScopedRateWindow] = []
        var taken = Set<String>()
        for bucket in buckets where bucket != five && bucket != week {
            // Another limit of the main group goes by its own name: "<group> · 5-hour" is the main row.
            let kind = bucket.minutes.map(kindName)
            var name = bucket.group.isEmpty || kind == nil || (bucket.group == primary && !bucket.label.isEmpty)
                ? [bucket.group, bucket.label].filter { !$0.isEmpty }.joined(separator: " · ")
                : "\(bucket.group) · \(kind!)"
            if name.isEmpty || taken.contains(name.lowercased()) {
                name = [bucket.group, bucket.label].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            guard !name.isEmpty, !taken.contains(name.lowercased()) else { continue }
            taken.insert(name.lowercased())
            scoped.append(ScopedRateWindow(
                name: name,
                usedPercentage: bucket.usedPercentage,
                resetsAt: bucket.resetsAt,
                // Unknown length counts as weekly, as model limits always did.
                windowMinutes: bucket.minutes.flatMap { isWeek($0) ? nil : $0 }
            ))
        }

        return ProfileUsage(
            fiveHour: five.map { RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt) },
            sevenDay: week.map { RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt) },
            scopedLimits: scoped.isEmpty ? nil : scoped,
            // `agy usage` lists every limit the account has: a window it leaves out does not apply.
            isComplete: true,
            windowsLabel: primary.isEmpty ? nil : primary,
            updatedAt: now
        )
    }

    /// The outcome of `agy usage --json`: a reading, an account without quota, or a failure.
    public static func read(status: Int32, output: String, errors: String, now: Date = Date()) -> Read {
        let text = (output + "\n" + errors).lowercased()
        if text.contains("no quota summary") || text.contains("has no account quota") || text.contains("no account quota") {
            return .noQuota("This account has no quota limits (a Google Cloud project or an API key is billed per use).")
        }
        if let usage = parse(Data(output.utf8), now: now) {
            return .reading(usage)
        }
        let message = errors.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces)
        if status == 0 {
            return .failed("agy usage reported no quota limits.")
        }
        return .failed(message.flatMap { $0.isEmpty ? nil : $0 } ?? "agy usage exited with \(status).")
    }

    // MARK: - Reading the JSON

    private static let groupKeys = ["group_name", "groupName", "model_group", "modelGroup", "group"]
    private static let nameKeys = ["display_name", "displayName", "group_name", "groupName", "name", "title"]
    private static let labelKeys = ["window", "window_id", "windowId", "bucket_id", "bucketId", "display_name", "displayName",
                                    "name", "description", "limit_type", "limitType", "type"]

    /// `hint`: the key the value sits under (`"five_hour": {…}`), which may name its window.
    private static func collect(_ value: Any, group: String?, hint: String?, now: Date, into out: inout [Bucket]) {
        if let list = value as? [Any] {
            for item in list { collect(item, group: group, hint: hint, now: now, into: &out) }
            return
        }
        guard let object = value as? [String: Any] else { return }
        // A group may carry a fraction of its own besides its limits: the limits count then.
        if let fraction = number(object["remaining_fraction"] ?? object["remainingFraction"]),
           !object.values.contains(where: holdsBuckets) {
            guard (object["disabled"] as? Bool) != true else { return }
            let own = groupKeys.lazy.compactMap { text(object[$0]) }.first
            let labels = labelKeys.compactMap { text(object[$0]) } + [hint].compactMap { $0 }
            let resetsAt = date(object["reset_time"] ?? object["resetTime"] ?? object["resets_at"] ?? object["resetsAt"] ?? object["reset_at"], now: now)
                ?? number(object["resets_in_seconds"] ?? object["reset_in_seconds"]).map { now.addingTimeInterval($0) }
            let used = (1 - min(1, max(0, fraction))) * 100
            out.append(Bucket(
                group: own ?? group ?? "",
                label: text(object["display_name"] ?? object["displayName"] ?? object["name"]) ?? labels.first ?? "",
                minutes: windowMinutes(labels: labels, resetsAt: resetsAt, now: now),
                usedPercentage: (used * 100).rounded() / 100,
                resetsAt: resetsAt
            ))
            return
        }
        let here = nameKeys.lazy.compactMap { text(object[$0]) }.first ?? group
        for key in object.keys.sorted() {
            collect(object[key]!, group: here, hint: key, now: now, into: &out)
        }
    }

    /// The window's length from its name ("5h", "5-hour", "24-hour", "7d", "WEEKLY", "18000s"),
    /// else from how soon it resets; nil when neither tells (a full limit that has not started).
    static func windowMinutes(labels: [String], resetsAt: Date?, now: Date) -> Int? {
        for label in labels.map({ $0.lowercased().replacingOccurrences(of: "_", with: " ") }) {
            if let minutes = explicitLength(label) { return minutes }
            func has(_ needles: String...) -> Bool { needles.contains { label.contains($0) } }
            if has("week") { return 7 * 24 * 60 }
            if has("daily", "day") { return 24 * 60 }
            if has("hourly") { return 60 }
            if has("five") { return 5 * 60 }
        }
        if let resetsAt {
            let left = resetsAt.timeIntervalSince(now)
            if left <= 6 * 3600 { return 5 * 60 }
            if left <= 26 * 3600 { return 24 * 60 }
            return 7 * 24 * 60
        }
        return nil
    }

    /// "5h", "5-hour", "24 hours", "7d", "1w", "18000s" in a label, in minutes.
    static func explicitLength(_ label: String) -> Int? {
        let pattern = #"(\d+(?:\.\d+)?)\s*-?\s*(weeks?|w|days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b"#
        guard let match = label.range(of: pattern, options: .regularExpression) else { return nil }
        let found = String(label[match])
        guard let numberRange = found.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression),
              let amount = Double(found[numberRange]) else { return nil }
        let unit = found[numberRange.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        let minutes: Double
        switch unit.first {
        case "w": minutes = amount * 7 * 24 * 60
        case "d": minutes = amount * 24 * 60
        case "h": minutes = amount * 60
        case "m": minutes = amount
        case "s": minutes = amount / 60
        default: return nil
        }
        return minutes >= 1 ? Int(minutes.rounded()) : nil
    }

    /// "5-hour", "1-hour", "daily", "weekly", "3-day": a window's length as a limit's name.
    static func kindName(_ minutes: Int) -> String {
        if minutes >= 24 * 60, minutes % (24 * 60) == 0 {
            switch minutes / (24 * 60) {
            case 1: return "daily"
            case 7: return "weekly"
            case let days: return "\(days)-day"
            }
        }
        if isWeek(minutes) { return "weekly" }
        return minutes % 60 == 0 ? "\(minutes / 60)-hour" : "\(minutes)-minute"
    }

    /// An array of objects (or an object) with a `remaining_fraction` somewhere inside.
    private static func holdsBuckets(_ value: Any) -> Bool {
        if let list = value as? [Any] { return list.contains(where: holdsBuckets) }
        guard let object = value as? [String: Any] else { return false }
        if object["remaining_fraction"] != nil || object["remainingFraction"] != nil { return true }
        return object.values.contains(where: holdsBuckets)
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A JSON number. Not `is Bool`: a bridged 0 or 1 passes that too.
    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.doubleValue
        }
        if let string = value as? String { return Double(string) }
        return nil
    }

    /// RFC 3339 with any number of fraction digits (Go and protobuf write nine), epoch seconds or
    /// milliseconds, or a protobuf `{seconds, nanos}`.
    static func date(_ value: Any?, now: Date) -> Date? {
        switch value {
        case let string as String:
            return parseTimestamp(string)
        case let number as NSNumber:
            let seconds = number.doubleValue
            guard seconds > 0 else { return nil }
            return Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
        case let object as [String: Any]:
            guard let seconds = number(object["seconds"]) else { return nil }
            return Date(timeIntervalSince1970: seconds + (number(object["nanos"]) ?? 0) / 1e9)
        default:
            return nil
        }
    }

    static func parseTimestamp(_ raw: String) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dot = text.firstIndex(of: "."), text[..<dot].contains("T") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            let millis = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
            text = String(text[..<dot]) + "." + millis + String(text[text.index(after: dot)...].dropFirst(digits.count))
        }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

// MARK: - What S8 keeps

/// The Google account an Antigravity account signs in as. Names only, no tokens.
public struct AntigravityAccountInfo: Codable, Equatable, Sendable {
    public var email: String
    /// "Pro", "Ultra", "Cloud": from `agy login --status`.
    public var plan: String?
    /// `agy usage` said the account has no quota (a Google Cloud project, billed per use).
    public var hasNoQuota: Bool?

    public init(email: String, plan: String? = nil, hasNoQuota: Bool? = nil) {
        self.email = email
        self.plan = plan
        self.hasNoQuota = hasNoQuota
    }
}

/// `~/.config/csub/antigravity-accounts.json`: who `agy` is signed in as, as last seen, and the
/// Google account of each Antigravity account.
public struct AntigravityState: Codable, Equatable, Sendable {
    /// The e-mail `agy login --status` last named; nil while signed out or never asked.
    public var signedInEmail: String?
    /// The plan or kind of that sign-in, as `agy` words it.
    public var signedInDetail: String?
    /// `agy` was asked at least once.
    public var isKnown: Bool
    /// Profile id → its Google account.
    public var accounts: [String: AntigravityAccountInfo]

    public init(signedInEmail: String? = nil, signedInDetail: String? = nil, isKnown: Bool = false, accounts: [String: AntigravityAccountInfo] = [:]) {
        self.signedInEmail = signedInEmail
        self.signedInDetail = signedInDetail
        self.isKnown = isKnown
        self.accounts = accounts
    }

    /// The account that signs in as `email`.
    public func profileId(forEmail email: String?, among profiles: [Profile]) -> String? {
        guard let email = email?.lowercased(), !email.isEmpty else { return nil }
        return profiles.first { $0.provider == .antigravity && accounts[$0.id]?.email.lowercased() == email }?.id
    }
}

public enum AntigravityAccounts {
    public static func load(paths: CSubPaths) -> AntigravityState {
        guard let data = try? Data(contentsOf: paths.antigravityAccountsFile), !data.isEmpty,
              let state = try? CSubJSON.makeDecoder().decode(AntigravityState.self, from: data) else {
            return AntigravityState()
        }
        return state
    }

    /// Writes only a change: the app watches the folder.
    static func save(_ state: AntigravityState, paths: CSubPaths) throws {
        guard state != load(paths: paths) else { return }
        try AtomicFile.write(CSubJSON.makeEncoder().encode(state), to: paths.antigravityAccountsFile, permissions: 0o644)
    }

    /// Changes the file under the usage lock, the lock `CSubStore.removeProfile` holds too.
    public static func update(paths: CSubPaths, _ change: (inout AntigravityState) throws -> Void) throws {
        try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var state = load(paths: paths)
            try change(&state)
            try save(state, paths: paths)
        }
    }

    public static func forget(profileId: String, paths: CSubPaths) {
        try? update(paths: paths) { $0.accounts.removeValue(forKey: profileId) }
    }
}

// MARK: - Asking agy

public enum AntigravityCLI {
    /// The real `agy`. Under a `CSUB_HOME` fixture only an explicit `CSUB_REAL_AGY`: `agy` has no
    /// folder setting, so it would answer for the real sign-in, not the fixture's.
    public static func findBinary(
        paths: CSubPaths = .live(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if isFixture(environment: environment) {
            return nil
        }
        return ShimInstaller.findRealBinary(named: "agy", override: "CSUB_REAL_AGY", paths: paths, environment: environment)
    }

    /// A `CSUB_HOME` fixture without a stand-in agy: what it holds is shown as it is.
    public static func isFixture(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        !(environment["CSUB_HOME"] ?? "").isEmpty && (environment["CSUB_REAL_AGY"] ?? "").isEmpty
    }

    /// Runs `agy` with `arguments`, without input, from the home folder. Nil when it could not
    /// start or did not finish within `timeout`.
    public static func run(
        _ binary: String,
        _ arguments: [String],
        paths: CSubPaths = .live(),
        timeout: TimeInterval = 45
    ) -> (status: Int32, output: String, errors: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.currentDirectoryURL = paths.homeDirectory
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return nil
        }
        final class Box: @unchecked Sendable { var out = Data(); var err = Data() }
        let box = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.out = output.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.err = errors.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        guard group.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: box.out, as: UTF8.self), String(decoding: box.err, as: UTF8.self))
    }

    /// Who `agy` is signed in as (`agy login --status`); nil when it could not be asked.
    public static func signIn(binary: String, paths: CSubPaths = .live()) -> AntigravitySignIn? {
        guard let result = run(binary, ["login", "--status"], paths: paths, timeout: 30) else { return nil }
        return AntigravitySignIn.parse(output: result.output + "\n" + result.errors, exitCode: result.status)
    }

    /// The signed-in account's quota (`agy usage --json`). Uses no model quota.
    public static func usage(binary: String, paths: CSubPaths = .live(), now: Date = Date()) -> AntigravityUsage.Read {
        guard let result = run(binary, ["usage", "--json"], paths: paths) else {
            return .failed("agy usage did not answer.")
        }
        return AntigravityUsage.read(status: result.status, output: result.output, errors: result.errors, now: now)
    }

    /// `agy` processes running now: sessions, `agy acp` servers of editors and the remote-control
    /// daemon. They all use the one sign-in, so a switch moves them too.
    public static func runningCount() -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "agy"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return 0 }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let own = ProcessInfo.processInfo.processIdentifier
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 != own }
            .count
    }
}

// MARK: - Bringing S8 in line with agy

public enum AntigravitySync {
    public struct Outcome: Equatable, Sendable {
        /// What `agy login --status` said.
        public var signIn: AntigravitySignIn
        /// The Antigravity account `agy` is signed in as, when it is one of S8's.
        public var activeProfileId: String?
        /// Signed in as a Google account none of S8's accounts use.
        public var unknownEmail: String?
        /// The quota read for the signed-in account, when it was read.
        public var usage: AntigravityUsage.Read?
    }

    /// Takes in what `agy` said: the selected Antigravity account becomes the one it is signed in
    /// as (none when it is signed out, or signed in as an account S8 does not know), and the quota
    /// read is that account's. Writes only what changed, under the usage lock `removeProfile`
    /// holds too, so an account removed meanwhile is never selected. `observedAt`, when agy was
    /// asked: an answer a newer one already replaced (a `csub login` that finished meanwhile) is
    /// dropped, and the outcome tells what is on disk.
    @discardableResult
    public static func apply(
        signIn: AntigravitySignIn,
        usage: AntigravityUsage.Read?,
        store: CSubStore,
        observedAt: Date? = nil,
        now: Date = Date()
    ) throws -> Outcome {
        let paths = store.paths
        var matched: String?
        var superseded = false
        try AntigravityAccounts.update(paths: paths) { state in
            if let observedAt, let changed = modificationDate(paths.antigravityAccountsFile), changed > observedAt {
                superseded = true
                return
            }
            let profiles = try store.loadProfiles().profiles.filter { $0.provider == .antigravity }
            state.isKnown = true
            state.signedInEmail = signIn.isSignedIn ? signIn.email : nil
            state.signedInDetail = signIn.isSignedIn ? signIn.detail : nil
            matched = signIn.isSignedIn ? state.profileId(forEmail: signIn.email, among: profiles) : nil
            var clearReading = false
            if let id = matched, var info = state.accounts[id] {
                if let plan = signIn.plan { info.plan = plan }
                switch usage {
                case .reading?:
                    info.hasNoQuota = nil
                case .noQuota?:
                    info.hasNoQuota = true
                    clearReading = true
                default:
                    break
                }
                state.accounts[id] = info
            }
            if try store.loadActiveProfileId(provider: .antigravity) != matched {
                if let id = matched {
                    try store.saveActiveProfileId(id, provider: .antigravity)
                } else {
                    try store.clearActiveProfile(provider: .antigravity)
                }
            }
            // No quota now: an older reading (from another plan) is not shown as current.
            if clearReading, let id = matched {
                var stored = (try? store.loadUsage()) ?? UsageFile()
                if stored.profiles.removeValue(forKey: id) != nil {
                    try store.saveUsage(stored)
                }
            }
        }
        if superseded {
            let state = AntigravityAccounts.load(paths: paths)
            let active = try store.loadActiveProfileId(provider: .antigravity)
            let onDisk = AntigravitySignIn(isSignedIn: state.signedInEmail != nil, email: state.signedInEmail, detail: state.signedInDetail)
            return Outcome(signIn: onDisk, activeProfileId: active, unknownEmail: active == nil ? state.signedInEmail : nil, usage: nil)
        }
        if let matched, case .reading(let reading)? = usage {
            try store.recordCompleteUsage(profileId: matched, reading, now: now)
        }
        let unknown = signIn.isSignedIn && matched == nil ? signIn.email : nil
        return Outcome(signIn: signIn, activeProfileId: matched, unknownEmail: unknown, usage: matched == nil ? nil : usage)
    }

    /// Asks the official `agy` who is signed in and, when that is one of S8's accounts and
    /// `readUsage` is set, its quota; then applies it. Nil when `agy` could not be asked.
    @discardableResult
    public static func refresh(store: CSubStore, binary: String, readUsage: Bool = true, now: Date = Date()) -> Outcome? {
        let asked = Date()
        guard let signIn = AntigravityCLI.signIn(binary: binary, paths: store.paths) else { return nil }
        var answer = signIn
        var usage: AntigravityUsage.Read?
        if readUsage, signIn.isSignedIn {
            let profiles = ((try? store.loadProfiles().profiles) ?? []).filter { $0.provider == .antigravity }
            if AntigravityAccounts.load(paths: store.paths).profileId(forEmail: signIn.email, among: profiles) != nil {
                let read = AntigravityCLI.usage(binary: binary, paths: store.paths, now: now)
                // agy reports whoever is signed in when it answers: the quota counts only when
                // that is still the account asked about.
                if let after = AntigravityCLI.signIn(binary: binary, paths: store.paths) {
                    if after.isSignedIn, after.email?.lowercased() == signIn.email?.lowercased() {
                        usage = read
                    } else {
                        answer = after
                    }
                }
            }
        }
        return try? apply(signIn: answer, usage: usage, store: store, observedAt: asked, now: now)
    }

    /// Makes `profileId` the account for `email` after it signed in (`csub add`, `csub login`):
    /// an account signs in as one Google account, and no other account keeps the same one. An
    /// account that changes Google account drops the readings of the one before.
    public static func assign(email: String, plan: String?, to profileId: String, store: CSubStore) throws {
        var changed: Set<String> = []
        try AntigravityAccounts.update(paths: store.paths) { state in
            for (id, info) in state.accounts where id != profileId && info.email.lowercased() == email.lowercased() {
                state.accounts.removeValue(forKey: id)
                changed.insert(id)
            }
            var info = state.accounts[profileId] ?? AntigravityAccountInfo(email: email)
            if state.accounts[profileId] == nil || info.email.lowercased() != email.lowercased() {
                info = AntigravityAccountInfo(email: email)
                changed.insert(profileId)
            }
            if let plan { info.plan = plan }
            state.accounts[profileId] = info
        }
        for id in changed {
            try store.forgetUsage(profileId: id)
            UsageHistory.forget(profileId: id, paths: store.paths)
        }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

extension CSubStore {
    /// Selects `id` for `provider` only when it is an account of that tool: one removed meanwhile
    /// is not selected, and never lands in another tool's file. Takes no lock.
    public func saveActiveProfileId(_ id: String, provider: Provider) throws {
        guard let profile = try loadProfiles().profiles.first(where: { $0.id == id && $0.provider == provider }) else { return }
        try AtomicFile.writeString(profile.configDir.isEmpty ? "" : "\(profile.configDir)\n", to: paths.activeDirFile(for: provider), permissions: 0o644)
        try AtomicFile.writeString("\(id)\n", to: paths.activeFile(for: provider), permissions: 0o644)
    }

    /// Drops an account's last reading from usage.json.
    public func forgetUsage(profileId: String) throws {
        try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var usage = (try? loadUsage()) ?? UsageFile()
            if usage.profiles.removeValue(forKey: profileId) != nil {
                try saveUsage(usage)
            }
        }
    }

    /// Keeps a reading that lists every limit the account has (Antigravity's): it replaces the
    /// last one whole, since a window it leaves out does not apply. Also kept for the history.
    public func recordCompleteUsage(profileId: String, _ reading: ProfileUsage, now: Date = Date()) throws {
        try AtomicFile.withFileLock(at: paths.usageLockFile) {
            var usage = (try? loadUsage()) ?? UsageFile()
            usage.profiles[profileId] = reading
            try saveUsage(usage)
        }
        UsageHistory.record(reading, profileId: profileId, paths: paths, now: now)
    }
}
