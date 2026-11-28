import BodyStressCore
import BodyStressHealthKit
import BodyStressTimeline
import Foundation
import HealthKit
import Observation
import WidgetKit

@MainActor @Observable
final class WatchModel {
    static let shared = WatchModel()
    private let source = WatchSignalSource()
    private let defaults = UserDefaults.standard
    private var observers: [HKObserverQuery] = []
    private var refreshTask: Task<Void, Never>?
    private var needsRefresh = false
    private var manualPending = false
    private var scheduleRevision = 0
    private var lastTimeline: StressTimeline?

    private(set) var didRequest = false
    private(set) var connecting = false
    private(set) var lastChecked: Date?
    private(set) var newestDaytimeHRV: Date?
    private(set) var busy = false
    private(set) var readFailed = false
    private(set) var backgroundUnavailable = false
    private(set) var widgetProblem = false
    private(set) var shareWidget = false
    private(set) var timeline: StressTimeline
    private(set) var hours: DaytimeHours

    let isPreview: Bool = {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["BODY_STRESS_UI_PREVIEW"] == "1"
        #else
        false
        #endif
    }()

    var ready: Bool { didRequest || isPreview }
    var healthAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private init() {
        didRequest = defaults.bool(forKey: "didRequestHealthRead")
        let savedHours = DaytimeHours(start: defaults.object(forKey: "trackingStartHour") as? Int ?? DaytimeHours.standard.start,
                                      end: defaults.object(forKey: "trackingEndHour") as? Int ?? DaytimeHours.standard.end)
        hours = savedHours
        timeline = StressTimeline(nil, calendar: StressTimeline.watchCalendar, hours: savedHours)
        if !isPreview { shareWidget = WidgetCache.enabled }
    }

    func tracking(at now: Date) -> Bool { hours.contains(now, calendar: StressTimeline.watchCalendar) }

    func setTrackingHours(start: Int, end: Int) {
        guard start != end, (0..<24).contains(start), (0..<24).contains(end) else { return }
        let updated = DaytimeHours(start: start, end: end)
        guard updated != hours else { return }
        hours = updated
        scheduleRevision += 1
        defaults.set(start, forKey: "trackingStartHour")
        defaults.set(end, forKey: "trackingEndHour")
        timeline = StressTimeline(nil, calendar: StressTimeline.watchCalendar, hours: updated)
        lastTimeline = nil
        lastChecked = nil
        newestDaytimeHRV = nil
        readFailed = false
        if shareWidget { publishWidget(nil) }
        Task { await refresh() }
    }

    func connect() async {
        guard !isPreview, healthAvailable, !connecting else { return }
        connecting = true
        defer { connecting = false }
        do {
            try await source.requestAuthorization()
            // Completion reports that the request finished, not that permission was granted.
            didRequest = true
            defaults.set(true, forKey: "didRequestHealthRead")
            if startObserving() { await enableBackground() }
            await refresh()
        } catch {
            readFailed = true
        }
    }

    @discardableResult
    func startObserving() -> Bool {
        guard didRequest, healthAvailable, !isPreview, observers.isEmpty else { return false }
        observers = source.observeChanges { [weak self] in await self?.refresh() }
        return true
    }

    func enableBackground() async {
        guard !observers.isEmpty else { return }
        backgroundUnavailable = !(await source.enableReadingDelivery())
    }

    func refresh(manual: Bool = false) async {
        // The OS may still deliver an overnight observer wake; acknowledge it without reading.
        guard didRequest, healthAvailable, !isPreview, manual || tracking(at: .now) else { return }
        needsRefresh = true
        manualPending = manualPending || manual
        if let refreshTask { await refreshTask.value; return }
        let task = Task { @MainActor in
            busy = true
            defer { busy = false; refreshTask = nil }
            while needsRefresh {
                needsRefresh = false
                let explicit = manualPending
                manualPending = false
                if explicit || tracking(at: .now) { await read() }
            }
        }
        refreshTask = task
        await task.value
    }

    private func read() async {
        let now = Date()
        let hours = hours
        let revision = scheduleRevision
        let calendar = StressTimeline.watchCalendar
        let queryDays = StressTimeline.historyDays + BodyStressConfig().historyDays + 1
        guard let start = calendar.date(byAdding: .day, value: -queryDays, to: calendar.startOfDay(for: now)) else { return }
        do {
            let inputs = try await source.inputs(from: start, to: now)
            let (result, newest) = await Task.detached(priority: .utility) {
                let analysis = DaytimeAnalysis.compute(inputs, hours: hours, calendar: calendar, through: now)
                return (StressTimeline(nil, calendar: calendar, daytime: analysis, hours: hours), analysis.newestDaytimeHRV)
            }.value
            guard revision == scheduleRevision else { return }
            timeline = result
            lastTimeline = result
            newestDaytimeHRV = newest
            lastChecked = now
            readFailed = false
            if shareWidget { publishWidget(tracking(at: .now) ? result.widgetSnapshot(at: now) : nil) }
        } catch {
            guard revision == scheduleRevision else { return }
            readFailed = true
            // Keep the last explicit check time and data, but do not keep publishing it as current.
            if shareWidget { publishWidget(nil) }
        }
    }

    func setWidget(_ enabled: Bool) {
        guard !isPreview else { return }
        do {
            // Don't make a stale snapshot visible when consent is switched back on.
            if enabled { try WidgetCache.store(nil) }
            try WidgetCache.setEnabled(enabled)
            shareWidget = enabled
        } catch {
            if !enabled { try? WidgetCache.store(nil) }
            widgetProblem = true
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetCache.kind)
            return
        }
        if !enabled {
            publishWidget(nil)
        } else if tracking(at: .now), let lastTimeline, let lastChecked, !readFailed,
                  Date().timeIntervalSince(lastChecked) < WidgetSnapshot.lifetime {
            publishWidget(lastTimeline.widgetSnapshot(at: lastChecked))
        } else {
            // Clear old cache before trying an authorized read.
            publishWidget(nil)
            Task { await refresh() }
        }
    }

    private func publishWidget(_ snapshot: WidgetSnapshot?) {
        do {
            try WidgetCache.store(snapshot)
            widgetProblem = false
        } catch {
            widgetProblem = true
        }
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetCache.kind)
    }
}
