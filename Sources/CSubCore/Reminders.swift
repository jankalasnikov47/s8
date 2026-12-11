import Foundation

/// "personal: weekly limit resets in 1h", so heavy work can be planned around fresh windows
/// (Pen board G17). Posted by the menu bar app; the rules switch `remindResets` turns it off.
public struct ResetReminder: Equatable, Sendable {
    /// One reminder per account and limit: "<profile id>|weekly".
    public let key: String
    public let profileId: String
    public let provider: Provider
    public let resetsAt: Date
    public let title: String
    public let body: String
}

public enum ResetReminders {
    /// How long before a reset the reminder comes.
    public static let lead: TimeInterval = 3600

    /// The resets within `lead` of `now`: every weekly and model limit, and a 5-hour limit only
    /// when it ran out (it resets every few hours otherwise). Accounts not signed in are skipped.
    public static func due(
        snapshots: [ProfileSnapshot],
        now: Date,
        thresholdPercent: Double,
        lead: TimeInterval = lead,
        calendar: Calendar = .current
    ) -> [ResetReminder] {
        var out: [ResetReminder] = []
        for snapshot in snapshots where snapshot.isSignedIn {
            let name = snapshot.profile.name
            func add(_ limit: String, _ window: EffectiveWindow, weekly: Bool) {
                guard window.isKnown, !window.isExpired, let resetsAt = window.resetsAt,
                      resetsAt > now, resetsAt.timeIntervalSince(now) <= lead else { return }
                let isOut = window.usedPercentage >= thresholdPercent
                guard weekly || isOut else { return }
                let at = clock(resetsAt, calendar: calendar)
                let left = Int(window.remainingPercentage.rounded())
                let body: String
                if isOut {
                    body = "It ran out. Fresh \(limit) quota at \(at)."
                } else if limit == "weekly" {
                    body = "\(left)% of this week is unused. It resets at \(at)."
                } else {
                    body = "\(left)% left until it resets at \(at)."
                }
                out.append(ResetReminder(
                    key: "\(snapshot.profile.id)|\(limit.lowercased())",
                    profileId: snapshot.profile.id,
                    provider: snapshot.profile.provider,
                    resetsAt: resetsAt,
                    title: "\(name): \(limit) limit resets in \(CSubFormatting.formatCountdown(until: resetsAt, now: now))",
                    body: body
                ))
            }
            add("weekly", snapshot.sevenDay, weekly: true)
            add("5-hour", snapshot.fiveHour, weekly: false)
            for scoped in snapshot.scopedLimits {
                add(scoped.name, scoped.window, weekly: scoped.isWeekly)
            }
        }
        return out
    }

    /// Drops the reminders already posted: `sent` maps a reminder key to the reset it was posted
    /// for. A reset time that moved by a few minutes is still the same reset.
    public static func unsent(_ reminders: [ResetReminder], sent: [String: Date]) -> [ResetReminder] {
        reminders.filter { reminder in
            guard let previous = sent[reminder.key] else { return true }
            return abs(previous.timeIntervalSince(reminder.resetsAt)) > 30 * 60
        }
    }

    static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date.addingTimeInterval(30))
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
