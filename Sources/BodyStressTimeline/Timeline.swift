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
    public enum Exclusion: Sendable { case paused, asleep, workout }
    public let start: Date
    public let end: Date
    public let bin: Bin?
    public let pulse: QuietPulse?
    public let exclusion: Exclusion?
    public var id: Date { start }
    public var band: ReadingBand { ReadingBand(bin) }
    public var title: String {
        switch exclusion {
        case .paused: "Recording paused"
        case .asleep: "Recorded sleep"
        case .workout: "Recorded workout"
        case nil: band == .gap && pulse != nil ? "Quiet pulse only" : band.title
        }
    }
    public var explanation: String {
        if let exclusion {
            return switch exclusion {
            case .paused: "Inside your pause-recording window."
            case .asleep: "Overlaps a recorded sleep window."
            case .workout: "Overlaps a recorded workout."
            }
        }
        return switch bin?.reason {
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

public struct DaytimeCoverage: Equatable, Sendable {
    public private(set) var eligible = 0
    public private(set) var scored = 0
    public private(set) var pulseOnly = 0

    public init(_ slots: [TimelineSlot] = []) { for slot in slots { add(slot) } }

    public mutating func add(_ slot: TimelineSlot) {
        guard slot.exclusion == nil else { return }
        eligible += 1
        if slot.band != .gap { scored += 1 }
        else if slot.pulse != nil { pulseOnly += 1 }
    }
}

public struct StressTimeline: Sendable {
    public static let interval = DaytimeAnalysis.interval
    public static let historyDays = 28
    private let bins: [Date: Bin]
    private let pulse: [Date: QuietPulse]
    private let slept: Set<Date>
    private let workedOut: Set<Date>
    private let hours: DaytimeHours?
    public let calendar: Calendar

    public static var watchCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    public init(_ output: EngineOutput?, calendar: Calendar,
                daytime: DaytimeAnalysis? = nil, hours: DaytimeHours? = nil) {
        self.calendar = calendar
        pulse = daytime?.pulse ?? [:]
        slept = daytime?.slept ?? []
        workedOut = daytime?.workedOut ?? []
        self.hours = hours
        bins = (daytime?.stress.bins ?? output?.bins ?? []).reduce(into: [:]) { $0[Date(timeIntervalSince1970: $1.start)] = $1 }
    }

    public func slot(at time: Date) -> TimelineSlot {
        let start = DaytimeAnalysis.windowStart(at: time, calendar: calendar)
        let exclusion: TimelineSlot.Exclusion?
        if hours?.contains(start, calendar: calendar) == false { exclusion = .paused }
        else if slept.contains(start) { exclusion = .asleep }
        else if workedOut.contains(start) { exclusion = .workout }
        else { exclusion = nil }
        return TimelineSlot(start: start, end: start.addingTimeInterval(Self.interval),
                            bin: exclusion == nil ? bins[start] : nil,
                            pulse: exclusion == nil ? pulse[start] : nil, exclusion: exclusion)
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
        var stop = now.addingTimeInterval(WidgetSnapshot.lifetime)
        if let hours {
            var boundary = slot(at: now).start
            while boundary <= stop {
                if !hours.contains(boundary, calendar: calendar) {
                    stop = max(now, boundary)
                    break
                }
                boundary = boundary.addingTimeInterval(Self.interval)
            }
        }
        guard stop > now else { return WidgetSnapshot(capturedAt: now, marks: [], pauseAt: stop) }
        let entries = WidgetSnapshot.windowStarts(at: now, calendar: calendar).compactMap { date -> WidgetSnapshot.Mark? in
            let reading = slot(at: date)
            return reading.band == .gap ? nil : WidgetSnapshot.Mark(start: reading.start, band: reading.band)
        }
        return WidgetSnapshot(capturedAt: now, marks: entries, pauseAt: stop)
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
    private let pauseAt: Date?
    public static let capacity = 8     // Current bucket + seven preceding 15-minute buckets.
    public static let lifetime: TimeInterval = StressTimeline.interval * Double(capacity)

    public init(capturedAt: Date, marks: [Mark], pauseAt: Date? = nil) {
        self.capturedAt = capturedAt
        self.marks = Array(marks.suffix(Self.capacity))
        self.pauseAt = pauseAt
    }

    public var expiresAt: Date { min(pauseAt ?? .distantFuture, capturedAt.addingTimeInterval(Self.lifetime)) }

    static func windowStarts(at now: Date, calendar: Calendar) -> [Date] {
        let current = StressTimeline(nil, calendar: calendar).slot(at: now).start
        return (0..<capacity).reversed().map { current.addingTimeInterval(-Double($0) * StressTimeline.interval) }
    }

    public func visible(at now: Date, calendar: Calendar) -> [Mark?] {
        let starts = Self.windowStarts(at: now, calendar: calendar)
        guard now >= capturedAt, now < expiresAt else {
            return starts.map { _ in nil }
        }
        return starts.map { date in marks.last(where: { $0.start == date && $0.band != .gap }) }
    }
}
