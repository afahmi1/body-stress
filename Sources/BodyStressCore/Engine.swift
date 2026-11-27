// Body Stress engine: an Oura-style daytime stress timeline from Apple Watch samples.
//
// Passive: inputs are saved Watch measurements only (Recovery HRV as RMSSD, heart rate
// with motion context, physical effort in METs, sleep stages, workouts). No ratings or
// moods. Output describes a physiological stress response, not a feeling or a cause.
//
// This is a line-for-line port of replay/body_stress.py `compute()`; the parity tool
// checks both produce the same bins, episodes and day labels from the same inputs.

import Foundation

public struct BodyStressConfig: Sendable, Codable, Equatable {
    public var timeZoneID = "America/Los_Angeles"
    public var metMax = 1.8                // reverse-engineered Oura validator gate
    public var metLookbackMin = 5.0
    public var settleMin = 15.0            // "moved" = effort > metMax 5–15 min before a reading
    public var postWorkoutHours = 3.0
    public var sleepMergeGapMin = 30.0
    public var historyDays = 21            // Oura patent example window
    public var minHistoryDays = 5          // Oura white paper minimum
    public var dayMinSamples = 6
    public var ouraNeutralMs = 3.0         // reverse-engineered 2/3/4 ms neutral zone
    public var todWindowMin = 90.0
    public var minPoolReadings = 20
    public var quartiles = [25.0, 50.0, 75.0]
    public var clearPct = 10.0
    public var hrHighPct = 75.0
    public var minHRPool = 50
    public var binMinutes = 15
    public var dayLabelShare = 0.25
    public var dayMinBins = 4
    public init() {}
}

/// Epoch-second inputs in the same shape as the Python replay's JSON export.
public struct EngineInputs: Sendable, Codable {
    public var rmssd: [[Double]]     // [start, end, milliseconds]
    public var hr: [[Double]]        // [time, bpm, motion context 0/1/2]
    public var effort: [[Double]]    // [start, end, METs]
    public var sleep: [[Double]]     // [start, end]
    public var workouts: [[Double]]  // [start, end]
    public init(rmssd: [[Double]], hr: [[Double]], effort: [[Double]], sleep: [[Double]], workouts: [[Double]]) {
        self.rmssd = rmssd; self.hr = hr; self.effort = effort; self.sleep = sleep; self.workouts = workouts
    }
}

public enum Zone: String, Sendable, Codable { case stressed, engaged, relaxed, restored }

public struct Bin: Sendable, Codable {
    public var start: Double, end: Double, day: String
    public var nReadings = 0, nQuiet = 0
    public var zone: Zone?, reason: String?
    public var rmssdMs: Double?, hrvRank: Double?, poolN: Int?, poolDays: Int?
    public var clear = false, clearRestored = false
    public var hrBpm: Double?, hrRank: Double?, hrHigh = false
    public var metMax: Double?, postWorkoutMin: Int?, moved = false
    public var ouraZone: Zone?, ouraIntensityMs: Double?, ouraBaselineMs: Double?
}

public struct Episode: Sendable, Codable {
    public var start: Double, end: Double, day: String
    public var stressedBins: Int, quietReadings: Int, lowestHRVRank: Double
    public var clear: Bool, hrHighBins: Int, postWorkout: Bool, movedBins: Int
    public var grade: String   // strong | moderate | weak | post-workout
}

public struct DaySummary: Sendable, Codable {
    public var day: String, scoredBins: Int
    public var stressed: Int, engaged: Int, relaxed: Int, restored: Int
    public var clearStressMin: Int, clearRestoredMin: Int, label: String
    public var ouraScoredBins: Int, ouraStressed: Int, ouraRestored: Int, ouraLabel: String
    public var ouraBaselineMs: Double?
}

public struct EngineOutput: Sendable, Codable {
    public var bins: [Bin], episodes: [Episode], days: [DaySummary]
}

