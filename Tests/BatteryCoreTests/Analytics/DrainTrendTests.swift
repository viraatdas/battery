import Foundation
import XCTest
@testable import BatteryCore

final class DrainTrendTests: XCTestCase {

    private let now = Fixtures.anchor
    private let capacity = 8_000.0

    /// One reading, with raw mAh derived from `charge` and an OS percentage
    /// that is whatever the caller says — deliberately allowed to disagree.
    private func sample(
        at offset: TimeInterval,
        charge: Double,
        percent: Double? = nil,
        onPower: Bool = false,
        raw: Bool = true
    ) -> BatterySample {
        BatterySample(
            timestampMs: Int64((now.addingTimeInterval(offset).timeIntervalSince1970 * 1000).rounded()),
            percent: percent ?? charge.rounded(),
            isCharging: onPower,
            externalPower: onPower,
            wattsDrawn: onPower ? 20 : -10,
            voltageMv: 12_000,
            amperageMa: onPower ? 1_500 : -800,
            cycleCount: 100,
            maxCapacityPct: 95,
            rawCurrentMah: raw ? charge / 100 * capacity : nil,
            rawMaxMah: raw ? capacity : nil
        )
    }

    /// Readings every 30 s from `from` to `to` (offsets from `now`), falling
    /// at `rate(offset)` %/hr from `startCharge`.
    private func discharge(
        from: TimeInterval,
        to: TimeInterval = 0,
        startCharge: Double,
        rate: (TimeInterval) -> Double,
        raw: Bool = true
    ) -> [BatterySample] {
        var samples: [BatterySample] = []
        var charge = startCharge
        var offset = from
        while offset <= to {
            samples.append(sample(at: offset, charge: charge, raw: raw))
            charge -= rate(offset) * 30 / 3600
            offset += 30
        }
        return samples
    }

    func testSteadyDrainGivesDropAndSlope() throws {
        let samples = discharge(from: -3600, startCharge: 80, rate: { _ in 14 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))

        XCTAssertTrue(trend.isOnBattery)
        let drop = try XCTUnwrap(trend.drop)
        XCTAssertEqual(drop.percent, 7, accuracy: 0.05)
        XCTAssertTrue(drop.coversWholeWindow)
        XCTAssertEqual(try XCTUnwrap(trend.fit).pctPerHour, 14, accuracy: 0.01)
        XCTAssertEqual(trend.pace, .heavy)
        XCTAssertEqual(trend.direction, .steady)
    }

    func testRateSeriesIsTheDerivative() throws {
        let samples = discharge(from: -3600, startCharge: 80, rate: { _ in 9 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))
        XCTAssertFalse(trend.rate.isEmpty)
        for point in trend.rate {
            XCTAssertEqual(point.pctPerHour, 9, accuracy: 0.01)
        }
    }

    func testUnpluggedPartwayOnlyMeasuresSinceUnplugging() throws {
        var samples = (0...40).map { sample(at: -1800 - Double($0) * 30, charge: 90, onPower: true) }
        samples += discharge(from: -600, startCharge: 90, rate: { _ in 18 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))

        let drop = try XCTUnwrap(trend.drop)
        XCTAssertFalse(drop.coversWholeWindow)
        XCTAssertEqual(drop.seconds, 600, accuracy: 1)
        XCTAssertEqual(drop.percent, 3, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(trend.fit).pctPerHour, 18, accuracy: 0.01)
    }

