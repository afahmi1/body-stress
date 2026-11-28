import Foundation

/// A local wall-clock schedule, not a real-time sleep detector. Equal/invalid hours use defaults.
/// `start` is when recording resumes and `end` is when it pauses; the default pauses 1–7 a.m.
public struct DaytimeHours: Equatable, Sendable {
    public static let standard = DaytimeHours(start: 7, end: 1)
    public let start: Int
    public let end: Int

    public init(start: Int, end: Int) {
        if (0..<24).contains(start), (0..<24).contains(end), start != end {
            self.start = start; self.end = end
        } else {
            self.start = 7; self.end = 1
        }
    }

    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return start < end ? hour >= start && hour < end : hour >= start || hour < end
    }
}

public struct QuietPulse: Sendable, Equatable {
    public let medianBPM: Double
    public let sampleCount: Int
}

/// Watch presentation layer. The published Swift/Python HRV scorer is unchanged.
public struct DaytimeAnalysis: Sendable {
    public let stress: EngineOutput
    public let pulse: [Date: QuietPulse]
    public let slept: Set<Date>
    public let workedOut: Set<Date>
    public let newestDaytimeHRV: Date?

    public static let interval: TimeInterval = 900

    public static func windowStart(at date: Date, calendar: Calendar) -> Date {
        let midnight = calendar.startOfDay(for: date)
        return midnight.addingTimeInterval(floor(date.timeIntervalSince(midnight) / interval) * interval)
    }

    public static func compute(_ inputs: EngineInputs, hours: DaytimeHours,
                               calendar: Calendar, through now: Date) -> Self {
        var config = BodyStressConfig()
        config.timeZoneID = calendar.timeZone.identifier
        let cutoff = now.timeIntervalSince1970
        var daytime = inputs
        daytime.sleep = inputs.sleep.filter { $0[0] <= cutoff && $0[1] > $0[0] }
        daytime.workouts = inputs.workouts.filter { $0[0] <= cutoff && $0[1] > $0[0] }
        daytime.effort = inputs.effort.filter { $0[1] <= cutoff }
        let sleep = Intervals(daytime.sleep, mergeGap: config.sleepMergeGapMin * 60)
        let workouts = Intervals(daytime.workouts)
        let effort = EffortIndex(daytime.effort)
        var cachedDay: DateInterval?
        func slot(_ time: Double) -> Date {
            let date = Date(timeIntervalSince1970: time)
            if let day = cachedDay, date >= day.start, date < day.end {
                return day.start.addingTimeInterval(floor(date.timeIntervalSince(day.start) / interval) * interval)
            }
            cachedDay = calendar.dateInterval(of: .day, for: date)
            return windowStart(at: date, calendar: calendar)
        }
        // Use a half-open time window: a new sleep/workout starting at the next bucket
        // does not mark the preceding bucket. Keep the engine's own reading gates as well.
        func overlaps(_ intervals: Intervals, _ start: Date) -> Bool {
            let a = start.timeIntervalSince1970
            var i = lowerBound(intervals.starts, a - intervals.longest)
            while i < intervals.items.count && intervals.starts[i] < a + Self.interval {
                if intervals.items[i].1 > max(a, intervals.starts[i]) { return true }
                i += 1
            }
            return false
        }
        func dayBin(_ start: Date) -> Bool { hours.contains(start, calendar: calendar) }
        var eligibility: [Date: Bool] = [:]
        func eligible(_ start: Date) -> Bool {
            if let known = eligibility[start] { return known }
            let allowed = dayBin(start) && !overlaps(sleep, start) && !overlaps(workouts, start)
            eligibility[start] = allowed
            return allowed
        }
        daytime.rmssd = inputs.rmssd.filter { row in
            let (a, b) = (row[0], row[1])
            guard a.isFinite, b.isFinite, a <= b, b <= cutoff,
                  !sleep.overlaps(a, b), !workouts.overlaps(a, b) else { return false }
            let finalWindow = slot(max(a, b.nextDown))
            var current = slot(a)
            while current <= finalWindow {
                if !eligible(current) { return false }
                current = slot(current.timeIntervalSince1970 + interval)
            }
            return true
        }
        daytime.hr = inputs.hr.filter { $0[0].isFinite && $0[0] <= cutoff && eligible(slot($0[0])) }
        // A sedentary tag is positive motion evidence even when METs are absent.
        // Never treat unknown motion as still, and discard samples contradicted by METs.
        var groups: [Date: [Double]] = [:]
        for row in daytime.hr where row[1].isFinite && row[1] > 0 && row[2] == 1 {
            let t = row[0]
            if let met = effort.max(in: t - config.metLookbackMin * 60, t), met > config.metMax { continue }
            groups[slot(t), default: []].append(row[1])
        }
        let stress = BodyStressEngine.compute(daytime, config)
        let pulse = groups.mapValues { QuietPulse(medianBPM: median($0)!, sampleCount: $0.count) }

        // Include sleep/workout status even on days with no HRV, for coverage and lookup.
        func marked(_ ranges: Intervals) -> Set<Date> {
            var result: Set<Date> = []
            for (a, b) in ranges.items where b > a && a <= cutoff {
                var date = slot(a)
                while date.timeIntervalSince1970 < b && date.timeIntervalSince1970 <= cutoff {
                    if dayBin(date) { result.insert(date) }
                    date = date.addingTimeInterval(Self.interval)
                }
            }
            return result
        }
        return Self(stress: stress, pulse: pulse, slept: marked(sleep), workedOut: marked(workouts),
                    newestDaytimeHRV: daytime.rmssd.map { $0[1] }.max().map(Date.init(timeIntervalSince1970:)))
    }
}
