import BodyStressCore
import BodyStressTimeline
import SwiftUI

struct TodayScreen: View {
    let model: WatchModel
    let style: WatchStyle
    @Environment(\.stressClock) private var clock

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if model.ready {
                    today(max(clock, .now))
                    NavigationLink(value: WatchRoute.lookUp) {
                        Label("Look up a time", systemImage: "clock.magnifyingglass")
                    }
                    .accessibilityIdentifier("lookupLink")
                    if model.isPreview { eyebrow("PREVIEW · NO HEALTH DATA", style.muted) }
                    if !model.isPreview {
                        Button {
                            Task { await model.refresh(manual: true) }
                        } label: {
                            Label(model.busy ? "Checking…" : model.tracking(at: max(clock, .now)) ? "Refresh" : "Refresh daytime data",
                                  systemImage: "arrow.clockwise")
                        }
                        .disabled(model.busy)
                    }
                } else {
                    eyebrow("PASSIVE · ON WATCH", style.tint)
                    Text("See how your body responded.")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Uses saved Watch readings. No ratings or extra workouts.")
                        .font(.footnote).foregroundStyle(style.muted)
                    if model.healthAvailable {
                        Button {
                            Task { await model.connect() }
                        } label: {
                            Text(model.connecting ? "Opening Health…" : "Connect Health").foregroundStyle(style.onTint)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.connecting)
                        if model.readFailed { Text("Couldn’t open Health access. Try again.").font(.footnote) }
                    } else {
                        Text("Health data is unavailable here.").font(.footnote)
                    }
                }
                NavigationLink(value: WatchRoute.settings) { Label("Settings", systemImage: "gearshape") }
            }
            .padding(.horizontal, 4)
        }
        .stressScreen(style)
        .navigationTitle("Body Stress")
    }

    private func today(_ now: Date) -> some View {
        let elapsed = model.timeline.elapsed(day: now, through: now)
        let slots = elapsed.filter { $0.exclusion != .paused }
        let coverage = DaytimeCoverage(slots)
        let latest = slots.last { $0.band != .gap }
        let latestPulseOnly = slots.last { $0.band == .gap && $0.pulse != nil }
        let recent = Array(elapsed.prefix { $0.start <= (slots.last?.start ?? .distantPast) }.suffix(24))
        let tracking = model.tracking(at: now)
        return VStack(alignment: .leading, spacing: 8) {
            eyebrow("TODAY", style.tint)
            if !tracking {
                Label("Recording paused", systemImage: "moon").font(.footnote.weight(.semibold))
                Text("Paused \(trackingHourLabel(model.hours.end))–\(trackingHourLabel(model.hours.start))")
                    .font(.caption2).foregroundStyle(style.muted)
            }
            if let latest {
                NavigationLink(value: WatchRoute.detail(latest.start)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(latest.band.title, systemImage: latest.band.glyph)
                            .font(.headline)
                        Text("Window \(timeLabel(latest.start))")
                            .font(.system(.caption2, design: .monospaced).monospacedDigit())
                            .foregroundStyle(style.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            } else if tracking || coverage.eligible > 0 {
                Text(model.busy && model.lastChecked == nil ? "Checking Health…" : "No scored window yet")
                    .font(.headline)
            }
            if let pulseSlot = latestPulseOnly, let pulse = pulseSlot.pulse,
               latest.map({ pulseSlot.start > $0.start }) ?? true {
                NavigationLink(value: WatchRoute.detail(pulseSlot.start)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Quiet pulse \(pulse.medianBPM.formatted(.number.precision(.fractionLength(0)))) bpm", systemImage: "heart")
                            .font(.footnote.weight(.semibold))
                        Text("\(timeLabel(pulseSlot.start)) · not a stress score")
                            .font(.caption2).foregroundStyle(style.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
            }
            if let start = recent.first?.start {
                ReadingStrip(bands: recent.map(\.band), accent: style.tint, classic: style.classic,
                             pulseOnly: Set(recent.indices.filter { recent[$0].band == .gap && recent[$0].pulse != nil }))
                Text("\(timeLabel(start)) – \(timeLabel(min(now, recent.last?.end ?? now)))")
                    .font(.caption2).foregroundStyle(style.muted)
            }
            if coverage.eligible > 0 { CoverageLine(coverage: coverage, style: style) }

            if model.readFailed {
                Text("Latest refresh failed. Earlier scores may be out of date.")
                    .font(.footnote).foregroundStyle(style.muted)
            } else if model.newestDaytimeHRV == nil && model.lastChecked != nil {
                Text("No Recovery HRV was found within eligible daytime windows.")
                    .font(.footnote).foregroundStyle(style.muted)
            }
        }
        .stressPanel(style)
        .accessibilityHint("A gap means a window was not scored, not that you were calm.")
    }
}

struct LookupScreen: View {
    let calendar: Calendar
    let style: WatchStyle
    @State private var moment = Date()
    @State private var choosingDay = false
    @Environment(\.stressClock) private var clock

    var body: some View {
        let now = max(clock, .now)
        let bounds = StressTimeline(nil, calendar: calendar).lookupBounds(through: now)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    choosingDay = true
                } label: {
                    Label(moment.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated)), systemImage: "calendar")
                        .font(.footnote.weight(.semibold))
                }
                .accessibilityLabel("Day, \(moment.formatted(date: .abbreviated, time: .omitted))")
                DatePicker("Time", selection: $moment, in: bounds, displayedComponents: .hourAndMinute)
                    .frame(minHeight: 48)
                if !bounds.contains(moment) {
                    Text("Choose a past time within the last 28 days.").font(.caption2).foregroundStyle(style.muted)
                } else {
                    NavigationLink(value: WatchRoute.detail(moment)) { Label("Review window", systemImage: "arrow.right") }
                    NavigationLink("Review this day", value: WatchRoute.day(moment))
                }
            }
            .padding(.horizontal, 4)
        }
        .stressScreen(style)
        .navigationTitle("Look up")
        .sheet(isPresented: $choosingDay) {
            NavigationStack {
                List(0..<StressTimeline.historyDays, id: \.self) { offset in
                    if let day = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now)) {
                        Button {
                            let components = calendar.dateComponents([.hour, .minute], from: moment)
                            let target = calendar.date(bySettingHour: components.hour ?? 0,
                                                       minute: components.minute ?? 0, second: 0, of: day) ?? day
                            moment = min(target, Date())
                            choosingDay = false
                        } label: {
                            Text(offset == 0 ? "Today" : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        }
                    }
                }
                .stressScreen(style)
                .navigationTitle("Choose day")
            }
        }
    }
}

