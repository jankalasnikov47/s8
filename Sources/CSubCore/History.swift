import Foundation

/// Every usage reading csub sees, per account, for the chart under the limits (Pen board G15).
///
/// The readings are the ones csub already uses: the status line after each Claude Code turn,
/// Claude Code's own usage cache and the rate limits in Codex's session logs. Nothing is fetched.
/// One `~/.config/csub/history/<profile id>.jsonl` per account, a `ProfileUsage` per line, kept
/// for two weeks.
public enum UsageHistory {
    public static let retention: TimeInterval = 14 * 86_400
    /// A reading that repeats the last kept one is kept again after this long, so a quiet
    /// stretch still shows on the chart.
    static let repeatInterval: TimeInterval = 30 * 60

    public static func file(for profileId: String, paths: CSubPaths) -> URL {
        paths.historyDir.appendingPathComponent("\(profileId).jsonl")
    }

    static func lockFile(paths: CSubPaths) -> URL {
        paths.historyDir.appendingPathComponent(".lock")
    }

    /// The account's readings, oldest first.
    public static func load(profileId: String, paths: CSubPaths, since: Date? = nil) -> [ProfileUsage] {
        guard let data = try? Data(contentsOf: file(for: profileId, paths: paths)) else { return [] }
        let decoder = CSubJSON.makeDecoder()
        return data.split(separator: 0x0A).compactMap { line in
            guard let reading = try? decoder.decode(ProfileUsage.self, from: Data(line)) else { return nil }
            if let since, reading.updatedAt < since { return nil }
            return reading
        }
    }

    public static func hasHistory(profileId: String, paths: CSubPaths) -> Bool {
        FileManager.default.fileExists(atPath: file(for: profileId, paths: paths).path)
    }

    /// Keeps `usage` when it is newer than the last kept reading and says something new
    /// (see `isWorthKeeping`). Returns whether it was kept.
    @discardableResult
    public static func record(_ usage: ProfileUsage, profileId: String, paths: CSubPaths, now: Date = Date()) -> Bool {
        guard usage.fiveHour != nil || usage.sevenDay != nil || !(usage.scopedLimits ?? []).isEmpty else { return false }
        let url = file(for: profileId, paths: paths)
        let kept = (try? AtomicFile.withFileLock(at: lockFile(paths: paths)) { () throws -> Bool in
            let last = lastReading(in: url)
            if let last, !isWorthKeeping(usage, after: last) { return false }
            try append([usage], to: url)
            try pruneIfNeeded(url, now: now)
            return true
        }) ?? false
        return kept
    }

    /// Whether the account's older readings were already read in (`backfill`).
    public static func isBackfilled(profileId: String, paths: CSubPaths) -> Bool {
        FileManager.default.fileExists(atPath: backfillMarker(profileId, paths: paths).path)
    }

    /// Merges readings found later (the Codex session logs of an account) into the history,
    /// keeping the same ones `record` would, and notes that it was done.
    public static func backfill(_ readings: [ProfileUsage], profileId: String, paths: CSubPaths, now: Date = Date()) {
        let url = file(for: profileId, paths: paths)
        try? AtomicFile.withFileLock(at: lockFile(paths: paths)) {
            let oldest = now.addingTimeInterval(-retention)
            let all = (load(profileId: profileId, paths: paths) + readings)
                .filter { $0.updatedAt >= oldest }
                .sorted { $0.updatedAt < $1.updatedAt }
            var keep: [ProfileUsage] = []
            for reading in all {
                if let previous = keep.last, !isWorthKeeping(reading, after: previous) { continue }
                keep.append(reading)
            }
            try? FileManager.default.removeItem(at: url)
            try append(keep, to: url)
            try AtomicFile.writeString("\(ISO8601DateFormatter().string(from: now))\n", to: backfillMarker(profileId, paths: paths))
        }
    }

    static func backfillMarker(_ profileId: String, paths: CSubPaths) -> URL {
        paths.historyDir.appendingPathComponent(".\(profileId).backfilled")
    }

    public static func forget(profileId: String, paths: CSubPaths) {
        try? FileManager.default.removeItem(at: file(for: profileId, paths: paths))
        try? FileManager.default.removeItem(at: backfillMarker(profileId, paths: paths))
    }

