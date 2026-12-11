import SwiftUI
import Charts
import CSubCore

/// "This week" under an account's limits (Pen boards R01, R02): what is left of a weekly limit,
/// burning down from 100 % at the start of the week. Everything else in the app says how much is
/// left, so the chart does too.
///
/// Read it like this: the scale is on the left; the thin dashed diagonal is even pace (above it
/// the limit lasts the week, below it it runs out); the dot is now, with its share; the dashed
/// line is where the week's pace leads, with its end labelled.
struct UsageHistoryView: View {
    let snapshot: ProfileSnapshot
    let readings: [ProfileUsage]
    let now: Date
    /// The limit the chart shows; nil follows the tightest one.
    @State private var picked: String?

    private struct Limit: Identifiable {
        /// "weekly", or the model limit's name.
        let id: String
        let title: String
        let window: EffectiveWindow
    }

    private struct Point: Identifiable {
        let id: Int
        let at: Date
        let left: Double
    }

    /// The weekly limit and model limits (Fable) that have a reading and a reset ahead.
    private var limits: [Limit] {
        func usable(_ window: EffectiveWindow) -> Bool {
            window.isKnown && !window.isExpired && (window.resetsAt.map { $0 > now } ?? false)
        }
        var out: [Limit] = []
        if usable(snapshot.sevenDay) {
            out.append(Limit(id: "weekly", title: snapshot.windowsLabel.map { "\($0) · weekly" } ?? "Weekly", window: snapshot.sevenDay))
        }
        // A week's burn-down: an Antigravity model group's 5-hour limit has none.
        for scoped in snapshot.scopedLimits where scoped.isWeekly && usable(scoped.window) {
            out.append(Limit(id: scoped.name, title: scoped.name, window: scoped.window))
        }
        return out
    }

    private func forecast(_ limit: Limit) -> PaceForecast? {
        UsagePace.forecast(limitName: limit.id, window: limit.window, readingAt: snapshot.lastUpdatedAt, now: now)
    }

    /// The limit to look at first: the one that runs out soonest, else the one with the least left.
    private var tightest: Limit? {
        let running = limits.compactMap { limit in forecast(limit)?.capAt.map { (limit, $0) } }.min { $0.1 < $1.1 }
        return running?.0 ?? limits.min { $0.window.remainingPercentage < $1.window.remainingPercentage }
    }

    private var shown: Limit? { limits.first { $0.id == picked } ?? tightest }

    /// What was left at each reading of this week, oldest first, ending with the current reading.
    private func leftReadings(_ limit: Limit, start: Date, resetsAt: Date) -> [Point] {
        var points: [(Date, Double)] = []
        for reading in readings where reading.updatedAt > start && reading.updatedAt <= now {
            let window: RateWindow? = limit.id == "weekly"
                ? reading.sevenDay
                : reading.scopedLimits?.first { $0.name.caseInsensitiveCompare(limit.id) == .orderedSame }
                    .map { RateWindow(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt) }
            if let window, let reset = window.resetsAt, abs(reset.timeIntervalSince(resetsAt)) < 3600 {
                points.append((reading.updatedAt, max(0, 100 - window.usedPercentage)))
            }
        }
        let latest = min(snapshot.lastUpdatedAt ?? now, now)
        if points.last.map({ latest > $0.0 }) ?? true {
            points.append((max(latest, start), limit.window.remainingPercentage))
        }
        return points.enumerated().map { Point(id: $0.offset, at: $0.element.0, left: $0.element.1) }
    }

    /// The highest reading of each 5-hour window this week.
    private func fiveHourPeaks(start: Date) -> [Point] {
        var byWindow: [Int: (Date, Double)] = [:]
        var all = readings.compactMap { reading in reading.fiveHour.map { (reading.updatedAt, $0) } }
        if snapshot.fiveHour.isKnown, let at = snapshot.lastUpdatedAt {
            all.append((at, RateWindow(usedPercentage: snapshot.fiveHour.usedPercentage, resetsAt: snapshot.fiveHour.resetsAt)))
        }
        for (at, window) in all where at > start && at <= now && window.usedPercentage > 0 {
            let key = Int((window.resetsAt ?? at).timeIntervalSince1970 / 600)
            if window.usedPercentage > byWindow[key]?.1 ?? -1 {
                byWindow[key] = (at, window.usedPercentage)
            }
        }
        return byWindow.values.sorted { $0.0 < $1.0 }.enumerated().map { Point(id: $0.offset, at: $0.element.0, left: $0.element.1) }
    }

