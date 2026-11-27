// Synthetic scenarios mirroring `body_stress.py selftest`. Not health records.
import BodyStressCore
import XCTest

final class EngineTests: XCTestCase {
    private let base: Double = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return cal.date(from: DateComponents(year: 2030, month: 1, day: 1))!.timeIntervalSince1970
    }()
    private func ts(_ d: Int, _ h: Int, _ m: Int = 0) -> Double { base + Double(d * 86400 + h * 3600 + m * 60) }

    private func scenario() -> EngineOutput {
        var rmssd: [[Double]] = [], effort: [[Double]] = [], sleep: [[Double]] = []
        for d in 0..<8 {
            sleep.append([ts(d, 0), ts(d, 7)])
            effort.append([ts(d, 7), ts(d, 23, 59), 1.2])
            for h in [10, 15] {
                for k in 0..<6 {
                    rmssd.append([ts(d, h, 5 * k), ts(d, h, 5 * k + 5), (h == 10 ? 50 : 30) + Double(k % 3)])
                }
            }
        }
        rmssd += [[ts(8, 15), ts(8, 15, 5), 24], [ts(8, 10), ts(8, 10, 5), 36],
                  [ts(8, 3), ts(8, 3, 5), 30], [ts(8, 17), ts(8, 17, 5), 30]]
        sleep.append([ts(8, 0), ts(8, 7)])
        effort += [[ts(8, 7), ts(8, 16, 50), 1.2], [ts(8, 16, 58), ts(8, 17, 5), 2.5]]
        rmssd += [[ts(9, 15), ts(9, 15, 5), 24], [ts(9, 15, 5), ts(9, 15, 10), 24]]
        sleep.append([ts(9, 0), ts(9, 7)])
        effort += [[ts(9, 7), ts(9, 14, 49), 1.2], [ts(9, 14, 50), ts(9, 14, 54), 2.5],
                   [ts(9, 14, 55), ts(9, 23, 59), 1.2]]
        return BodyStressEngine.compute(EngineInputs(rmssd: rmssd, hr: [], effort: effort, sleep: sleep, workouts: []))
    }

    private func bin(_ out: EngineOutput, _ d: Int, _ h: Int) -> Bin {
        out.bins.first { $0.start == ts(d, h) }!
    }

    func testHistoryGate() {
        let out = scenario()
        XCTAssertEqual(bin(out, 3, 10).reason, "history_not_ready")
    }

    func testTimeOfDayMatchingVersusSingleBaseline() {
        let b = bin(scenario(), 7, 15)
        XCTAssertNotEqual(b.zone, .stressed, "a usual afternoon dip is not stress")
        XCTAssertEqual(b.ouraZone, .stressed, "the single-baseline structure flags it")
    }

    func testClearDropAndMorningDrop() {
        let out = scenario()
        XCTAssertEqual(bin(out, 8, 15).zone, .stressed)
        XCTAssertTrue(bin(out, 8, 15).clear)
        XCTAssertEqual(bin(out, 8, 10).zone, .stressed)
    }

    func testGates() {
        let out = scenario()
        XCTAssertEqual(bin(out, 8, 3).reason, "asleep")
        XCTAssertEqual(bin(out, 8, 17).reason, "active")
        XCTAssertTrue(bin(out, 9, 15).moved)
        XCTAssertEqual(bin(out, 9, 15).reason, "history_not_ready", "after-movement readings need after-movement history")
    }

    func testDSTDayKeepsEveryBin() {
        // 2030-03-10 is a 23-hour day in Los Angeles; 2030-11-03 is a 25-hour day.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (day, hours) in [((3, 10), 23), ((11, 3), 25)] {
            let start = cal.date(from: DateComponents(year: 2030, month: day.0, day: day.1, hour: 12))!.timeIntervalSince1970
            let out = BodyStressEngine.compute(EngineInputs(rmssd: [[start, start + 300, 40]], hr: [],
                                                            effort: [], sleep: [], workouts: []))
            XCTAssertEqual(out.bins.count, hours * 4)
        }
    }
}
