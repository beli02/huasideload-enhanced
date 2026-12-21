import Foundation
import HealthKit

// Writes the watch's measurements into Apple Health. Needs the HealthKit entitlement at signing
// time and the user's authorisation; when either is missing, calls fail with a named error that
// the Health tab surfaces — nothing silently does nothing.
//
// Dedupe: before writing, each type's existing sample start dates inside the window are queried
// and overlapping items skipped — re-syncs and reinstalls never double-write, and no markers need
// to survive app deletion.
struct HealthKitUnavailable: LocalizedError {
    let errorDescription: String?
    init() {
        errorDescription = L("Apple Health is not available on this device",
                             "Apple Health bu cihazda kullanılamıyor")
    }
}

@MainActor
final class HealthKitWriter {
    static let shared = HealthKitWriter()

    // Constructed lazily and only AFTER the entitlement check: building or touching HKHealthStore
    // without the HealthKit entitlement aborts the app with an uncatchable exception. The
    // `featureAvailable` gate short-circuits before this is ever created.
    private lazy var store = HKHealthStore()

    /// HealthKit usable end to end: the app is signed with the entitlement AND HealthKit is on
    /// for the device. The entitlement is checked FIRST — `isHealthDataAvailable()` alone returns
    /// true on any iPhone and would walk straight into the crash.
    static var featureAvailable: Bool { HealthKitEntitlements.running && HKHealthStore.isHealthDataAvailable() }

    var available: Bool { Self.featureAvailable }

    private var quantityTypes: Set<HKQuantityType> {
        Set([HealthKitMapper.typeSteps, HealthKitMapper.typeEnergy, HealthKitMapper.typeDistance,
             HealthKitMapper.typeHeartRate, HealthKitMapper.typeRestingHeartRate,
             HealthKitMapper.typeOxygenSaturation]
            .compactMap { HKQuantityType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: $0)) })
    }

    func requestAuthorization() async throws {
        guard available else { throw HealthKitUnavailable() }
        try await store.requestAuthorization(toShare: quantityTypes, read: [])
    }

    /// Writes items, skipping samples that already exist (same type and start date). Returns how
    /// many were saved; per-type failures are collected instead of aborting the rest.
    func write(_ items: [HealthKitMapper.Item]) async throws -> (saved: Int, failures: [String]) {
        guard available else { throw HealthKitUnavailable() }
        try await requestAuthorization()
        var saved = 0
        var failures: [String] = []
        for (identifier, group) in Dictionary(grouping: items, by: \.typeIdentifier) {
            guard let type = HKQuantityType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)) else { continue }
            let samples = group.compactMap { item -> HKQuantitySample? in
                guard let unit = Self.unit(item.unit) else { return nil }
                return HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: item.value),
                                        start: item.start, end: item.end)
            }
            let existing = try await Self.existingStartDates(type: type, dates: samples.map(\.startDate), store: store)
            let fresh = samples.filter { !existing.contains($0.startDate) }
            guard !fresh.isEmpty else { continue }
            do {
                try await store.save(fresh)
                saved += fresh.count
            } catch {
                failures.append("\(identifier): \(error.localizedDescription)")
            }
        }
        return (saved, failures)
    }

    // Start dates of existing samples of this type at exactly the given times.
    private static func existingStartDates(type: HKQuantityType, dates: [Date], store: HKHealthStore) async throws -> Set<Date> {
        guard let first = dates.min(), let last = dates.max() else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: first, end: last, options: [.strictStartDate])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                      sortDescriptors: nil) { _, results, error in
                if let error { continuation.resume(throwing: error); return }
                let starts = Set((results as? [HKQuantitySample])?.map(\.startDate) ?? [])
                continuation.resume(returning: starts)
            }
            store.execute(query)
        }
    }

    // HKUnit for the mapper's unit strings — kept as explicit, compile-checked cases instead of
    // HKUnit(from:), so a typo can never crash at runtime.
    static func unit(_ name: String) -> HKUnit? {
        switch name {
        case "count": return .count()
        case "kcal": return .kilocalorie()
        case "m": return .meter()
        case "count/min": return .count().unitDivided(by: .minute())
        case "%": return .percent()
        default: return nil
        }
    }
}