// MARK: - Helpers

@inline(__always) func lowerBound(_ xs: [Double], _ v: Double) -> Int {
    var lo = 0, hi = xs.count
    while lo < hi { let m = (lo + hi) / 2; if xs[m] < v { lo = m + 1 } else { hi = m } }
    return lo
}

@inline(__always) func upperBound(_ xs: [Double], _ v: Double) -> Int {
    var lo = 0, hi = xs.count
    while lo < hi { let m = (lo + hi) / 2; if xs[m] <= v { lo = m + 1 } else { hi = m } }
    return lo
}

func median(_ xs: [Double]) -> Double? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted(), n = s.count
    return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}

/// Percent of the pool below v, ties counted as half.
public func percentRank(_ sortedPool: [Double], _ v: Double) -> Double {
    let lo = lowerBound(sortedPool, v), hi = upperBound(sortedPool, v)
    return 100.0 * (Double(lo) + 0.5 * Double(hi - lo)) / Double(sortedPool.count)
}

public func ouraZone(_ x: Double, neutral: Double) -> Zone {
    x <= -neutral ? .stressed : x < 0 ? .engaged : x < neutral ? .relaxed : .restored
}

public func watchZone(_ rank: Double, quartiles q: [Double]) -> Zone {
    rank <= q[0] ? .stressed : rank <= q[1] ? .engaged : rank <= q[2] ? .relaxed : .restored
}

struct Intervals {
    let items: [(Double, Double)], starts: [Double], longest: Double
    init(_ raw: [[Double]], mergeGap: Double? = nil) {
        var items = raw.map { ($0[0], $0[1]) }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        if let gap = mergeGap {
            var merged: [(Double, Double)] = []
            for (a, b) in items {
                if let last = merged.last, a - last.1 <= gap { merged[merged.count - 1].1 = max(last.1, b) }
                else { merged.append((a, b)) }
            }
            items = merged
        }
        self.items = items
        starts = items.map(\.0)
        longest = items.map { $0.1 - $0.0 }.max() ?? 0
    }
    func overlaps(_ a: Double, _ b: Double) -> Bool {
        var i = lowerBound(starts, a - longest)
        while i < items.count && items[i].0 <= b {
            if items[i].1 >= a { return true }
            i += 1
        }
        return false
    }
    func lastEnd(before t: Double) -> Double? {
        let i = upperBound(starts, t)
        return items[max(0, i - 50)..<i].map(\.1).filter { $0 <= t }.max()
    }
}

struct EffortIndex {
    let rows: [(Double, Double, Double)], starts: [Double], longest: Double
    init(_ raw: [[Double]]) {
        rows = raw.map { ($0[0], $0[1], $0[2]) }.sorted {
            $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2
        }
        starts = rows.map(\.0)
        longest = rows.map { $0.1 - $0.0 }.max() ?? 0
    }
    func max(in a: Double, _ b: Double) -> Double? {
        var i = lowerBound(starts, a - longest), best: Double?
        while i < rows.count && rows[i].0 <= b {
            if rows[i].1 >= a { best = Swift.max(best ?? rows[i].2, rows[i].2) }
            i += 1
        }
        return best
    }
}

/// Values from the listed pool keys within ±window minutes of tod, plus how many keys contributed.
func todPool(_ pools: [String: ([Double], [Double])], _ keys: [String], _ tod: Double, _ window: Double) -> ([Double], Int) {
    var vals: [Double] = [], used = 0
    for k in keys {
        guard let (tods, values) = pools[k] else { continue }
        let i = lowerBound(tods, tod - window), j = upperBound(tods, tod + window)
        if j > i { vals.append(contentsOf: values[i..<j]); used += 1 }
    }
    return (vals.sorted(), used)
}

