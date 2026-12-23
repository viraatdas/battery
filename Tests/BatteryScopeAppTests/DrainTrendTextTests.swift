import BatteryCore
import XCTest
@testable import BatteryScopeApp

final class DrainTrendTextTests: XCTestCase {

    /// Readings every 30 s, on battery from `unpluggedAt` (seconds before the
    /// anchor) and on power before it, falling at `rate(offset)` %/hr.
    private func trend(
        unpluggedAt: TimeInterval = 3600,
        rate: (TimeInterval) -> Double = { _ in 12 },
        usual: Double? = nil
    ) -> DrainTrend? {
        let capacity = 8_000.0
        var charge = 80.0
        var samples: [BatterySample] = []
        for offset in stride(from: -3600.0, through: 0, by: 30) {
            let onPower = offset < -unpluggedAt
            samples.append(BatterySample(
                timestampMs: Int64((Fixtures.anchor.addingTimeInterval(offset).timeIntervalSince1970 * 1000).rounded()),
                percent: charge.rounded(),
                isCharging: onPower,
                externalPower: onPower,
                wattsDrawn: onPower ? 20 : -10,
                voltageMv: 12_000,
                amperageMa: -800,
                cycleCount: 100,
                maxCapacityPct: 95,
                rawCurrentMah: charge / 100 * capacity,
                rawMaxMah: capacity
            ))
            if !onPower { charge -= rate(offset) * 30 / 3600 }
        }
        return DrainTrend.make(samples: samples, now: Fixtures.anchor, usualPctPerHour: usual)
    }

    // MARK: - Menu bar

    func testMenuBarShowsThirtyMinuteDrop() throws {
        let trend = try XCTUnwrap(trend())
        let summary = MenuBarSummary(sample: Fixtures.batterySample(percent: 74), trend: trend)
        XCTAssertEqual(summary.text, "74% ↓6.0%")
        XCTAssertEqual(summary.accessibility, "On battery, 74%, down 6.0% in the last 30m")
    }

    func testMenuBarShowsSpanSinceUnplugging() throws {
        let trend = try XCTUnwrap(trend(unpluggedAt: 480))
        let summary = MenuBarSummary(sample: Fixtures.batterySample(), trend: trend)
        XCTAssertEqual(summary.text, "50% ↓1.6%/8m")
    }

    func testMenuBarIgnoresTrendWhileCharging() throws {
        let trend = try XCTUnwrap(trend())
        let summary = MenuBarSummary(sample: Fixtures.batterySample(percent: 61.4, isCharging: true), trend: trend)
        XCTAssertEqual(summary.text, "61%")
    }

    func testMenuBarFallsBackToWattsWithoutADrop() throws {
        let trend = try XCTUnwrap(trend(unpluggedAt: 30))
        XCTAssertNil(trend.drop)
        let summary = MenuBarSummary(sample: Fixtures.batterySample(wattsDrawn: -12.34), trend: trend)
        XCTAssertEqual(summary.text, "50% 12.3W")
    }

    // MARK: - Verdict

    func testVerdictAgainstUsual() throws {
        let trend = try XCTUnwrap(trend(rate: { _ in 14 }, usual: 5))
        XCTAssertEqual(TrendText.verdict(trend), "Heavy drain, 2.8× your usual 5.0%/hr, holding steady.")
    }

    func testVerdictSpeedingUpWithoutHistory() throws {
        // Pace follows the whole 30-minute fit, which the late spike drags up.
        let trend = try XCTUnwrap(trend(rate: { $0 < -600 ? 6 : 30 }))
        XCTAssertEqual(TrendText.verdict(trend), "Heavy drain, and climbing over the last 10 minutes.")
    }

    func testVerdictAboutUsual() throws {
        let trend = try XCTUnwrap(trend(rate: { _ in 5 }, usual: 5.5))
        XCTAssertEqual(TrendText.verdict(trend), "Light drain, about your usual 5.5%/hr, holding steady.")
    }

    func testVerdictWithoutASlope() throws {
        let trend = try XCTUnwrap(trend(unpluggedAt: 90))
        XCTAssertEqual(TrendText.verdict(trend), "Not enough time on battery yet to fit a slope — give it a few minutes.")
    }

    // MARK: - Fmt.drop

    func testDropFormatting() {
        XCTAssertEqual(Fmt.drop(0), "0%")
        XCTAssertEqual(Fmt.drop(-1), "0%")
        XCTAssertEqual(Fmt.drop(.nan), "0%")
        XCTAssertEqual(Fmt.drop(2.44), "−2.4%")
        XCTAssertEqual(Fmt.drop(9.96), "−10%")
        XCTAssertEqual(Fmt.drop(12.6), "−13%")
    }
}