    /// Newer than `last`, and a window moved on to a new period, a share changed by a whole
    /// percent, or half an hour passed.
    static func isWorthKeeping(_ next: ProfileUsage, after last: ProfileUsage) -> Bool {
        guard next.updatedAt > last.updatedAt else { return false }
        if next.updatedAt.timeIntervalSince(last.updatedAt) >= repeatInterval { return true }
        func differs(_ a: RateWindow?, _ b: RateWindow?) -> Bool {
            switch (a, b) {
            case (nil, nil): return false
            case let (a?, b?):
                let moved = abs((a.resetsAt ?? .distantPast).timeIntervalSince(b.resetsAt ?? .distantPast)) > 600
                return moved || Int(a.usedPercentage.rounded()) != Int(b.usedPercentage.rounded())
            default: return true
            }
        }
        let scopedA = Dictionary((next.scopedLimits ?? []).map { ($0.id, RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt)) }, uniquingKeysWith: { a, _ in a })
        let scopedB = Dictionary((last.scopedLimits ?? []).map { ($0.id, RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt)) }, uniquingKeysWith: { a, _ in a })
        return differs(next.fiveHour, last.fiveHour) || differs(next.sevenDay, last.sevenDay)
            || Set(scopedA.keys).union(scopedB.keys).contains { differs(scopedA[$0], scopedB[$0]) }
    }

    private static func lastReading(in url: URL) -> ProfileUsage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 8192 ? size - 8192 : 0)
        guard let tail = try? handle.readToEnd(),
              let line = tail.split(separator: 0x0A).last else { return nil }
        return try? CSubJSON.makeDecoder().decode(ProfileUsage.self, from: Data(line))
    }

    private static func append(_ readings: [ProfileUsage], to url: URL) throws {
        guard !readings.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for reading in readings {
            data.append(try encoder.encode(reading))
            data.append(0x0A)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try AtomicFile.write(data, to: url, permissions: 0o644)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// Drops readings older than two weeks, once the oldest is a day past that.
    private static func pruneIfNeeded(_ url: URL, now: Date) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        let head = (try? handle.read(upToCount: 4096)) ?? Data()
        try? handle.close()
        guard let line = head.split(separator: 0x0A).first,
              let first = try? CSubJSON.makeDecoder().decode(ProfileUsage.self, from: Data(line)),
              first.updatedAt < now.addingTimeInterval(-retention - 86_400),
              let data = try? Data(contentsOf: url) else { return }
        let cutoff = now.addingTimeInterval(-retention)
        let decoder = CSubJSON.makeDecoder()
        let kept = data.split(separator: 0x0A).filter { line in
            (try? decoder.decode(ProfileUsage.self, from: Data(line))).map { $0.updatedAt >= cutoff } ?? false
        }
        var out = Data()
        for line in kept {
            out.append(contentsOf: line)
            out.append(0x0A)
        }
        try AtomicFile.write(out, to: url, permissions: 0o644)
    }
}

/// Where a weekly limit is heading at the pace of the week so far (Pen G15).
public struct PaceForecast: Equatable, Sendable {
    /// "weekly", or a model limit such as "Fable".
    public let limitName: String
    public let resetsAt: Date
    /// When the limit is used up at this pace, if that comes before the reset.
    public let capAt: Date?
    /// The share used when the limit resets, at this pace (100 or more when it runs out first).
    public let usedAtReset: Double
    /// Share per hour, the week's average so far.
    public let ratePerHour: Double

    /// The share left when the limit resets, at this pace (0 when it runs out first).
    public var leftAtReset: Double { max(0, 100 - usedAtReset) }

    public var isWeekly: Bool { limitName == "weekly" }
}

public enum UsagePace {
    public static let week: TimeInterval = 7 * 86_400
    /// Earlier in the week the average says little.
    static let minimumElapsed: TimeInterval = 6 * 3600

