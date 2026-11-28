// Synthetic unit fixtures; no personal records.
import BodyStressCore
import BodyStressTimeline
import XCTest

final class DaytimeTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return result
    }
    private func t(_ hour: Int, _ minute: Int = 0) -> Double {
        calendar.date(from: DateComponents(year: 2030, month: 1, day: 1, hour: hour, minute: minute))!.timeIntervalSince1970
    }
    private func date(_ hour: Int, _ minute: Int = 0) -> Date { Date(timeIntervalSince1970: t(hour, minute)) }
    // Fixed 8 a.m.–10 p.m. fixture so boundary tests do not depend on the app default.
    private let hours = DaytimeHours(start: 8, end: 22)

    func testDefaultAndWrappingScheduleBoundaries() {
        XCTAssertFalse(hours.contains(date(7, 59), calendar: calendar))
        XCTAssertTrue(hours.contains(date(8), calendar: calendar))
        XCTAssertTrue(hours.contains(date(21, 59), calendar: calendar))
        XCTAssertFalse(hours.contains(date(22), calendar: calendar))
        XCTAssertEqual(DaytimeHours(start: 4, end: 4), .standard)
        XCTAssertEqual(DaytimeHours(start: -1, end: 20), .standard)
        let wrap = DaytimeHours(start: 18, end: 4)
        for hour in [18, 23, 0, 3] { XCTAssertTrue(wrap.contains(date(hour), calendar: calendar)) }
        for hour in [4, 17] { XCTAssertFalse(wrap.contains(date(hour), calendar: calendar)) }
    }

    func testDefaultPausesOneToSevenAM() {
        let standard = DaytimeHours.standard
        XCTAssertEqual(standard, DaytimeHours(start: 7, end: 1))
        for (hour, minute) in [(7, 0), (12, 0), (23, 59), (0, 0), (0, 59)] {
            XCTAssertTrue(standard.contains(date(hour, minute), calendar: calendar), "\(hour):\(minute)")
        }
        for (hour, minute) in [(1, 0), (3, 30), (6, 59)] {
            XCTAssertFalse(standard.contains(date(hour, minute), calendar: calendar), "\(hour):\(minute)")
        }
        let timeline = StressTimeline(nil, calendar: calendar, hours: standard)
        XCTAssertEqual(timeline.slot(at: date(1)).exclusion, .paused)
        XCTAssertNil(timeline.slot(at: date(0, 45)).exclusion)
        XCTAssertNil(timeline.slot(at: date(7)).exclusion)
    }

    func testRepeatedHourIsTwoDistinctWindows() {
        let midnight = calendar.date(from: DateComponents(year: 2030, month: 11, day: 3))!
        let first = midnight.addingTimeInterval(3600), second = midnight.addingTimeInterval(7200)
        let wrap = DaytimeHours(start: 22, end: 2)
        let timeline = StressTimeline(nil, calendar: calendar, hours: wrap)
        XCTAssertEqual(calendar.component(.hour, from: first), 1)
        XCTAssertEqual(calendar.component(.hour, from: second), 1)
        XCTAssertNotEqual(timeline.slot(at: first).start, timeline.slot(at: second).start)
        XCTAssertNil(timeline.slot(at: first).exclusion)
        XCTAssertNil(timeline.slot(at: second).exclusion)
        XCTAssertEqual(timeline.slot(at: second.addingTimeInterval(3600)).exclusion, .paused)
    }

    func testPulseOnlyNeverMakesAStressBandOrWidgetMark() {
        let inputs = EngineInputs(rmssd: [], hr: [
            [t(7, 50), 60, 1],                  // paused
            [t(8, 1), 62, 1], [t(8, 9), 64, 1], // valid with no MET evidence
            [t(8, 10), 100, 0], [t(8, 12), 101, 2],
            [t(8, 30), 80, 1],                  // contradicted by movement
            [t(8, 50), 60, 1],                  // workout elsewhere in the same window
            [t(9, 1), 55, 1],                   // recorded sleep
            [t(9, 15), 61, 1],                  // at the exact end of sleep
            [t(10, 1), 62, 1],                  // after the check time
        ], effort: [[t(8, 27), t(8, 30), 3]], sleep: [[t(9), t(9, 15)]], workouts: [[t(8, 55), t(9)]])
        let now = date(10)
        let analysis = DaytimeAnalysis.compute(inputs, hours: hours, calendar: calendar, through: now)
        let timeline = StressTimeline(nil, calendar: calendar, daytime: analysis, hours: hours)
        XCTAssertEqual(timeline.slot(at: date(7, 50)).exclusion, .paused)
        let pulse = timeline.slot(at: date(8, 4))
        XCTAssertEqual(pulse.pulse?.medianBPM, 63)
        XCTAssertEqual(pulse.pulse?.sampleCount, 2)
        XCTAssertEqual(pulse.title, "Quiet pulse only")
        XCTAssertEqual(pulse.band, .gap)
        XCTAssertNil(timeline.slot(at: date(8, 30)).pulse)
        XCTAssertEqual(timeline.slot(at: date(8, 50)).exclusion, .workout)
        XCTAssertEqual(timeline.slot(at: date(9, 1)).exclusion, .asleep)
        XCTAssertEqual(timeline.slot(at: date(9, 15)).pulse?.sampleCount, 1)
        XCTAssertNil(timeline.slot(at: date(10)).pulse)
        XCTAssertTrue(timeline.widgetSnapshot(at: now).marks.isEmpty)
        let coverage = DaytimeCoverage(timeline.elapsed(day: now, through: now))
        XCTAssertEqual(coverage.eligible, 6)
        XCTAssertEqual(coverage.pulseOnly, 2)
        XCTAssertEqual(coverage.scored, 0)
    }

    func testOffHoursAndSleepDoNotEnterTheHRVInput() {
        let inputs = EngineInputs(rmssd: [
            [t(7, 59), t(8, 2), 50], [t(8), t(8, 2), 50],
            [t(8, 10), t(8, 11), 60], [t(8, 16), t(8, 18), 45],
            [t(21, 59), t(22), 40], [t(21, 59), t(22, 1), 40],
        ], hr: [], effort: [], sleep: [[t(8, 5), t(8, 15)]], workouts: [])
        let analysis = DaytimeAnalysis.compute(inputs, hours: hours, calendar: calendar, through: date(23))
        let timeline = StressTimeline(nil, calendar: calendar, daytime: analysis, hours: hours)
        XCTAssertEqual(analysis.stress.bins.reduce(0) { $0 + $1.nReadings }, 2)
        XCTAssertEqual(analysis.newestDaytimeHRV, date(22))
        XCTAssertNil(timeline.slot(at: date(8)).bin)
        XCTAssertEqual(timeline.slot(at: date(8, 15)).bin?.nReadings, 1)
        XCTAssertEqual(timeline.slot(at: date(22)).exclusion, .paused)
    }

    func testCutoffAndCrossWindowSleep() {
        let inputs = EngineInputs(rmssd: [[t(8, 13), t(8, 18), 60], [t(9, 0), t(9, 2), 40]],
                                  hr: [[t(9, 1), 62, 1]], effort: [[t(8, 59), t(9, 7), 4.0]],
                                  sleep: [[t(8, 16), t(8, 30)], [t(9, 6), t(9, 10)]], workouts: [])
        let analysis = DaytimeAnalysis.compute(inputs, hours: hours, calendar: calendar, through: date(9, 5))
        let timeline = StressTimeline(nil, calendar: calendar, daytime: analysis, hours: hours)
        XCTAssertNil(timeline.slot(at: date(8, 10)).bin?.rmssdMs)
        XCTAssertEqual(timeline.slot(at: date(8, 20)).exclusion, .asleep)
        XCTAssertNil(timeline.slot(at: date(9, 1)).exclusion)
        XCTAssertEqual(timeline.slot(at: date(9, 1)).pulse?.sampleCount, 1)
        XCTAssertEqual(timeline.slot(at: date(9, 1)).bin?.nReadings, 1)
    }

    func testScoredWindowKeepsScorerHeartRateAndWidgetExpiresAtPause() {
        let reading = t(21, 40)
        var inputs = EngineInputs(rmssd: [], hr: [], effort: [], sleep: [], workouts: [])
        for day in 0...6 {
            let base = reading - Double(day) * 86400
            inputs.effort.append([base - 3600, base + 300, 1.1])
            for n in 0..<5 { inputs.rmssd.append([base + Double(n), base + 60, Double(44 + day + n)]) }
        }
        inputs.hr = [[reading, 63, 1], [reading + 10, 159, 2], [reading + 20, 150, 0]]
        let now = date(21, 50)
        let expected = BodyStressEngine.compute(inputs).bins.first { $0.start == t(21, 30) }
        let analysis = DaytimeAnalysis.compute(inputs, hours: hours, calendar: calendar, through: now)
        let timeline = StressTimeline(nil, calendar: calendar, daytime: analysis, hours: hours)
        let slot = timeline.slot(at: date(21, 40))
        XCTAssertNotNil(expected?.zone)
        XCTAssertEqual(slot.bin?.zone, expected?.zone)
        XCTAssertEqual(slot.bin?.hrBpm, expected?.hrBpm)
        let snapshot = timeline.widgetSnapshot(at: now)
        XCTAssertFalse(snapshot.visible(at: now, calendar: calendar).compactMap { $0 }.isEmpty)
        XCTAssertEqual(snapshot.expiresAt, date(22))
        XCTAssertTrue(snapshot.visible(at: date(22), calendar: calendar).compactMap { $0 }.isEmpty)
        XCTAssertTrue(timeline.widgetSnapshot(at: date(22)).marks.isEmpty)
    }
}
