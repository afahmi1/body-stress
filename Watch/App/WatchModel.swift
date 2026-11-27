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
    private var lastTimeline: StressTimeline?

    private(set) var didRequest = false
    private(set) var connecting = false
    private(set) var lastChecked: Date?
    private(set) var newestHRV: Date?
    private(set) var busy = false
    private(set) var readFailed = false
    private(set) var backgroundUnavailable = false
    private(set) var widgetProblem = false
    private(set) var shareWidget = false
    private(set) var timeline = StressTimeline(nil, calendar: StressTimeline.watchCalendar)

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
        if !isPreview { shareWidget = WidgetCache.enabled }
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

    func refresh() async {
        guard didRequest, healthAvailable, !isPreview else { return }
        needsRefresh = true
        if let refreshTask { await refreshTask.value; return }
        let task = Task { @MainActor in
            busy = true
            defer { busy = false; refreshTask = nil }
            while needsRefresh {
                needsRefresh = false
                await read()
            }
        }
        refreshTask = task
        await task.value
    }

    private func read() async {
        let now = Date()
        var config = BodyStressConfig()
        let calendar = StressTimeline.watchCalendar
        config.timeZoneID = calendar.timeZone.identifier
        let queryDays = StressTimeline.historyDays + config.historyDays + 1
        guard let start = calendar.date(byAdding: .day, value: -queryDays, to: calendar.startOfDay(for: now)) else { return }
        do {
            let inputs = try await source.inputs(from: start, to: now)
            let result = await Task.detached(priority: .utility) {
                StressTimeline(BodyStressEngine.compute(inputs, config), calendar: calendar)
            }.value
            timeline = result
            lastTimeline = result
            newestHRV = inputs.rmssd.map { $0[1] }.max().map { Date(timeIntervalSince1970: $0) }
            lastChecked = now
            readFailed = false
            if shareWidget { publishWidget(result.widgetSnapshot(at: now)) }
        } catch {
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
        } else if let lastTimeline, let lastChecked, !readFailed,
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