struct MomentScreen: View {
    let moment: Date
    let model: WatchModel
    let style: WatchStyle
    @Environment(\.stressClock) private var clock

    var body: some View {
        let now = max(clock, .now)
        Group {
            if model.timeline.lookupBounds(through: now).contains(moment) {
                details(at: now)
            } else {
                Text("This time is outside the 28-day lookup.").font(.footnote)
            }
        }
        .stressScreen(style)
        .navigationTitle("At that time")
    }

    private func details(at now: Date) -> some View {
        let focus = model.timeline.slot(at: moment)
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if model.readFailed { StaleNote(style: style) }
                VStack(alignment: .leading, spacing: 6) {
                    eyebrow(moment.formatted(date: .abbreviated, time: .omitted).uppercased(), style.tint)
                    Text("\(timeLabel(focus.start)) – \(timeLabel(focus.end))")
                        .font(.system(.footnote, design: .monospaced).monospacedDigit())
                        .foregroundStyle(style.muted)
                    Label(focus.title, systemImage: slotGlyph(focus)).font(.headline)
                    Text(focus.explanation).font(.footnote).foregroundStyle(style.muted)
                    if focus.band == .gap, let pulse = focus.pulse {
                        Text("Quiet pulse: \(pulse.medianBPM.formatted(.number.precision(.fractionLength(0)))) bpm")
                            .font(.system(.footnote, design: .monospaced).monospacedDigit())
                        Text(pulse.sampleCount == 1 ? "One still reading · not a stress score." :
                            "\(pulse.sampleCount) still readings · not a stress score.")
                            .font(.footnote).foregroundStyle(style.muted)
                    }
                    if let bin = focus.bin, bin.zone != nil {
                        if let hrv = bin.rmssdMs {
                            Text("HRV \(hrv.formatted(.number.precision(.fractionLength(1)))) ms")
                                .font(.system(.footnote, design: .monospaced).monospacedDigit())
                        }
                        if let rank = bin.hrvRank {
                            Text("HRV percentile: \(rank.formatted(.number.precision(.fractionLength(0))))")
                                .font(.footnote)
                        }
                        if let bpm = bin.hrBpm {
                            Text("Quiet HR: \(bpm.formatted(.number.precision(.fractionLength(0)))) bpm\(bin.hrHigh ? " · high for you" : "")")
                                .font(.footnote)
                        } else {
                            Text("No comparable heart-rate reading.").font(.footnote).foregroundStyle(style.muted)
                        }
                        if bin.moved { Text("Matched with other recent-movement windows.").font(.footnote) }
                        if bin.postWorkoutMin != nil { Text("Near a recorded workout; cause is unknown.").font(.footnote) }
                    }
                }
                .stressPanel(style)
                Text("A score can’t tell you what you felt or what caused the change.")
                    .font(.footnote).foregroundStyle(style.muted)
                eyebrow("NEARBY WINDOWS", style.tint)
                ForEach(model.timeline.context(around: moment, through: now).filter { $0.id != focus.id }) { slot in
                    NavigationLink(value: WatchRoute.detail(slot.start)) { SlotRow(slot: slot, style: style) }
                }
            }
            .padding(.horizontal, 4)
        }
    }
}

