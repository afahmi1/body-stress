// Parity tool: run the Swift engine on inputs exported by `body_stress.py export-inputs`
// and write its bins, episodes and day labels as JSON for replay/parity.py to compare.
import BodyStressCore
import BodyStressTimeline
import Foundation

let args = CommandLine.arguments
if args.count == 6, args[1] == "--daytime-coverage" {
    guard let zone = TimeZone(identifier: args[5]) else { exit(2) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let formatter = DateFormatter()
    formatter.calendar = calendar; formatter.timeZone = zone
    formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
    guard let first = formatter.date(from: args[3]), formatter.string(from: first) == args[3],
          let last = formatter.date(from: args[4]), formatter.string(from: last) == args[4],
          first <= last, let stop = calendar.date(byAdding: .day, value: 1, to: last) else { exit(2) }
    let inputs = try JSONDecoder().decode(EngineInputs.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
    let hours = DaytimeHours.standard
    let daytime = DaytimeAnalysis.compute(inputs, hours: hours, calendar: calendar, through: stop)
    let timeline = StressTimeline(nil, calendar: calendar, daytime: daytime, hours: hours)
    var total = DaytimeCoverage(), periods = Array(repeating: DaytimeCoverage(), count: 3), days = 0
    var day = first
    while day <= last {
        days += 1
        for slot in timeline.elapsed(day: day, through: stop) {
            total.add(slot)
            let hour = calendar.component(.hour, from: slot.start)
            periods[hour < 5 ? 2 : hour < 12 ? 0 : hour < 18 ? 1 : 2].add(slot)
        }
        day = calendar.date(byAdding: .day, value: 1, to: day)!
    }
    print("\(args[3]) to \(args[4]) inclusive, \(zone.identifier), \(days) days, \(hours.start):00–\(hours.end):00")
    print("Window counts (recorded sleep/workout and off-hours excluded):")
    for (label, row) in zip(["All", "morning (05–12)", "afternoon (12–18)", "evening (18–05)"], [total] + periods) {
        let any = row.scored + row.pulseOnly
        let rate = row.eligible > 0 ? 100.0 * Double(any) / Double(row.eligible) : 0
        print("\(label): \(row.eligible) eligible · \(row.scored) scored · \(row.pulseOnly) pulse only · \(row.eligible - any) neither · \(String(format: "%.1f", rate))% with data")
    }
    exit(0)
}
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: body-stress-parity INPUTS.json OUTPUT.json\n       body-stress-parity --daytime-coverage INPUTS.json FROM_DAY THROUGH_DAY TIME_ZONE\n".utf8))
    exit(2)
}
let inputs = try JSONDecoder().decode(EngineInputs.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let started = Date()
let out = BodyStressEngine.compute(inputs)
let elapsed = Date().timeIntervalSince(started)
let enc = JSONEncoder()
enc.outputFormatting = [.sortedKeys]
try enc.encode(out).write(to: URL(fileURLWithPath: args[2]))
print("swift engine: \(out.bins.count) bins, \(out.episodes.count) episodes, \(out.days.count) days in \(String(format: "%.2f", elapsed)) s")
