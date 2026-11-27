import BodyStressTimeline
import SwiftUI
import WidgetKit

struct BodyStressEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct BodyStressProvider: TimelineProvider {
    func placeholder(in context: Context) -> BodyStressEntry { BodyStressEntry(date: .now, snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (BodyStressEntry) -> Void) {
        completion(BodyStressEntry(date: .now, snapshot: context.isPreview ? nil : WidgetCache.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BodyStressEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetCache.load()
        let start = StressTimeline(nil, calendar: StressTimeline.watchCalendar).slot(at: now).start
        let expiry = snapshot?.capturedAt.addingTimeInterval(WidgetSnapshot.lifetime)
        var dates = Set([now] + (1...WidgetSnapshot.capacity).map {
            start.addingTimeInterval(Double($0) * StressTimeline.interval)
        })
        if let expiry, expiry > now { dates.insert(expiry) }
        let entries = dates.sorted().map { date in
            BodyStressEntry(date: date, snapshot: expiry.map { date < $0 } == true ? snapshot : nil)
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

@main
struct BodyStressWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetCache.kind, provider: BodyStressProvider()) { entry in
            RecentWidgetCard(snapshot: entry.snapshot, now: entry.date)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Body Stress")
        .description("Recent quiet readings. Open the Watch app to review a time.")
        .supportedFamilies([.accessoryRectangular])
    }
}