struct DayScreen: View {
    let date: Date
    let model: WatchModel
    let style: WatchStyle
    @Environment(\.stressClock) private var clock

    var body: some View {
        let now = max(clock, .now)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                eyebrow("DAY TIMELINE", style.tint)
                if model.timeline.lookupBounds(through: now).contains(date) {
                    let slots = model.timeline.elapsed(day: date, through: now).filter { $0.exclusion != .paused }
                    if model.readFailed { StaleNote(style: style) }
                    if slots.isEmpty { Text("No elapsed recording hours on this day.").font(.footnote) }
                    else { CoverageLine(coverage: DaytimeCoverage(slots), style: style) }
                    ForEach(slots.reversed()) { slot in
                        NavigationLink(value: WatchRoute.detail(slot.start)) { SlotRow(slot: slot, style: style) }
                    }
                } else {
                    Text("This day is outside the 28-day lookup.").font(.footnote)
                }
            }
            .padding(.horizontal, 4)
        }
        .stressScreen(style)
        .navigationTitle(date.formatted(date: .abbreviated, time: .omitted))
    }
}

private struct StaleNote: View {
    let style: WatchStyle
    var body: some View {
        Label("Latest check failed. Scores may be out of date.", systemImage: "arrow.clockwise.circle")
            .font(.footnote).foregroundStyle(style.muted)
    }
}

private struct SlotRow: View {
    let slot: TimelineSlot
    let style: WatchStyle
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            eyebrow(timeLabel(slot.start), style.muted)
            Label(slot.title, systemImage: slotGlyph(slot)).font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private func slotGlyph(_ slot: TimelineSlot) -> String {
    switch slot.exclusion {
    case .paused, .asleep: "moon"
    case .workout: "figure.walk"
    case nil: slot.band == .gap && slot.pulse != nil ? "heart" : slot.band.glyph
    }
}

private struct CoverageLine: View {
    let coverage: DaytimeCoverage
    let style: WatchStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(coverage.scored) of \(coverage.eligible) tracking windows scored")
            if coverage.pulseOnly > 0 {
                Label("\(coverage.pulseOnly) more with pulse only", systemImage: "circle")
            }
        }
        .font(.caption2).monospacedDigit().foregroundStyle(style.muted)
        .accessibilityElement(children: .combine)
    }
}
