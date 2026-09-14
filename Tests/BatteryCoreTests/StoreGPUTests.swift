import XCTest
@testable import BatteryCore

final class StoreGPUTests: XCTestCase {

    private var path = ""

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "gpu-\(UUID().uuidString).db"
    }

    override func tearDownWithError() throws {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func gpu(_ ms: Int64, app: String, pid: Int32, rate: Double) -> GPUSample {
        GPUSample(timestampMs: ms, pid: pid + 1, name: "\(app) Helper", appPid: pid,
                  appProcess: app, appName: app, appPath: "/Applications/\(app).app", gpuMsPerS: rate)
    }

    func testUsageIsAveragedOverEveryTickAndCarriesTheNewestPid() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        for tick in 0..<4 { try store.insert(tickTotalProcessCores: 1, timestampMs: Int64(tick) * 30_000) }
        // DigUp busy in two ticks of four; Chrome light in all four, restarted at the end.
        try store.insert(gpuSamples: [gpu(0, app: "DigUp", pid: 10, rate: 800), gpu(0, app: "Chrome", pid: 20, rate: 50)])
        try store.insert(gpuSamples: [gpu(30_000, app: "DigUp", pid: 10, rate: 600), gpu(30_000, app: "Chrome", pid: 20, rate: 50)])
        try store.insert(gpuSamples: [gpu(60_000, app: "Chrome", pid: 20, rate: 50)])
        try store.insert(gpuSamples: [gpu(90_000, app: "Chrome", pid: 21, rate: 50)])

        let usage = try store.gpuUsage(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 90))
        XCTAssertEqual(usage.map(\.appName), ["DigUp", "Chrome"])
        XCTAssertEqual(usage[0].meanGPUMsPerS, 350, accuracy: 0.001)
        XCTAssertEqual(usage[0].meanPercent, 35, accuracy: 0.001)
        XCTAssertEqual(usage[0].peakGPUMsPerS, 800)
        XCTAssertEqual(usage[1].meanGPUMsPerS, 50, accuracy: 0.001)
        XCTAssertEqual(usage[1].appPid, 21, "the newest pid is the one to act on")
    }

    func testThinningKeepsOneTickPerBucketAndResumes() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        // Two days of 30-second ticks, three rows each.
        let day: Int64 = 86_400_000
        var rows: [ProcessSample] = []
        for tick in stride(from: Int64(0), to: 2 * day, by: 30_000) {
            for pid: Int32 in 1...3 {
                rows.append(ProcessSample(timestampMs: tick, pid: pid, name: "p\(pid)", energyImpact: 0,
                                          cpuMsPerS: 1, category: .other, ppid: 1, residentBytes: 1))
            }
        }
        try store.insert(trackedSamples: rows)

        let before = Date(timeIntervalSince1970: Double(day) / 1000) // thin only the first day
        var passes = 0
        while try store.thinTrackedSamples(before: before, maxChunkSeconds: 6 * 3600) { passes += 1 }
        XCTAssertEqual(passes, 3, "four six-hour chunks, the last reporting done")

        let firstDay = try store.trackedSamples(from: Date(timeIntervalSince1970: 0),
                                                to: Date(timeIntervalSince1970: Double(day - 1) / 1000))
        XCTAssertEqual(Set(firstDay.map(\.timestampMs)).count, 288, "one tick per five minutes")
        XCTAssertEqual(firstDay.count, 288 * 3, "each kept tick keeps all its rows")

        let secondDay = try store.trackedSamples(from: Date(timeIntervalSince1970: Double(day) / 1000),
                                                 to: Date(timeIntervalSince1970: Double(2 * day) / 1000))
        XCTAssertEqual(Set(secondDay.map(\.timestampMs)).count, 2_880, "recent history is untouched")

        XCTAssertFalse(try store.thinTrackedSamples(before: before), "nothing left to do")
    }

    func testThinnedReadKeepsWholeTicks() throws {
        let store = try SQLiteStore(path: path, mode: .readWrite)
        var rows: [ProcessSample] = []
        for tick in stride(from: Int64(0), to: 3_600_000, by: 30_000) {
            for pid: Int32 in 1...2 {
                rows.append(ProcessSample(timestampMs: tick, pid: pid, name: "p", energyImpact: 0,
                                          cpuMsPerS: 1, category: .other, ppid: 1, residentBytes: 1))
            }
        }
        try store.insert(trackedSamples: rows)
        let thinned = try store.trackedSamples(from: Date(timeIntervalSince1970: 0),
                                               to: Date(timeIntervalSince1970: 3_599), maxTicks: 12)
        let ticks = Set(thinned.map(\.timestampMs))
        XCTAssertLessThanOrEqual(ticks.count, 13)
        XCTAssertGreaterThanOrEqual(ticks.count, 11)
        XCTAssertEqual(thinned.count, ticks.count * 2)
    }
}
