import Foundation

// Pure mapping from the watch's HealthData (0x07) per-minute samples into Apple Health write
// items. No HealthKit import here, so the unit-test target verifies types, units and values
// directly (see HealthKitMapperTests). Steps, energy and distance are per-minute deltas — the
// minute series sums to the day's totals, and the day-totals command is deliberately NOT written
// to avoid double counting. Heart rate, resting heart rate and SpO2 are instantaneous samples.
//
// Dedupe is the writer's job (it queries existing samples by start date); this file is stateless.

enum HealthKitMapper {
    struct Item: Equatable {
        let typeIdentifier: String   // HKQuantityTypeIdentifier raw value
        let value: Double
        let unit: String             // HKUnit string (see HealthKitWriter.unit)
        let start: Date
        let end: Date
    }

    static let typeSteps = "stepCount"
    static let typeEnergy = "activeEnergyBurned"
    static let typeDistance = "distanceWalkingRunning"
    static let typeHeartRate = "heartRate"
    static let typeRestingHeartRate = "restingHeartRate"
    static let typeOxygenSaturation = "oxygenSaturation"

    /// The watch's samples are minute-aligned.
    static let minute: TimeInterval = 60

    static func items(from samples: [HealthData.Sample]) -> [Item] {
        var out: [Item] = []
        for sample in samples {
            let end = sample.time.addingTimeInterval(minute)
            if let steps = sample.steps, steps > 0 {
                out.append(Item(typeIdentifier: typeSteps, value: Double(steps), unit: "count",
                                start: sample.time, end: end))
            }
            if let calories = sample.calories, calories > 0 {
                out.append(Item(typeIdentifier: typeEnergy, value: Double(calories), unit: "kcal",
                                start: sample.time, end: end))
            }
            if let distance = sample.distance, distance > 0 {
                out.append(Item(typeIdentifier: typeDistance, value: Double(distance), unit: "m",
                                start: sample.time, end: end))
            }
            if let heartRate = sample.heartRate, heartRate > 0, heartRate < 250 {
                out.append(Item(typeIdentifier: typeHeartRate, value: Double(heartRate), unit: "count/min",
                                start: sample.time, end: end))
            }
            if let resting = sample.restingHeartRate, resting > 0, resting < 250 {
                out.append(Item(typeIdentifier: typeRestingHeartRate, value: Double(resting), unit: "count/min",
                                start: sample.time, end: end))
            }
            if let spo2 = sample.spo2, spo2 > 0, spo2 <= 100 {
                // Apple Health stores SpO2 as a fraction of 1 (HKUnit.percent()).
                out.append(Item(typeIdentifier: typeOxygenSaturation, value: Double(spo2) / 100.0, unit: "%",
                                start: sample.time, end: end))
            }
        }
        return out
    }
}
