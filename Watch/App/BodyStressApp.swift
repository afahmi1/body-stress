import BodyStressTimeline
import SwiftUI
import WatchKit

@MainActor
final class BodyStressDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        // Attach on every process launch to catch HealthKit background wakeups.
        WatchModel.shared.startObserving()
    }
}

enum WatchRoute: Hashable {
    case settings, lookUp, detail(Date), day(Date)
    #if DEBUG && targetEnvironment(simulator)
    case widgetPreview
    #endif
}

struct WatchStyle {
    let scheme: ColorScheme
    let accent: Thermocline.Accent
    let classic: Bool
    var bg: Color { classic ? (scheme == .dark ? .black : .white) : Thermocline.Palette.bgToken.color(for: scheme) }
    var panel: Color { classic ? .primary.opacity(0.10) : Thermocline.Palette.surface1Token.color(for: scheme) }
    var text: Color { classic ? .primary : Thermocline.Palette.textToken.color(for: scheme) }
    var muted: Color { classic ? .secondary : Thermocline.Palette.text3Token.color(for: scheme) }
    var tint: Color { classic ? .blue : accent.color(for: scheme) }
    var onTint: Color { classic ? .white : accent.onColor(for: scheme) }
}

@main
struct BodyStressApp: App {
    @WKApplicationDelegateAdaptor(BodyStressDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("bodyStressTheme") private var theme = "thermocline"
    @AppStorage("bodyStressMode") private var mode: Thermocline.Mode = .system
    @AppStorage("bodyStressAccent") private var accent: Thermocline.Accent = .crown
    @State private var path: [WatchRoute] = []
    private let model = WatchModel.shared

    var body: some Scene {
        WindowGroup {
            StyleHost(accent: accent, classic: theme == "classic", override: mode.colorScheme) { style in
                NavigationStack(path: $path) {
                    TodayScreen(model: model, style: style)
                        .navigationDestination(for: WatchRoute.self) { route in
                            switch route {
                            case .settings:
                                SettingsScreen(model: model, theme: $theme, mode: $mode, accent: $accent, style: style)
                            case .lookUp:
                                LookupScreen(calendar: model.timeline.calendar, style: style)
                            case .day(let date):
                                DayScreen(date: date, model: model, style: style)
                            case .detail(let date):
                                MomentScreen(moment: date, model: model, style: style)
                            #if DEBUG && targetEnvironment(simulator)
                            case .widgetPreview:
                                RecentWidgetCard(snapshot: nil, now: .now)
                                    .frame(height: 90).stressPanel(style).stressScreen(style)
                                    .navigationTitle("Widget preview")
                            #endif
                            }
                        }
                }
                .tint(style.tint)
                .thermoclineAccent(accent)
                .task {
                    #if DEBUG && targetEnvironment(simulator)
                    if model.isPreview {
                        switch ProcessInfo.processInfo.environment["BODY_STRESS_PREVIEW_ROUTE"] {
                        case "lookup": path = [.lookUp]
                        case "moment": path = [.lookUp, .detail(Date())]
                        case "settings": path = [.settings]
                        case "widget": path = [.widgetPreview]
                        default: break
                        }
                    }
                    #endif
                    await model.enableBackground()
                    await model.refresh()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.refresh() } }
                }
            }
        }
    }
}

private struct StyleHost<Content: View>: View {
    let accent: Thermocline.Accent
    let classic: Bool
    let override: ColorScheme?
    @ViewBuilder let content: (WatchStyle) -> Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let resolved = override ?? scheme
        TimelineView(.everyMinute) { tick in
            content(WatchStyle(scheme: resolved, accent: accent, classic: classic))
                .environment(\.colorScheme, resolved)
                .environment(\.stressClock, tick.date)
        }
    }
}

extension EnvironmentValues {
    @Entry var stressClock = Date.now
}

extension View {
    func stressPanel(_ style: WatchStyle) -> some View {
        self.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(style.panel, in: RoundedRectangle(cornerRadius: Thermocline.Radius.md))
    }

    func stressScreen(_ style: WatchStyle) -> some View {
        self.foregroundStyle(style.text)
            // The system clock stays white even when the content opts into Light.
            .background(style.bg.ignoresSafeArea(edges: .bottom))
            .containerBackground(Color.black, for: .navigation)
    }
}

func eyebrow(_ label: String, _ color: Color) -> some View {
    Text(label).font(.system(.caption2, design: .monospaced).weight(.medium))
        .tracking(1.1).foregroundStyle(color)
}

func timeLabel(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
