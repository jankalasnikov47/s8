import Foundation

public enum CSubFormatting {
    public static func formatPercent(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return "\(rounded)%"
    }

    public static func formatCountdown(until date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let remaining = date.timeIntervalSince(now)
        if remaining <= 0 {
            return "ready"
        }
        let totalMinutes = Int(ceil(remaining / 60.0))
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        let totalHours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if totalHours < 24 {
            return minutes == 0 ? "\(totalHours)h" : "\(totalHours)h \(minutes)m"
        }
        let days = totalHours / 24
        let hours = totalHours % 24
        return hours == 0 ? "\(days)d" : "\(days)d \(hours)h"
    }

    /// A moment as the app names it next to a countdown: "23:15" today, "Fri 12:59" on another day.
    /// Seconds round to the minute, so a reset at 11:59:59 reads 12:00.
    public static func formatClock(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let rounded = date.addingTimeInterval(30)
        let parts = calendar.dateComponents([.hour, .minute], from: rounded)
        let clock = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(rounded, inSameDayAs: now) { return clock }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter.string(from: rounded) + " " + clock
    }

    public static func formatAge(since date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 {
            return "just now"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes)m ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(hours)h ago"
        }
        let days = hours / 24
        return "\(days)d ago"
    }

    public static func progressBar(usedPercentage: Double, width: Int = 10) -> String {
        let clamped = min(100.0, max(0.0, usedPercentage))
        let filled = Int((clamped / 100.0 * Double(width)).rounded())
        let empty = max(0, width - filled)
        return String(repeating: "█", count: filled) + String(repeating: "░", count: empty)
    }
}