    var body: some View {
        if let limit = shown, let resetsAt = limit.window.resetsAt {
            let start = resetsAt.addingTimeInterval(-UsagePace.week)
            let pace = forecast(limit)
            let peaks = fiveHourPeaks(start: start)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text("This week")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 6)
                    if limits.count > 1 { picker(selected: limit.id) }
                }
                burnDown(limit, start: start, resetsAt: resetsAt, pace: pace)
                    .frame(height: 138)
                if !peaks.isEmpty {
                    strip(peaks, start: start, resetsAt: resetsAt)
                        .frame(height: 24)
                        .help("The peak of each 5-hour window this week: grey under 70 %, orange from 70 %, red when it ran out")
                }
                if let pace {
                    let runsOut = pace.capAt != nil
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "chart.line.downtrend.xyaxis")
                            .font(.system(size: 12, weight: .semibold))
                        Text(UsagePace.sentence(pace, now: now))
                            .font(.system(size: 12.5, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(runsOut ? AnyShapeStyle(Tint.orange) : AnyShapeStyle(.secondary))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 13)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("This week, \(limit.title): \(Int(limit.window.remainingPercentage.rounded())) percent left. \(pace.map { UsagePace.sentence($0, now: now) } ?? "")")
        }
    }

    // MARK: - Weekly or a model limit

    private func picker(selected: String) -> some View {
        HStack(spacing: 2) {
            ForEach(limits) { limit in
                let isOn = limit.id == selected
                Button {
                    withAnimation(.snappy(duration: 0.2)) { picked = limit.id }
                } label: {
                    Text(limit.title)
                        .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background {
                            if isOn {
                                Capsule().fill(Layer.selected).overlay(Capsule().strokeBorder(Layer.edge, lineWidth: 1))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(limit.title)")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Layer.track, in: Capsule())
    }

    // MARK: - The burn-down

    private func burnDown(_ limit: Limit, start: Date, resetsAt: Date, pace: PaceForecast?) -> some View {
        let real = leftReadings(limit, start: start, resetsAt: resetsAt)
        let first = real.first ?? Point(id: 0, at: now, left: limit.window.remainingPercentage)
        let last = real.last ?? first
        // The whole line for the area: from a full week at its start through the readings.
        let line = [Point(id: -1, at: start, left: 100)] + real
        let runsOut = pace?.capAt != nil
        let endAt = pace.map { $0.capAt ?? $0.resetsAt }
        let endLeft = pace.map { $0.capAt != nil ? 0 : $0.leftAtReset }
        let endColor: Color = runsOut ? Tint.orange : .secondary
        let calendar = Calendar.current
        let dayStart = max(calendar.startOfDay(for: now), start)
        let dayEnd = min(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? resetsAt, resetsAt)
        let nowLeft = Int(last.left.rounded())

        return Chart {
            // Today, as a faint column.
            RectangleMark(xStart: .value("Day", dayStart), xEnd: .value("Day", dayEnd), yStart: .value("Left", 0), yEnd: .value("Left", 100))
                .foregroundStyle(Color.primary.opacity(0.05))
            // 0 %: the limit is out.
            RuleMark(y: .value("Out", 0))
                .foregroundStyle(Tint.orange.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            // Even pace: using the whole limit evenly over the week.
            LineMark(x: .value("Time", start), y: .value("Left", 100), series: .value("Series", "even"))
                .foregroundStyle(Color.secondary.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
            LineMark(x: .value("Time", resetsAt), y: .value("Left", 0), series: .value("Series", "even"))
                .foregroundStyle(Color.secondary.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))

            ForEach(line) { point in
                AreaMark(x: .value("Time", point.at), y: .value("Left", point.left))
                    .foregroundStyle(Tint.accent.opacity(0.13))
            }
            // Before the first reading only the average is known: a thin line.
            LineMark(x: .value("Time", start), y: .value("Left", 100), series: .value("Series", "average"))
                .foregroundStyle(Tint.accent.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1))
            LineMark(x: .value("Time", first.at), y: .value("Left", first.left), series: .value("Series", "average"))
                .foregroundStyle(Tint.accent.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(real) { point in
                LineMark(x: .value("Time", point.at), y: .value("Left", point.left), series: .value("Series", "readings"))
                    .foregroundStyle(Tint.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }

            // Where this pace leads.
            if let endAt, let endLeft {
                LineMark(x: .value("Time", last.at), y: .value("Left", last.left), series: .value("Series", "pace"))
                    .foregroundStyle(endColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
                LineMark(x: .value("Time", endAt), y: .value("Left", endLeft), series: .value("Series", "pace"))
                    .foregroundStyle(endColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
                PointMark(x: .value("Time", endAt), y: .value("Left", endLeft))
                    .foregroundStyle(endColor)
                    .symbolSize(34)
            }

            // Now.
            RuleMark(x: .value("Now", last.at))
                .foregroundStyle(Color.secondary.opacity(0.45))
                .lineStyle(StrokeStyle(lineWidth: 1))
            PointMark(x: .value("Time", last.at), y: .value("Left", last.left))
                .foregroundStyle(Tint.accent)
                .symbolSize(52)
                .annotation(position: .topTrailing, spacing: 4,
                            overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                    Text("now \(nowLeft)%")
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Layer.selected, in: Capsule())
                        .overlay(Capsule().strokeBorder(Layer.edge, lineWidth: 1))
                }
        }
        // The end of the dashed line, named in the corner that a burn-down leaves empty: the
        // future above the line. A label at the point itself would sit on the lines.
        .overlay(alignment: .topTrailing) {
            if let endAt, let endLeft {
                HStack(spacing: 5) {
                    Line().stroke(endColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
                        .frame(width: 18, height: 2)
                    Text(runsOut ? "out \(CSubFormatting.formatClock(UsagePace.roundedHour(endAt), now: now))" : "\(max(1, Int(endLeft.rounded())))% left at reset")
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(endColor)
                }
                .padding(.top, 1)
            }
        }
        .chartXScale(domain: start...resetsAt)
        .chartYScale(domain: 0...100, range: .plotDimension(startPadding: 1, endPadding: 8))
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                AxisGridLine().foregroundStyle(Layer.separator)
                AxisValueLabel {
                    if let share = value.as(Int.self) {
                        Text(share == 0 ? "0" : "\(share)%")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(width: Self.scaleWidth, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { value in
                AxisGridLine().foregroundStyle(Layer.separator)
                if let day = value.as(Date.self) {
                    let today = calendar.isDate(day, inSameDayAs: now)
                    AxisValueLabel(centered: true) {
                        Text(day, format: .dateTime.weekday(.abbreviated))
                            .font(.system(size: 10.5, weight: today ? .bold : .medium))
                            .foregroundStyle(today ? .primary : .secondary)
                    }
                }
            }
        }
    }

    /// A horizontal stroke, for the dashed sample in front of the end label.
    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }

    /// Both charts give their scale the same width, so their time axes line up.
    private static let scaleWidth: CGFloat = 36

    // MARK: - 5-hour windows

    /// When each 5-hour window peaked this week, on the chart's time scale; the colour says how
    /// full it got.
    private func strip(_ peaks: [Point], start: Date, resetsAt: Date) -> some View {
        Chart {
            ForEach(peaks) { peak in
                RectangleMark(x: .value("Time", peak.at), yStart: .value("Zero", 0), yEnd: .value("Peak", max(12, peak.left)), width: 4)
                    .foregroundStyle(peak.left >= 95 ? Tint.red : peak.left >= 70 ? Tint.orange : Color.secondary.opacity(0.75))
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            }
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(Layer.separator)
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: start...resetsAt)
        .chartYScale(domain: 0...100)
        .chartLegend(.hidden)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: [50]) { _ in
                AxisValueLabel {
                    Text("5h")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.scaleWidth, alignment: .trailing)
                }
            }
        }
        .accessibilityLabel("Peaks of the 5-hour windows this week")
    }
}
