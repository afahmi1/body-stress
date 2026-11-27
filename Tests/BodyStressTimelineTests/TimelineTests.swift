import BodyStressCore
import BodyStressTimeline
import Foundation
import XCTest

final class TimelineTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }

    func testEmptyMeansUnknownAndFutureIsNotCounted() {
        let now = Date.now
        let t = StressTimeline(nil, calendar: calendar)
        let slots = t.elapsed(day: now, through: now)
        XCTAssertTrue(slots.allSatisfy { $0.band == .gap && $0.start < now })
        XCTAssertTrue(t.elapsed(day: calendar.date(byAdding: .day, value: 1, to: now)!, through: now).isEmpty)
        XCTAssertTrue(t.context(around: now.addingTimeInterval(1), through: now).isEmpty)
    }

    func testLookupUsesHalfOpenWindowsAndPadsHistoryWithoutFilling() {
        let now = Date.now
        let t = StressTimeline(nil, calendar: calendar)
        let slot = t.slot(at: now)
        XCTAssertEqual(t.slot(at: slot.end).start, slot.end)
        XCTAssertEqual(t.slot(at: slot.end.addingTimeInterval(-1)).start, slot.start)
        let context = t.context(around: now.addingTimeInterval(-3600), through: now)
        XCTAssertEqual(context.count, 5)
        XCTAssertTrue(context.allSatisfy { $0.band == .gap })
    }

    func testDayTimelineHandlesDSTWithoutCollapsingRepeatedClockTimes() {
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let d = calendar.date(from: DateComponents(year: 2030, month: month, day: day, hour: 12))!
            let end = calendar.dateInterval(of: .day, for: d)!.end
            let slots = StressTimeline(nil, calendar: calendar).elapsed(day: d, through: end)
            XCTAssertEqual(slots.count, hours * 4)
            XCTAssertEqual(Set(slots.map(\.start)).count, slots.count)
            XCTAssertEqual(slots.last?.end, end)
        }
    }

    func testWidgetRoundTripHonorsGapsAndClearlyAgesOut() throws {
        // Symbolic UI band only; no HealthKit values or simulated records.
        let now = StressTimeline(nil, calendar: calendar).slot(at: .now).start
        let preview = WidgetSnapshot(capturedAt: now, marks: [.init(start: now, band: .elevated)])
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(preview))
        XCTAssertEqual(decoded.visible(at: now, calendar: calendar).compactMap { $0?.band }, [.elevated])
        let next = decoded.visible(at: now.addingTimeInterval(900), calendar: calendar)
        XCTAssertEqual(next.count, 8)
        XCTAssertNil(next[7]); XCTAssertEqual(next[6]?.band, .elevated)
        XCTAssertTrue(decoded.visible(at: now.addingTimeInterval(7200), calendar: calendar).allSatisfy { $0 == nil })
    }

    func testLookupRangeAndMidnightRollover() {
        let midnight = calendar.startOfDay(for: .now)
        let after = midnight.addingTimeInterval(60)
        let before = midnight.addingTimeInterval(-60)
        let t = StressTimeline(nil, calendar: calendar)
        let oldest = t.lookupBounds(through: after).lowerBound
        XCTAssertEqual(calendar.dateComponents([.day], from: oldest, to: midnight).day, StressTimeline.historyDays - 1)
        XCTAssertEqual(t.elapsed(day: before, through: before).last?.end, midnight)
        XCTAssertEqual(t.elapsed(day: after, through: after).map(\.start), [midnight])
        XCTAssertEqual(t.context(around: oldest, through: after).first?.start, oldest)
        XCTAssertTrue(t.context(around: oldest.addingTimeInterval(-1), through: after).isEmpty)
    }
}
