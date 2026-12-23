import XCTest
@testable import BatteryCore

final class StoreMaintenanceTests: XCTestCase {

    private var path = ""

    override func setUp() {
        path = NSTemporaryDirectory() + "maintenance-\(UUID().uuidString).db"
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func size() -> Int {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
    }

    func testCompactingReturnsFreedSpaceAndKeepsRows() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        let now = Date()
        for tick in 0..<200 {
            // All but the last few are past retention, so pruning empties most
            // of the file.
            let at = tick < 195 ? now.addingTimeInterval(-40 * 86_400 + Double(tick)) : now.addingTimeInterval(Double(tick))
            try store.insert(processSamples: (0..<100).map { pid in
                ProcessSample(
                    timestampMs: Int64(at.timeIntervalSince1970 * 1000), pid: Int32(pid),
                    name: "process-\(pid)", energyImpact: 1, cpuMsPerS: 1, category: .other
                )
            })
        }
        XCTAssertFalse(try store.compactIfWorthwhile(minimumFreeBytes: 1024), "nothing is free yet")

        try store.prune(olderThanDays: 30, now: now)
        XCTAssertFalse(try store.compactIfWorthwhile(), "too little to be worth holding the lock for")

        XCTAssertTrue(try store.compactIfWorthwhile(minimumFreeBytes: 1024))
        XCTAssertLessThan(size(), 200_000)
        let kept = try store.processSamples(from: now.addingTimeInterval(-60), to: now.addingTimeInterval(600))
        XCTAssertEqual(kept.count, 500)
    }

    func testThinnedHistoryAndTodayCountEqually() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        // "Old" ran all of the first day, "New" all of the second.
        for tick in 0..<5760 {
            let at = now.addingTimeInterval(-2 * 86_400 + Double(tick) * 30)
            try store.insert(processSamples: [ProcessSample(
                timestampMs: Int64(at.timeIntervalSince1970 * 1000), pid: 5,
                name: tick < 2880 ? "Old" : "New", energyImpact: 10, cpuMsPerS: 1, category: .other
            )])
        }
        while try store.thinProcessSamples(before: now.addingTimeInterval(-86_400)) {}

        let from = now.addingTimeInterval(-2 * 86_400)
        XCTAssertLessThan(try store.processSamples(from: from, to: now).count, 3200, "the first day is thinned")
        let totals = try store.processTotals(from: from, to: now)
        let old = totals.first { $0.name == "Old" }?.energyImpact ?? 0
        let new = totals.first { $0.name == "New" }?.energyImpact ?? 0
        XCTAssertEqual(old / new, 1, accuracy: 0.02)
    }

    func testHelpersAndShortLivedProcessesAreNamedForPeople() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        func row(_ pid: Int32, _ name: String, _ category: ProcessCategory, ppid: Int32?) -> ProcessSample {
            ProcessSample(
                timestampMs: 1_700_000_000_000, pid: pid, name: name, energyImpact: 10,
                cpuMsPerS: 1, category: category, ppid: ppid
            )
        }
        try store.insert(processSamples: [
            row(50, "Dia", .browser, ppid: 1),
            row(51, "Browser Helper (Aperitif Renderer)", .other, ppid: 50),
            row(-1, "DEAD_TASKS", .other, ppid: nil),
        ])
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let usage = Attribution.processUsage(
            totals: try store.processTotals(from: at, to: at), dischargeWh: 0, percentDrained: 0
        )
        XCTAssertEqual(usage.map(\.name), ["Dia", "Short-lived processes"])
        XCTAssertEqual(usage.map(\.category), [.browser, .background])
        XCTAssertEqual(usage.first?.energyImpact, 20)
    }

    func testEnergyEligibleTicksIgnoreFullChargeOnPower() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        XCTAssertNil(try store.newestProcessSampleDate())

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func battery(_ tick: Int, percent: Double, charging: Bool, power: Bool) throws {
            try store.insert(batterySample: BatterySample(
                timestampMs: Int64(start.timeIntervalSince1970 * 1000) + Int64(tick) * 30_000,
                percent: percent, isCharging: charging, externalPower: power, wattsDrawn: 0,
                voltageMv: 12_000, amperageMa: 0, cycleCount: 1, maxCapacityPct: 100
            ))
        }
        try battery(0, percent: 50, charging: false, power: false)  // at `start`: excluded
        try battery(1, percent: 50, charging: false, power: false)
        try battery(2, percent: 90, charging: true, power: true)
        try battery(3, percent: 100, charging: false, power: true)  // skipped on purpose
        XCTAssertEqual(try store.energyEligibleTicks(since: start), 2)

        try store.insert(processSamples: [ProcessSample(
            timestampMs: 1_700_000_000_000, pid: 1, name: "x", energyImpact: 1, cpuMsPerS: 1, category: .other
        )])
        XCTAssertEqual(try store.newestProcessSampleDate(), start)
        XCTAssertEqual(
            try store.energyCoverage(from: start.addingTimeInterval(-1), to: start.addingTimeInterval(600)) ?? 0,
            1, accuracy: 0.001, "both eligible ticks share a five-minute stretch with energy"
        )
        XCTAssertNil(try store.energyCoverage(from: start.addingTimeInterval(900), to: start.addingTimeInterval(999)))
    }
}
