import BatteryCore
import IOKit.ps
import XCTest
@testable import BatteryScopeApp

final class LivePowerTests: XCTestCase {

    private func description(type: String = kIOPSInternalBatteryType, ac: Bool, charging: Bool) -> [String: Any] {
        [
            kIOPSTypeKey: type, kIOPSCurrentCapacityKey: 62, kIOPSMaxCapacityKey: 100,
            kIOPSIsChargingKey: charging,
            kIOPSPowerSourceStateKey: ac ? kIOPSACPowerValue : kIOPSBatteryPowerValue,
        ]
    }

    func testReadsTheInternalBatteryOnly() {
        XCTAssertEqual(
            LivePower(description: description(ac: true, charging: true)),
            LivePower(percent: 62, isCharging: true, externalPower: true)
        )
        XCTAssertNil(LivePower(description: description(type: kIOPSUPSType, ac: true, charging: false)))
        XCTAssertNil(LivePower(description: [:]))
    }

    func testPluggingInShowsBeforeTheSamplerNotices() {
        let sample = Fixtures.batterySample(percent: 60, wattsDrawn: -18)
        let live = LivePower(percent: 61, isCharging: true, externalPower: true)
        let summary = MenuBarSummary(sample: live.applied(to: sample))
        XCTAssertEqual(summary.text, "61%")
        XCTAssertEqual(summary.symbol, "battery.100.bolt")
    }

    func testUnpluggingDoesNotShowChargingWattsAsDrain() {
        let sample = Fixtures.batterySample(percent: 80, isCharging: true, externalPower: true, wattsDrawn: 60)
        let live = LivePower(percent: 80, isCharging: false, externalPower: false)
        XCTAssertEqual(MenuBarSummary(sample: live.applied(to: sample)).text, "80%")
    }

    func testShowsTheChargeBeforeAnySampleExists() {
        let live = LivePower(percent: 47, isCharging: false, externalPower: false)
        XCTAssertEqual(MenuBarSummary(sample: live.applied(to: nil)).text, "47%")
    }
}