    /// The average use since the window began (`resetsAt` minus `length`), measured when the
    /// reading was taken and carried on to the reset.
    public static func forecast(
        limitName: String,
        window: EffectiveWindow,
        readingAt: Date?,
        now: Date,
        length: TimeInterval = week
    ) -> PaceForecast? {
        guard window.isKnown, !window.isExpired, let resetsAt = window.resetsAt, resetsAt > now,
              window.usedPercentage >= 1, window.usedPercentage < 100 else { return nil }
        let at = min(readingAt ?? now, now)
        let elapsed = at.timeIntervalSince(resetsAt.addingTimeInterval(-length))
        guard elapsed >= minimumElapsed, elapsed <= length else { return nil }
        let rate = window.usedPercentage / elapsed
        let capAt = at.addingTimeInterval((100 - window.usedPercentage) / rate)
        // A reading from long ago that "should" have run out by now says nothing about today.
        guard capAt > now else { return nil }
        return PaceForecast(
            limitName: limitName,
            resetsAt: resetsAt,
            capAt: capAt < resetsAt ? capAt : nil,
            usedAtReset: window.usedPercentage + rate * resetsAt.timeIntervalSince(at),
            ratePerHour: rate * 3600
        )
    }

    /// The account's weekly outlook: the limit that runs out first (the weekly one or a model
    /// limit such as Fable's), else where the weekly one ends up.
    public static func forecast(for snapshot: ProfileSnapshot, now: Date) -> PaceForecast? {
        let weekly = forecast(limitName: "weekly", window: snapshot.sevenDay, readingAt: snapshot.lastUpdatedAt, now: now)
        let scoped = snapshot.scopedLimits.filter(\.isWeekly).compactMap {
            forecast(limitName: $0.name, window: $0.window, readingAt: snapshot.lastUpdatedAt, now: now)
        }
        let capped = ([weekly].compactMap { $0 } + scoped).filter { $0.capAt != nil }
        return capped.min { $0.capAt! < $1.capAt! } ?? weekly
    }

    /// Everything in the app says how much is left, so the pace does too (Pen R01):
    /// "At this pace the weekly limit runs out on Thursday around 13:00, 1d 11h before it resets."
    /// "At this pace about 19% is left when the week resets on Friday."
    public static func sentence(_ forecast: PaceForecast, now: Date, calendar: Calendar = .current) -> String {
        if let capAt = forecast.capAt {
            let early = CSubFormatting.formatCountdown(until: forecast.resetsAt, now: capAt)
            let limit = forecast.isWeekly ? "the weekly limit" : forecast.limitName
            return "At this pace \(limit) runs out \(when(capAt, now: now, calendar: calendar)), \(early) before it resets."
        }
        let left = max(1, Int(forecast.leftAtReset.rounded()))
        let day = weekday(forecast.resetsAt, calendar: calendar, style: "EEEE")
        return forecast.isWeekly
            ? "At this pace about \(left)% is left when the week resets on \(day)."
            : "At this pace about \(left)% of \(forecast.limitName) is left when it resets on \(day)."
    }

    /// The same in three words, for the limit's own row: "Lasts the week", "Runs out Thu 13:00".
    public static func verdict(_ forecast: PaceForecast, now: Date, calendar: Calendar = .current) -> String {
        guard let capAt = forecast.capAt else { return "Lasts the week" }
        return "Runs out " + CSubFormatting.formatClock(roundedHour(capAt, calendar: calendar), now: now, calendar: calendar)
    }

    /// The share that would be left now if the limit were used evenly over its whole window: the
    /// mark on a limit's bar. With less than this left, the limit runs out before it resets.
    public static func evenPaceLeft(resetsAt: Date?, now: Date, length: TimeInterval = week) -> Double? {
        guard let resetsAt, resetsAt > now else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining <= length else { return nil }
        return remaining / length * 100
    }

    /// The nearest full hour: a forecast is not exact to the minute.
    public static func roundedHour(_ date: Date, calendar: Calendar = .current) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day, .hour], from: date.addingTimeInterval(30 * 60))
        parts.minute = 0
        return calendar.date(from: parts) ?? date
    }

    static func weekday(_ date: Date, calendar: Calendar, style: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = style
        return formatter.string(from: date)
    }

    /// "today around 15:00", "tomorrow around 09:00", "on Thursday around 13:00".
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        var parts = calendar.dateComponents([.year, .month, .day, .hour], from: date.addingTimeInterval(30 * 60))
        parts.minute = 0
        let rounded = calendar.date(from: parts) ?? date
        let hour = String(format: "%02d:00", calendar.component(.hour, from: rounded))
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: rounded)).day ?? 0
        switch days {
        case ...0: return "today around \(hour)"
        case 1: return "tomorrow around \(hour)"
        default:
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEEE"
            return (days >= 7 ? "next " : "on ") + formatter.string(from: rounded) + " around \(hour)"
        }
    }
}