    func testOnPowerHasNoDropOrSlope() throws {
        var samples = discharge(from: -3600, to: -300, startCharge: 70, rate: { _ in 10 })
        samples += (0...9).map { sample(at: -Double($0) * 30, charge: 62, onPower: true) }
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))

        XCTAssertFalse(trend.isOnBattery)
        XCTAssertNil(trend.drop)
        XCTAssertNil(trend.fit)
        XCTAssertNil(trend.pace)
        // History still charts.
        XCTAssertFalse(trend.rate.isEmpty)
    }

    func testJustUnpluggedIsTooShortToSay() throws {
        var samples = (0...20).map { sample(at: -60 - Double($0) * 30, charge: 90, onPower: true) }
        samples.append(sample(at: -30, charge: 90))
        samples.append(sample(at: 0, charge: 89.9))
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))
        XCTAssertTrue(trend.isOnBattery)
        XCTAssertNil(trend.drop)
        XCTAssertNil(trend.fit)
    }

    func testWanderingOSPercentIsIgnoredWhenRawMahExists() throws {
        // The OS number bounces 86/88 while the raw counter falls steadily.
        var samples = discharge(from: -1800, startCharge: 86, rate: { _ in 8 })
        for index in samples.indices { samples[index].percent = index % 4 < 2 ? 86 : 88 }
        samples[samples.count - 1].percent = 86
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))

        XCTAssertEqual(try XCTUnwrap(trend.drop).percent, 4, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(trend.fit).pctPerHour, 8, accuracy: 0.01)
        // Level agrees with the header, shape comes from mAh.
        XCTAssertEqual(try XCTUnwrap(trend.charge.last).charge, 86, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(trend.charge.first).charge, 90, accuracy: 0.05)
    }

    func testFallsBackToOSPercentWithoutRawMah() throws {
        let samples = discharge(from: -3600, startCharge: 80, rate: { _ in 12 }, raw: false)
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))
        // Integer percent: close to, but not exactly, the true slope.
        XCTAssertEqual(try XCTUnwrap(trend.fit).pctPerHour, 12, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(trend.drop).percent, 6, accuracy: 1)
    }

    func testSpeedingUp() throws {
        let samples = discharge(from: -3600, startCharge: 80, rate: { $0 < -600 ? 6 : 30 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))
        XCTAssertEqual(trend.direction, .speedingUp)
        XCTAssertEqual(try XCTUnwrap(trend.shortFit).pctPerHour, 30, accuracy: 0.5)
    }

    func testEasingOff() throws {
        let samples = discharge(from: -3600, startCharge: 80, rate: { $0 < -600 ? 30 : 5 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))
        XCTAssertEqual(trend.direction, .easingOff)
    }

    func testSleepCountsTowardDropButNotTowardSlope() throws {
        // Awake, then a 15-minute sleep that cost 2 points, then awake again.
        var samples = discharge(from: -1800, to: -1200, startCharge: 80, rate: { _ in 10 })
        let afterSleep = 80 - 10.0 * 600 / 3600 - 2
        samples += discharge(from: -300, startCharge: afterSleep, rate: { _ in 10 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now))

        let drop = try XCTUnwrap(trend.drop)
        XCTAssertEqual(drop.percent, 10.0 * 600 / 3600 + 2 + 10.0 * 300 / 3600, accuracy: 0.1)
        let fit = try XCTUnwrap(trend.fit)
        XCTAssertEqual(fit.start, now.addingTimeInterval(-300))
        XCTAssertEqual(fit.pctPerHour, 10, accuracy: 0.01)
        XCTAssertEqual(Set(trend.charge.map(\.segment)).count, 2)
    }

    func testTimesUsual() throws {
        let samples = discharge(from: -3600, startCharge: 80, rate: { _ in 15 })
        let trend = try XCTUnwrap(DrainTrend.make(samples: samples, now: now, usualPctPerHour: 5))
        XCTAssertEqual(try XCTUnwrap(trend.timesUsual), 3, accuracy: 0.01)
    }

    func testPaceCutoffs() {
        XCTAssertEqual(DrainTrend.Pace(pctPerHour: 0), .light)
        XCTAssertEqual(DrainTrend.Pace(pctPerHour: 5.9), .light)
        XCTAssertEqual(DrainTrend.Pace(pctPerHour: 6), .moderate)
        XCTAssertEqual(DrainTrend.Pace(pctPerHour: 12), .heavy)
        XCTAssertEqual(DrainTrend.Pace(pctPerHour: 20), .extreme)
    }

    func testNoRecentReadingsIsNil() {
        let samples = [sample(at: -3 * 3600, charge: 50)]
        XCTAssertNil(DrainTrend.make(samples: samples, now: now))
    }

    func testUsualRateNeedsAnHourOfDischarge() {
        let short = discharge(from: -1800, startCharge: 80, rate: { _ in 10 })
        XCTAssertNil(DrainTrend.usualPctPerHour(samples: short, now: now))

        let long = discharge(from: -4 * 3600, startCharge: 90, rate: { _ in 10 })
        XCTAssertEqual(try XCTUnwrap(DrainTrend.usualPctPerHour(samples: long, now: now)), 10, accuracy: 0.5)
    }
}
