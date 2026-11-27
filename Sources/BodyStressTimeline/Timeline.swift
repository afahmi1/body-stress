import BodyStressCore
import Foundation

public enum ReadingBand: String, Codable, Sendable, CaseIterable {
    case gap, restored, relaxed, engaged, elevated, postWorkout

    public init(_ bin: Bin?) {
        guard let bin, let zone = bin.zone else { self = .gap; return }
        switch zone {
        case .stressed: self = bin.postWorkoutMin == nil ? .elevated : .postWorkout
        case .engaged: self = .engaged
        case .relaxed: self = .relaxed
        case .restored: self = .restored
        }
    }

    public var title: String {
        switch self {
        case .gap: "Not scored"
        case .restored: "Restored band"
        case .relaxed: "Relaxed band"
        case .engaged: "Engaged band"
        case .elevated: "Stress-like pattern"
        case .postWorkout: "After workout"
        }
    }
}

public struct TimelineSlot: Identifiable, Sendable {
    public let start: Date
    public let end: Date
    public let bin: Bin?
    public var id: Date { start }
    public var band: ReadingBand { ReadingBand(bin) }
    public var explanation: String {
        switch bin?.reason {
        case "asleep": "Inside a recorded sleep window."
        case "workout": "Overlaps a recorded workout."
        case "active": "Movement was too high to score this reading."
        case "no_effort_data": "No effort reading to check for movement."
        case "history_not_ready": "Not enough comparable readings from earlier days."
        default: bin?.zone == nil ? "No usable Recovery HRV saved for this window." :
            "Compared with earlier readings at a similar time and movement level."
        }
    }
}

public struct StressTimeline: Sendable {
    public static let interval: TimeInterval = 900
    public static let historyDays = 28
    private let bins: [Date: Bin]
    public let calendar: Calendar

    public static var watchCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    public init(_ output: EngineOutput?, calendar: Calendar) {
        self.calendar = calendar
        bins = (output?.bins ?? []).reduce(into: [:]) { $0[Date(timeIntervalSince1970: $1.start)] = $1 }
    }

    public func slot(at time: Date) -> TimelineSlot {
        let midnight = calendar.startOfDay(for: time)
        let start = midnight.addingTimeInterval(floor(time.timeIntervalSince(midnight) / Self.interval) * Self.interval)
        return TimelineSlot(start: start, end: start.addingTimeInterval(Self.interval), bin: bins[start])
    }

    public func elapsed(day: Date, through now: Date) -> [TimelineSlot] {
        guard let range = calendar.dateInterval(of: .day, for: day) else { return [] }
        let stop = min(now, range.end)
        guard stop > range.start else { return [] }
        return stride(from: range.start.timeIntervalSince1970, to: stop.timeIntervalSince1970,
                      by: Self.interval).map { slot(at: Date(timeIntervalSince1970: $0)) }
    }

    public func context(around time: Date, through now: Date) -> [TimelineSlot] {
        let bounds = lookupBounds(through: now)
        guard bounds.contains(time) else { return [] }
        let focus = slot(at: time).start
        return (-2...2).map { slot(at: focus.addingTimeInterval(Double($0) * Self.interval)) }
            .filter { bounds.contains($0.start) }
    }

    public func lookupBounds(through now: Date) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        let oldest = calendar.date(byAdding: .day, value: 1 - Self.historyDays, to: today) ?? today
        return oldest...now
    }

    public func widgetSnapshot(at now: Date) -> WidgetSnapshot {
        let entries = WidgetSnapshot.windowStarts(at: now, calendar: calendar).compactMap { date -> WidgetSnapshot.Mark? in
            let reading = slot(at: date)
            return reading.band == .gap ? nil : WidgetSnapshot.Mark(start: reading.start, band: reading.band)
        }
        return WidgetSnapshot(capturedAt: now, marks: entries)
    }
}

/// Only derived bands/times are shared with the extension. Never raw HealthKit values.
public struct WidgetSnapshot: Codable, Sendable {
    public struct Mark: Codable, Sendable {
        public let start: Date
        public let band: ReadingBand
        public init(start: Date, band: ReadingBand) { self.start = start; self.band = band }
    }
    public let capturedAt: Date
    public let marks: [Mark]
    public static let capacity = 8     // Current bucket + seven preceding 15-minute buckets.
    public static let lifetime: TimeInterval = StressTimeline.interval * Double(capacity)

    public init(capturedAt: Date, marks: [Mark]) {
        self.capturedAt = capturedAt
        self.marks = Array(marks.suffix(Self.capacity))
    }

    static func windowStarts(at now: Date, calendar: Calendar) -> [Date] {
        let current = StressTimeline(nil, calendar: calendar).slot(at: now).start
        return (0..<capacity).reversed().map { current.addingTimeInterval(-Double($0) * StressTimeline.interval) }
    }

    public func visible(at now: Date, calendar: Calendar) -> [Mark?] {
        let starts = Self.windowStarts(at: now, calendar: calendar)
        guard now >= capturedAt, now.timeIntervalSince(capturedAt) < Self.lifetime else {
            return starts.map { _ in nil }
        }
        return starts.map { date in marks.last(where: { $0.start == date && $0.band != .gap }) }
    }
}
