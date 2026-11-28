import BodyStressCore
import SwiftUI

func trackingHourLabel(_ hour: Int) -> String {
    Date(timeIntervalSince1970: Double(hour) * 3600)
        .formatted(Date.FormatStyle(time: .shortened, timeZone: TimeZone(secondsFromGMT: 0)!))
}

struct SettingsScreen: View {
    let model: WatchModel
    @Binding var theme: String
    @Binding var mode: Thermocline.Mode
    @Binding var accent: Thermocline.Accent
    let style: WatchStyle

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                eyebrow("PAUSE RECORDING", style.tint)
                hourPicker("From", isStart: false)
                hourPicker("Until", isStart: true)
                Text("Body Stress won’t read or score Health data in this window (local Watch time). Apple Watch keeps recording as usual. Changing it updates your history. Recorded sleep is always excluded.")
                    .font(.footnote).foregroundStyle(style.muted)
                if model.ready && !model.isPreview {
                    eyebrow("WATCH DATA", style.tint)
                    Group {
                        if let check = model.lastChecked {
                            Text("Last check: \(check.formatted(date: .abbreviated, time: .shortened))")
                        }
                        if let saved = model.newestDaytimeHRV {
                            Text("Newest daytime HRV ended: \(saved.formatted(date: .abbreviated, time: .shortened))")
                        }
                        if model.backgroundUnavailable { Text("Some background updates aren’t available. Open the app to refresh.") }
                    }
                    .font(.footnote).foregroundStyle(style.muted)
                    if WidgetCache.configured {
                        Toggle("Show bands in Smart Stack", isOn: Binding(get: { model.shareWidget }, set: model.setWidget))
                        Text("Off by default. Shows recent bands and times, not HRV or heart-rate values. The system may take time to hide its cached view after you turn it off.")
                            .font(.footnote).foregroundStyle(style.muted)
                        if model.widgetProblem {
                            Text("Couldn’t update widget storage. Remove the widget if you want it hidden immediately.")
                                .font(.footnote).foregroundStyle(style.muted)
                        }
                    } else {
                        Text("Smart Stack isn’t included in this build.").font(.footnote).foregroundStyle(style.muted)
                    }
                }
                eyebrow("APPEARANCE", style.tint)
                ForEach(["thermocline", "classic"], id: \.self) { item in
                    Button {
                        theme = item
                    } label: {
                        choice(item.capitalized, selected: theme == item) {
                            if item == "thermocline" {
                                ThermoclineThemeThumbnail(accent: accent, colorScheme: style.scheme)
                            } else {
                                RoundedRectangle(cornerRadius: 8).fill(style.scheme == .dark ? Color.black : .white)
                                    .overlay(alignment: .bottomTrailing) {
                                        Capsule().fill(.blue).frame(width: 24, height: 10).padding(6)
                                    }
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.3)))
                                    .frame(width: 56, height: 40)
                                    .accessibilityHidden(true)
                            }
                        }
                    }.buttonStyle(.plain)
                }
                ForEach(Thermocline.Mode.allCases) { item in
                    Button {
                        mode = item
                    } label: {
                        choice(item.displayName, selected: mode == item) {
                            ModeThumbnail(mode: item, accent: accent)
                        }
                    }.buttonStyle(.plain)
                }
                if !style.classic {
                    eyebrow("ACCENT · \(accent.displayName.uppercased())", style.tint)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                        ForEach(Thermocline.Accent.allCases) { value in
                            Button { accent = value } label: { AccentSwatch(accent: value, selected: accent == value) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(value.displayName)
                                .accessibilityAddTraits(accent == value ? .isSelected : [])
                        }
                    }
                }
                Text("A wellness estimate, not a diagnosis or a live alert.")
                    .font(.footnote).foregroundStyle(style.muted)
            }
            .padding(.horizontal, 4)
        }
        .stressScreen(style)
        .navigationTitle("Settings")
    }

    private func hourPicker(_ label: String, isStart: Bool) -> some View {
        let other = isStart ? model.hours.end : model.hours.start
        return Picker(label, selection: Binding(get: { isStart ? model.hours.start : model.hours.end }, set: { value in
            if isStart { model.setTrackingHours(start: value, end: model.hours.end) }
            else { model.setTrackingHours(start: model.hours.start, end: value) }
        })) {
            ForEach((0..<24).filter { $0 != other }, id: \.self) { hour in
                Text(trackingHourLabel(hour)).tag(hour)
            }
        }
        .pickerStyle(.navigationLink)
    }

    private func choice<Thumbnail: View>(_ title: String, selected: Bool, @ViewBuilder preview: () -> Thumbnail) -> some View {
        HStack(spacing: 6) {
            preview()
            Text(title).font(.footnote)
            Spacer(minLength: 0)
            if selected { Image(systemName: "checkmark").font(.caption).foregroundStyle(style.tint).accessibilityHidden(true) }
        }
        .frame(minHeight: 44)
        .padding(4)
        .background(style.panel, in: RoundedRectangle(cornerRadius: Thermocline.Radius.sm))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
