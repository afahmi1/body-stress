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
                            Task { await model.refresh() }
                        } label: {
                            Label(model.busy ? "Checking…" : "Refresh", systemImage: "arrow.clockwise")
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
        let slots = model.timeline.elapsed(day: now, through: now)
        let scored = slots.filter { $0.band != .gap }
        let latest = scored.last
        let recent = Array(slots.suffix(24))
        return VStack(alignment: .leading, spacing: 8) {
            eyebrow("TODAY", style.tint)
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
            } else {
                Text(model.busy && model.lastChecked == nil ? "Checking Health…" : "No scored window yet")
                    .font(.headline)
            }
            if let start = recent.first?.start {
                ReadingStrip(bands: recent.map(\.band), accent: style.tint, classic: style.classic)
                Text("\(timeLabel(start)) – now")
                    .font(.caption2).foregroundStyle(style.muted)
            }
            Text("\(scored.count) of \(slots.count) windows scored")
                .font(.caption2).monospacedDigit().foregroundStyle(style.muted)
                .accessibilityLabel("\(scored.count) of \(slots.count) elapsed windows scored today")

            if model.readFailed {
                Text("Latest refresh failed. Earlier scores may be out of date.")
                    .font(.footnote).foregroundStyle(style.muted)
            } else if model.newestHRV == nil && model.lastChecked != nil {
                Text("No Recovery HRV was returned. Check device support and Health access.")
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
                    Label(focus.band.title, systemImage: focus.band.glyph).font(.headline)
                    Text(focus.explanation).font(.footnote).foregroundStyle(style.muted)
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
                    let slots = model.timeline.elapsed(day: date, through: now)
                    let count = slots.filter { $0.band != .gap }.count
                    if model.readFailed { StaleNote(style: style) }
                    Text("\(count) of \(slots.count) elapsed windows scored")
                        .font(.footnote).monospacedDigit().foregroundStyle(style.muted)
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
            Label(slot.band.title, systemImage: slot.band.glyph).font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