struct LocalDays {
    let cal: Calendar
    init(_ id: String) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: id)!
        cal = c
    }
    func key(_ t: Double) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t))
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    func midnight(_ key: String) -> Double {
        let p = key.split(separator: "-").map { Int($0)! }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))!.timeIntervalSince1970
    }
    func adding(_ days: Int, to key: String) -> String {
        let d = cal.date(byAdding: .day, value: days, to: Date(timeIntervalSince1970: midnight(key)))!
        return self.key(d.timeIntervalSince1970)
    }
}

// MARK: - Engine

private struct Reading {
    var start: Double, end: Double, rmssd: Double, day: String
    var status = "quiet", metMax: Double?, postWorkoutMin: Int?, moved = false, ouraIntensity: Double?
}

public enum BodyStressEngine {
    public static func compute(_ inputs: EngineInputs, _ cfg: BodyStressConfig = BodyStressConfig()) -> EngineOutput {
        let days = LocalDays(cfg.timeZoneID)
        let sleep = Intervals(inputs.sleep, mergeGap: cfg.sleepMergeGapMin * 60)
        let workouts = Intervals(inputs.workouts)
        let effort = EffortIndex(inputs.effort)
        let tod = { (t: Double, d: String) in (t - days.midnight(d)) / 60.0 }

        // 1) Gate every HRV reading.
        let raw = inputs.rmssd.sorted {
            $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] != $1[1] ? $0[1] < $1[1] : $0[2] < $1[2]
        }
        var samples: [Reading] = []
        for x in raw {
            let (s, e) = (x[0], x[1])
            var r = Reading(start: s, end: e, rmssd: x[2], day: days.key(s))
            if sleep.overlaps(s, e) { r.status = "asleep" }
            else if workouts.overlaps(s, e) { r.status = "workout" }
            else {
                let m = effort.max(in: s - cfg.metLookbackMin * 60, e)
                r.metMax = m
                if m == nil { r.status = "no_effort_data" }
                else if m! > cfg.metMax { r.status = "active" }
                else {
                    if let last = workouts.lastEnd(before: s), s - last <= cfg.postWorkoutHours * 3600 {
                        r.postWorkoutMin = Int(((s - last) / 60).rounded(.toNearestOrEven))
                    }
                    let before = effort.max(in: s - cfg.settleMin * 60, s - cfg.metLookbackMin * 60)
                    r.moved = before.map { $0 > cfg.metMax } ?? false
                }
            }
            samples.append(r)
        }
        guard let firstDay = samples.map(\.day).min(), let lastDay = samples.map(\.day).max() else {
            return EngineOutput(bins: [], episodes: [], days: [])
        }

        var quietByDay: [String: [Int]] = [:]
        for (i, r) in samples.enumerated() where r.status == "quiet" { quietByDay[r.day, default: []].append(i) }
        var rmPools: [String: ([Double], [Double])] = [:]
        for (d, idx) in quietByDay {
            for i in idx {
                let k = "\(d)|\(samples[i].moved ? 1 : 0)"
                rmPools[k, default: ([], [])].0.append(tod(samples[i].start, d))
                rmPools[k, default: ([], [])].1.append(samples[i].rmssd)
            }
        }

