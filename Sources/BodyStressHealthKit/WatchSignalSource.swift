// HealthKit adapter for the Body Stress engine (watchOS / iOS).
//
// Reads only what Apple Watch already records — no workout session, no extra sensor
// time, no ratings. Recovery HRV (RMSSD) needs Apple Watch Series 12 / Ultra 4 and the
// watchOS 27 SDK. Background delivery also needs the
// com.apple.developer.healthkit.background-delivery entitlement; on watchOS most types
// deliver at most hourly, so the timeline is retrospective by design.

#if os(watchOS) || os(iOS)
import BodyStressCore
import Foundation
import HealthKit

@available(iOS 27.0, watchOS 27.0, *)
public final class WatchSignalSource: Sendable {
    public let store = HKHealthStore()

    static let rmssd = HKQuantityType(.heartRateVariabilityRMSSD)
    static let heartRate = HKQuantityType(.heartRate)
    static let effort = HKQuantityType(.physicalEffort)
    static let sleep = HKCategoryType(.sleepAnalysis)
    static let ms = HKUnit.secondUnit(with: .milli)
    static let bpm = HKUnit.count().unitDivided(by: .minute())
    /// Physical effort is stored in METs: kcal / (kg · hr).
    static let mets = HKUnit.kilocalorie().unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .hour()))

    private static var sampleTypes: [HKSampleType] {
        [rmssd, heartRate, effort, sleep, HKObjectType.workoutType()]
    }
    public static var readTypes: Set<HKObjectType> { Set(sampleTypes) }

    public init() {}

    public func requestAuthorization() async throws {
        try await store.requestAuthorization(toShare: [], read: Self.readTypes)
    }

    /// Heart signals must come from Apple Watch hardware; other sources are skipped.
    static func fromWatch(_ s: HKSample) -> Bool {
        s.device?.model == "Watch" || (s.sourceRevision.productType?.hasPrefix("Watch") ?? false)
    }

    /// Everything the engine needs for [from, to). Pass at least 22 days of history.
    public func inputs(from: Date, to: Date) async throws -> EngineInputs {
        let range = HKQuery.predicateForSamples(withStart: from, end: to)
        func quantities(_ t: HKQuantityType) async throws -> [HKQuantitySample] {
            try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: t, predicate: range)],
                                              sortDescriptors: [SortDescriptor(\HKQuantitySample.startDate)])
                .result(for: store)
        }
        let rm = try await quantities(Self.rmssd)
        let hr = try await quantities(Self.heartRate)
        let ef = try await quantities(Self.effort)
        let sl = try await HKSampleQueryDescriptor(
            predicates: [HKSamplePredicate<HKCategorySample>.categorySample(type: Self.sleep, predicate: range)],
            sortDescriptors: [SortDescriptor(\HKCategorySample.startDate)]).result(for: store)
        let wo = try await HKSampleQueryDescriptor(
            predicates: [HKSamplePredicate<HKWorkout>.workout(range)],
            sortDescriptors: [SortDescriptor(\HKWorkout.startDate)]).result(for: store)
        let t = { (d: Date) in d.timeIntervalSince1970 }
        return EngineInputs(
            rmssd: rm.filter(Self.fromWatch).map { [t($0.startDate), t($0.endDate), $0.quantity.doubleValue(for: Self.ms)] },
            hr: hr.filter(Self.fromWatch).map {
                let motion = ($0.metadata?[HKMetadataKeyHeartRateMotionContext] as? NSNumber)?.doubleValue ?? 0
                return [t($0.startDate), $0.quantity.doubleValue(for: Self.bpm), motion]
            },
            effort: ef.map { [t($0.startDate), t($0.endDate), $0.quantity.doubleValue(for: Self.mets)] },
            sleep: sl.filter { sample in
                guard let category = HKCategoryValueSleepAnalysis(rawValue: sample.value) else { return false }
                switch category {
                case .asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM: return true
                default: return false  // Awake and in-bed alone are not recorded sleep.
                }
            }.map { [t($0.startDate), t($0.endDate)] },
            workouts: wo.map { [t($0.startDate), t($0.endDate)] })
    }

    /// Recompute when any dependent input changes, including updates/deletions.
    public func observeChanges(_ onChange: @escaping @Sendable () async -> Void) -> [HKObserverQuery] {
        Self.sampleTypes.map { type in
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in
                guard error == nil else { completion(); return }
                let done = UncheckedCompletion(completion)
                Task {
                    defer { done.call() }
                    await onChange()
                }
            }
            store.execute(query)
            return query
        }
    }

    public func enableReadingDelivery() async -> Bool {
        var allEnabled = true
        for type in Self.sampleTypes {
            do { try await store.enableBackgroundDelivery(for: type, frequency: .hourly) }
            catch { allEnabled = false }  // One unsupported type should not prevent the rest.
        }
        return allEnabled
    }
}

/// HealthKit's observer completion must be called exactly once, after the work finishes.
private final class UncheckedCompletion: @unchecked Sendable {
    private let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    func call() { body() }
}
#endif
