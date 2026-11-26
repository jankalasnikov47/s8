import Foundation

/// Claude Code's own limit resets (`/limit-reset`, Pen board G18), as far as Claude Code keeps
/// them on disk in the account's `.claude.json`:
/// - whether they are offered: the feature flags `tengu_cedar_ember` (resets kept to use later)
///   and `tengu_nifty_lemur` (one 5-hour reset a week), `{"enabled": true}` when on;
/// - how many are left: the `cedar_ember` block of the saved usage reading, when Claude Code saved
///   one. It asks Anthropic for the count when `/limit-reset` runs and often does not save it, so
///   the count can be missing while resets are offered. csub never asks for it.
public struct LimitResets: Codable, Equatable, Sendable {
    public struct Grant: Codable, Equatable, Sendable {
        public var label: String
        public var resetsLeft: Int
        public var resetsTotal: Int
        public var endsAt: Date?
        public var paused: Bool
        public var usableNow: Bool
        /// Only usable once a limit is reached.
        public var useRequiresLimit: Bool
        /// "session" (the 5-hour limit), "weekly" or "full", when Claude Code says.
        public var type: String?
    }

    /// Resets kept to use later are offered to this account.
    public var keptOffered: Bool
    /// The once-a-week 5-hour reset is offered to this account.
    public var fiveHourOffered: Bool
    /// The kept resets in Claude Code's last saved usage reading; nil when it saved no count.
    public var grants: [Grant]?

    public init(keptOffered: Bool = false, fiveHourOffered: Bool = false, grants: [Grant]? = nil) {
        self.keptOffered = keptOffered
        self.fiveHourOffered = fiveHourOffered
        self.grants = grants
    }

    /// Resets left to use, when Claude Code saved a count.
    public var resetsLeft: Int? {
        grants.map { $0.filter { !$0.paused }.reduce(0) { $0 + $1.resetsLeft } }
    }

    /// The earliest "use by" of the resets left.
    public var soonestEnd: Date? {
        grants?.filter { !$0.paused && $0.resetsLeft > 0 }.compactMap(\.endsAt).min()
    }

    /// The row's value and the line under it: "2 left", "use by 3 Dec · run /limit-reset in Claude Code".
    public func summary(calendar: Calendar = .current) -> (value: String, detail: String) {
        if let left = resetsLeft, left > 0 {
            let by = soonestEnd.map { "use by \(Self.day($0, calendar: calendar)) · " } ?? ""
            return ("\(left) left", by + "run /limit-reset in Claude Code")
        }
        if resetsLeft == 0 {
            return ("None left", fiveHourOffered ? "5-hour reset once a week · /limit-reset" : "all kept resets are used")
        }
        if keptOffered {
            return ("Offered", "/limit-reset shows how many")
        }
        if fiveHourOffered {
            return ("1 a week", "5-hour reset · uses weekly quota · /limit-reset")
        }
        return ("None", "Not offered to this account")
    }

    /// "3 Dec".
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    /// Reads one account's `.claude.json` (`~/.claude.json` for `~/.claude`). Nil when Claude Code
    /// has not saved feature flags or a usage reading there yet: nothing is known.
    public static func inspect(claudeJson url: URL) -> LimitResets? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let features = (root["cachedGrowthBookFeatures"] as? [String: Any]) ?? (root["cachedFeatureFlags"] as? [String: Any])
        let utilization = (root["cachedUsageUtilization"] as? [String: Any])?["utilization"] as? [String: Any]
        guard features != nil || utilization != nil else { return nil }

        func enabled(_ flag: String) -> Bool {
            if let value = features?[flag] as? [String: Any] { return value["enabled"] as? Bool == true }
            return features?[flag] as? Bool == true
        }
        var resets = LimitResets(keptOffered: enabled("tengu_cedar_ember"), fiveHourOffered: enabled("tengu_nifty_lemur"))
        if let status = utilization?["cedar_ember"] as? [String: Any] {
            resets.grants = ((status["grants"] as? [[String: Any]]) ?? []).compactMap(grant)
            if status["eligible"] as? Bool == true { resets.keptOffered = true }
        }
        return resets
    }

    /// One grant as Claude Code reads it: `resets_left` is required, the rest has defaults.
    static func grant(_ raw: [String: Any]) -> Grant? {
        guard let left = (raw["resets_left"] as? NSNumber)?.intValue, left >= 0 else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let endsAt = (raw["ends_at"] as? String).flatMap { iso.date(from: $0) ?? plain.date(from: $0) }
        return Grant(
            label: raw["label"] as? String ?? "",
            resetsLeft: left,
            resetsTotal: (raw["resets_total"] as? NSNumber)?.intValue ?? left,
            endsAt: endsAt,
            paused: raw["paused"] as? Bool ?? false,
            usableNow: raw["usable_now"] as? Bool ?? false,
            useRequiresLimit: raw["use_requires_limit"] as? Bool ?? true,
            type: raw["type"] as? String
        )
    }
}
