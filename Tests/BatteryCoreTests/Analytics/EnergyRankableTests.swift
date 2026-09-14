import XCTest
@testable import BatteryCore

/// Which rows the headline list ranks: measured energy when it covers the
/// span, CPU otherwise.
final class EnergyRankableTests: XCTestCase {

    private func sample(
        _ tick: Int64, pid: Int32, _ name: String, energy: Double, cpu: Double = 100,
        ppid: Int32 = 1, directory: String? = nil
    ) -> ProcessSample {
        var sample = ProcessSample(
            timestampMs: tick * 30_000, pid: pid, name: name, energyImpact: energy,
            cpuMsPerS: cpu, category: .other, ppid: ppid
        )
        sample.workingDirectory = directory
        return sample
    }

    func testMeasuredEnergyWinsAndKeepsTheTabsFolder() {
        let tracked = (0..<4).flatMap { tick in [
            sample(tick, pid: 10, "ghostty", energy: 0),
            sample(tick, pid: 11, "login", energy: 0, ppid: 10, directory: "/Users/me/code/battery"),
            sample(tick, pid: 12, "claude", energy: 0, cpu: 50, ppid: 11),
            sample(tick, pid: 20, "Busy", energy: 0, cpu: 900),
        ] }
        let energy = (0..<4).flatMap { tick in [
            sample(tick, pid: 10, "ghostty", energy: 1),
            sample(tick, pid: 11, "login", energy: 0, ppid: 10),
            sample(tick, pid: 12, "claude", energy: 300, ppid: 11),
            sample(tick, pid: 20, "Busy", energy: 40),
        ] }

        let ranking = EnergyRanking.rank(
            samples: EnergyRanking.rankable(tracked: tracked, energy: energy)
        )
        XCTAssertEqual(ranking.basis, .energy)
        XCTAssertEqual(ranking.rows.first?.label, "battery")
        XCTAssertEqual(ranking.rows.first?.detail, "claude")
    }

    func testFallsBackToCPUWithoutEnoughEnergy() {
        let tracked = (0..<10).map { sample($0, pid: 20, "Busy", energy: 0) }
        XCTAssertEqual(EnergyRanking.rankable(tracked: tracked, energy: []), tracked)
        let sliver = [sample(0, pid: 20, "Busy", energy: 40)]
        XCTAssertEqual(
            EnergyRanking.rankable(tracked: tracked, energy: sliver), tracked,
            "one tick of energy does not speak for ten"
        )
    }

    func testAWeekIsChartedByTheHour() {
        let now = Date()
        XCTAssertEqual(ActivityTimeline.sliceSeconds(for: .last24Hours(ending: now)), 300)
        XCTAssertEqual(ActivityTimeline.sliceSeconds(for: .last7Days(ending: now)), 3600)
    }

    func testInsightTimesNameTheDayWhenItWasNotToday() {
        let utc = TimeZone(identifier: "UTC")!
        // Tuesday 2023-11-14 22:13:20 UTC.
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let week = TimeWindow.last7Days(ending: end)
        XCTAssertEqual(InsightFormat.moment(end, in: week, timeZone: utc), "10:13 PM")
        XCTAssertEqual(
            InsightFormat.moment(end.addingTimeInterval(-86_400), in: week, timeZone: utc),
            "10:13 PM on Monday"
        )
    }
}
