import XCTest
@testable import HuaSideloadParsing

final class HealthKitMapperTests: XCTestCase {
    func testMappingUnitsAndValues() {
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let sample = HealthData.Sample(time: time, steps: 42, calories: 3, distance: 80,
                                       heartRate: 72, spo2: 97, restingHeartRate: 55)
        let items = HealthKitMapper.items(from: [sample])
        func find(_ type: String) -> HealthKitMapper.Item? { items.first { $0.typeIdentifier == type } }

        XCTAssertEqual(find(HealthKitMapper.typeSteps)?.value, 42)
        XCTAssertEqual(find(HealthKitMapper.typeSteps)?.unit, "count")
        XCTAssertEqual(find(HealthKitMapper.typeEnergy)?.value, 3)
        XCTAssertEqual(find(HealthKitMapper.typeEnergy)?.unit, "kcal")
        XCTAssertEqual(find(HealthKitMapper.typeDistance)?.value, 80)
        XCTAssertEqual(find(HealthKitMapper.typeDistance)?.unit, "m")
        XCTAssertEqual(find(HealthKitMapper.typeHeartRate)?.value, 72)
        XCTAssertEqual(find(HealthKitMapper.typeHeartRate)?.unit, "count/min")
        XCTAssertEqual(find(HealthKitMapper.typeRestingHeartRate)?.value, 55)
        XCTAssertEqual(find(HealthKitMapper.typeRestingHeartRate)?.unit, "count/min")
        XCTAssertEqual(find(HealthKitMapper.typeOxygenSaturation)?.value ?? 0, 0.97, accuracy: 0.0001)
        XCTAssertEqual(find(HealthKitMapper.typeOxygenSaturation)?.unit, "%")
        for item in items {
            XCTAssertEqual(item.start, time)
            XCTAssertEqual(item.end.timeIntervalSince(time), 60, accuracy: 0.001, "one minute of measurement")
        }
        XCTAssertEqual(items.count, 6)
    }

    func testZeroAndImpossibleValuesSkipped() {
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        // Zeros are "watch off the wrist" noise, not data; values outside sanity bounds are skipped too.
        let sample = HealthData.Sample(time: time, steps: 0, calories: 0, distance: 0,
                                       heartRate: 300, spo2: 0, restingHeartRate: 0)
        XCTAssertTrue(HealthKitMapper.items(from: [sample]).isEmpty)
    }

    func testOptionalFieldsMissing() {
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let sample = HealthData.Sample(time: time, steps: nil, calories: nil, distance: nil,
                                       heartRate: 70, spo2: nil, restingHeartRate: nil)
        let items = HealthKitMapper.items(from: [sample])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].typeIdentifier, HealthKitMapper.typeHeartRate)
    }

    func testSeriesAcrossMinutes() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let samples = (0..<5).map { offset -> HealthData.Sample in
            HealthData.Sample(time: start.addingTimeInterval(Double(offset) * 60), steps: offset + 1,
                              calories: nil, distance: nil, heartRate: nil, spo2: nil, restingHeartRate: nil)
        }
        let items = HealthKitMapper.items(from: samples)
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(items.map(\.start), samples.map(\.time), "minute-aligned, ordered")
        // The per-minute series sums to the day's steps — that is why the day totals are never written.
        XCTAssertEqual(items.reduce(0) { $0 + Int($1.value) }, 15)
    }
}