        var hrQuiet: [(Double, Double)] = [], hrPools: [String: ([Double], [Double])] = [:]
        let hrSorted = inputs.hr.sorted {
            $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] != $1[1] ? $0[1] < $1[1] : $0[2] < $1[2]
        }
        for h in hrSorted {
            let (t, bpm, motion) = (h[0], h[1], Int(h[2]))
            if motion != 1 || sleep.overlaps(t, t) || workouts.overlaps(t, t) { continue }
            guard let m = effort.max(in: t - cfg.metLookbackMin * 60, t), m <= cfg.metMax else { continue }
            let d = days.key(t)
            let moved = effort.max(in: t - cfg.settleMin * 60, t - cfg.metLookbackMin * 60).map { $0 > cfg.metMax } ?? false
            hrQuiet.append((t, bpm))
            let k = "\(d)|\(moved ? 1 : 0)"
            hrPools[k, default: ([], [])].0.append(tod(t, d))
            hrPools[k, default: ([], [])].1.append(bpm)
        }
        let hrTimes = hrQuiet.map(\.0)

        // Oura-structure daytime baseline: recency-weighted mean of prior daily medians.
        var dayMedian: [String: Double] = [:]
        for (d, idx) in quietByDay where idx.count >= cfg.dayMinSamples {
            dayMedian[d] = median(idx.map { samples[$0].rmssd })
        }
        var priorDays: [String: [String]] = [:], ouraBaseline: [String: Double] = [:]
        var dayKeys: [String] = []
        var d = firstDay
        while d <= lastDay {
            dayKeys.append(d)
            let prior = (1...cfg.historyDays).map { days.adding(-$0, to: d) }
            priorDays[d] = prior
            let meds = prior.enumerated().compactMap { k, p in dayMedian[p].map { (Double(cfg.historyDays - k), $0) } }
            if meds.count >= cfg.minHistoryDays {
                ouraBaseline[d] = meds.reduce(0) { $0 + $1.0 * $1.1 } / meds.reduce(0) { $0 + $1.0 }
            }
            d = days.adding(1, to: d)
        }
        for i in samples.indices where samples[i].status == "quiet" {
            if let b = ouraBaseline[samples[i].day] { samples[i].ouraIntensity = samples[i].rmssd - b }
        }

        // 2) 15-minute bins stepped in absolute seconds from local midnight.
        let step = Double(cfg.binMinutes * 60)
        var byBin: [Int64: [Int]] = [:]
        for (i, r) in samples.enumerated() {
            let m0 = days.midnight(r.day)
            byBin[Int64(m0 + ((r.start - m0) / step).rounded(.down) * step), default: []].append(i)
        }
        let order = ["asleep", "workout", "active", "no_effort_data"]
        var bins: [Bin] = []
        for key in dayKeys {
            var a = days.midnight(key)
            let dayEnd = days.midnight(days.adding(1, to: key))
            while a < dayEnd {
                let bEnd = a + step
                let rows = byBin[Int64(a)] ?? []
                let q = rows.filter { samples[$0].status == "quiet" }
                var rec = Bin(start: a, end: bEnd, day: key, nReadings: rows.count, nQuiet: q.count)
                rec.ouraBaselineMs = ouraBaseline[key]
                if !q.isEmpty {
                    let v = median(q.map { samples[$0].rmssd })!
                    rec.rmssdMs = v
                    rec.metMax = q.compactMap { samples[$0].metMax }.max()
                    rec.postWorkoutMin = q.compactMap { samples[$0].postWorkoutMin }.min()
                    rec.moved = q.contains { samples[$0].moved }
                    if ouraBaseline[key] != nil {
                        let x = median(q.compactMap { samples[$0].ouraIntensity })!
                        rec.ouraIntensityMs = x
                        rec.ouraZone = ouraZone(x, neutral: cfg.ouraNeutralMs)
                    }
                    let t = tod(a + step / 2, key)
                    let keys = priorDays[key]!.map { "\($0)|\(rec.moved ? 1 : 0)" }
                    let (pool, used) = todPool(rmPools, keys, t, cfg.todWindowMin)
                    rec.poolN = pool.count; rec.poolDays = used
                    if pool.count >= cfg.minPoolReadings && used >= cfg.minHistoryDays {
                        let rk = percentRank(pool, v)
                        rec.hrvRank = rk
                        rec.zone = watchZone(rk, quartiles: cfg.quartiles)
                        rec.clear = rk <= cfg.clearPct
                        rec.clearRestored = rk >= 100 - cfg.clearPct
                        let hrs = Array(hrQuiet[lowerBound(hrTimes, a)..<lowerBound(hrTimes, bEnd)].map(\.1))
                        if !hrs.isEmpty {
                            let bpm = median(hrs)!
                            rec.hrBpm = bpm
                            let (hpool, _) = todPool(hrPools, keys, t, cfg.todWindowMin)
                            if hpool.count >= cfg.minHRPool {
                                let hr = percentRank(hpool, bpm)
                                rec.hrRank = hr
                                rec.hrHigh = hr >= cfg.hrHighPct
                            }
                        }
                    } else { rec.reason = "history_not_ready" }
                } else if !rows.isEmpty {
                    rec.reason = rows.map { samples[$0].status }.min { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }
                } else if sleep.overlaps(a, bEnd - 1) { rec.reason = "asleep" }
                else if workouts.overlaps(a, bEnd - 1) { rec.reason = "workout" }
                else { rec.reason = "no_hrv_reading" }
                bins.append(rec)
                a = bEnd
            }
        }

        // 3) Episodes: runs of stressed bins, bridging at most one unscored awake bin.
        var episodes: [Episode] = [], run: [Bin] = [], gap = 0
        func close() {
            guard !run.isEmpty else { return }
            let quietN = run.reduce(0) { $0 + $1.nQuiet }
            let lowest = run.compactMap(\.hrvRank).min()!
            let clear = lowest <= cfg.clearPct && quietN >= 2
            let hrHigh = run.filter(\.hrHigh).count
            let post = run.contains { $0.postWorkoutMin != nil }
            let grade = post ? "post-workout" : clear && hrHigh > 0 ? "strong" : clear || hrHigh > 0 ? "moderate" : "weak"
            episodes.append(Episode(start: run[0].start, end: run[run.count - 1].end, day: run[0].day,
                                    stressedBins: run.count, quietReadings: quietN, lowestHRVRank: lowest,
                                    clear: clear, hrHighBins: hrHigh, postWorkout: post,
                                    movedBins: run.filter(\.moved).count, grade: grade))
        }
        for b in bins {
            if b.zone == .stressed { run.append(b); gap = 0 }
            else if b.zone == nil && b.reason != "asleep" && !run.isEmpty && gap < 1 { gap += 1 }
            else { close(); run = []; gap = 0 }
        }
        close()

        // 4) Day summaries (white-paper 25% rule; watch scorer applies it to the clear tiers).
        func label(_ s: Int, _ r: Int, _ n: Int) -> String {
            if n < cfg.dayMinBins { return "insufficient" }
            let hiS = Double(s) / Double(n) >= cfg.dayLabelShare, hiR = Double(r) / Double(n) >= cfg.dayLabelShare
            return hiS == hiR ? "normal" : hiS ? "stressful" : "restored"
        }
        var summaries: [DaySummary] = []
        for key in dayKeys {
            let dayBins = bins.filter { $0.day == key }
            let scored = dayBins.filter { $0.zone != nil }, oscored = dayBins.filter { $0.ouraZone != nil }
            let c = { (z: Zone) in scored.filter { $0.zone == z }.count }
            let oc = { (z: Zone) in oscored.filter { $0.ouraZone == z }.count }
            let nClear = scored.filter(\.clear).count, nClearR = scored.filter(\.clearRestored).count
            summaries.append(DaySummary(
                day: key, scoredBins: scored.count, stressed: c(.stressed), engaged: c(.engaged),
                relaxed: c(.relaxed), restored: c(.restored), clearStressMin: nClear * cfg.binMinutes,
                clearRestoredMin: nClearR * cfg.binMinutes, label: label(nClear, nClearR, scored.count),
                ouraScoredBins: oscored.count, ouraStressed: oc(.stressed), ouraRestored: oc(.restored),
                ouraLabel: label(oc(.stressed), oc(.restored), oscored.count), ouraBaselineMs: ouraBaseline[key]))
        }
        return EngineOutput(bins: bins, episodes: episodes, days: summaries)
    }
}
