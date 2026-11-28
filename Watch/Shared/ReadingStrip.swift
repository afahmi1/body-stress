import BodyStressTimeline
import SwiftUI

extension ReadingBand {
    var glyph: String {
        switch self {
        case .gap: "minus"
        case .restored: "arrow.down.to.line"
        case .relaxed: "arrow.down"
        case .engaged: "equal"
        case .elevated: "waveform.path"
        case .postWorkout: "figure.walk"
        }
    }

    var height: CGFloat {
        switch self {
        case .gap: 2
        case .restored: 5
        case .relaxed: 9
        case .engaged: 13
        case .elevated, .postWorkout: 18
        }
    }

    func color(in scheme: ColorScheme, accent: Color, classic: Bool) -> Color {
        if classic {
            switch self {
            case .gap: Color.secondary.opacity(0.35)
            case .restored, .relaxed: .mint
            case .engaged: .blue
            case .elevated: .orange
            case .postWorkout: .purple
            }
        } else {
            switch self {
            case .gap: Thermocline.Palette.text3Token.color(for: scheme).opacity(0.42)
            case .restored: accent
            case .relaxed: accent.opacity(0.7)
            case .engaged: Thermocline.Palette.text3Token.color(for: scheme)
            case .elevated: Thermocline.Palette.chestnutToken.color(for: scheme)
            case .postWorkout: Thermocline.Palette.plumToken.color(for: scheme)
            }
        }
    }
}

struct ReadingStrip: View {
    let bands: [ReadingBand]
    let accent: Color
    var classic = false
    var pulseOnly: Set<Int> = []
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .bottom, spacing: bands.count > 16 ? 2 : 3) {
            ForEach(bands.indices, id: \.self) { i in
                let band = bands[i]
                let color = band.color(in: scheme, accent: accent, classic: classic)
                if pulseOnly.contains(i) {
                    Circle().strokeBorder(.secondary, lineWidth: 1)
                        .frame(width: 3, height: 3).frame(maxWidth: .infinity)
                } else {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(band == .postWorkout ? color.opacity(0.30) : color)
                        .overlay {
                            if band == .postWorkout { RoundedRectangle(cornerRadius: 1).strokeBorder(color) }
                        }
                        .frame(height: band.height)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(height: 18, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

struct RecentWidgetCard: View {
    let snapshot: WidgetSnapshot?
    let now: Date
    @Environment(\.colorScheme) private var scheme
    private var slots: [WidgetSnapshot.Mark?] {
        snapshot?.visible(at: now, calendar: StressTimeline.watchCalendar) ?? Array(repeating: nil, count: WidgetSnapshot.capacity)
    }

    var body: some View {
        let entries = slots
        let newest = entries.compactMap { $0 }.last
        VStack(alignment: .leading, spacing: 3) {
            Label("BODY STRESS", systemImage: "waveform.path")
                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                .foregroundStyle(Thermocline.Accent.crown.color(for: scheme))
                .widgetAccentable()
            Group {
                Text(newest?.band.title ?? (snapshot == nil ? "Open to set up" : "No recent score"))
                    .font(.system(.headline, design: .default))
                    .lineLimit(1)
                ReadingStrip(bands: entries.map { $0?.band ?? .gap }, accent: Thermocline.Accent.crown.color(for: scheme))
                if let newest {
                    Text("Window \(newest.start.formatted(date: .omitted, time: .shortened))")
                        .font(.system(.caption2, design: .monospaced).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(snapshot == nil ? "Off by default" : "Gaps: no score")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .privacySensitive()
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
