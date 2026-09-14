import BatteryCore
import XCTest

@testable import batteryscoped

final class GPUUsageReaderTests: XCTestCase {

    private typealias Client = GPUUsageReader.Client

    func testParsesTheCreatorString() {
        XCTAssertEqual(GPUUsageReader.parseCreator("pid 403, WindowServer")?.0, 403)
        XCTAssertEqual(GPUUsageReader.parseCreator("pid 403, WindowServer")?.1, "WindowServer")
        XCTAssertEqual(GPUUsageReader.parseCreator("pid 12, Google Chrome Helper (GPU)")?.1, "Google Chrome Helper (GPU)")
        XCTAssertNil(GPUUsageReader.parseCreator("kernel"))
        XCTAssertNil(GPUUsageReader.parseCreator("pid x, nope"))
    }

    /// Chrome's GPU helper is what holds the GPU; the row is Chrome's.
    func testCreditsTheLaunchedAppAndComputesTheRate() throws {
        let table: [Int32: ProcessTableReader.Entry] = [
            100: .init(pid: 100, ppid: 1, name: "Google Chrome"),
            101: .init(pid: 101, ppid: 100, name: "Google Chrome H"),
        ]
        let rows = GPUUsageReader.samples(
            timestampMs: 1_000,
            current: [101: Client(pid: 101, name: "Google Chrome Helper (GPU)", gpuNanoseconds: 9_000_000_000)],
            previous: [101: Client(pid: 101, name: "Google Chrome Helper (GPU)", gpuNanoseconds: 3_000_000_000)],
            elapsedSeconds: 30,
            processTable: table,
            path: { $0 == 100 ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : nil }
        )
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.gpuMsPerS, 200, accuracy: 0.001, "6 s of GPU over 30 s")
        XCTAssertEqual(row.appPid, 100)
        XCTAssertEqual(row.appName, "Google Chrome")
        XCTAssertEqual(row.appProcess, "Google Chrome")
        XCTAssertEqual(row.name, "Google Chrome Helper (GPU)")
    }

    func testSkipsReusedPidsNewClientsAndIdleOnes() {
        let rows = GPUUsageReader.samples(
            timestampMs: 1_000,
            current: [
                1: Client(pid: 1, name: "reused", gpuNanoseconds: 10),
                2: Client(pid: 2, name: "new", gpuNanoseconds: 5_000_000_000),
                3: Client(pid: 3, name: "idle", gpuNanoseconds: 1_000_010_000),
            ],
            previous: [
                1: Client(pid: 1, name: "old", gpuNanoseconds: 9_000_000_000),
                3: Client(pid: 3, name: "idle", gpuNanoseconds: 1_000_000_000),
            ],
            elapsedSeconds: 30,
            processTable: [:],
            path: { _ in nil }
        )
        XCTAssertTrue(rows.isEmpty)
    }

    func testDisplayNameIsTheOutermostBundle() {
        XCTAssertEqual(GPUUsageReader.displayName(
            path: "/Applications/DigUp.app/Contents/Helpers/digup", fallback: "digup"
        ), "DigUp")
        XCTAssertEqual(GPUUsageReader.displayName(path: "/usr/local/bin/ollama", fallback: "x"), "ollama")
        XCTAssertEqual(GPUUsageReader.displayName(path: nil, fallback: "WindowServer"), "WindowServer")
    }

    /// The live reader must never throw or crash, whatever the hardware.
    func testLiveReadIsSafe() {
        let clients = GPUUsageReader.clients()
        for client in clients.values { XCTAssertGreaterThan(client.pid, 0) }
    }
}

final class PowermetricsRepairTests: XCTestCase {

    /// Invalid UTF-8 in one process's name fails the whole document. Every
    /// other process must still come through.
    func testInvalidUTF8InOneNameDoesNotDropTheTick() throws {
        var broken = PowermetricsFixtures.data(PowermetricsFixtures.wellFormed)
        let needle = Data("Google Chrome</string>".utf8)
        let range = try XCTUnwrap(broken.range(of: needle))
        broken.replaceSubrange(range, with: Data("Google".utf8) + Data([0xFF, 0xFE]) + Data("Chrome</string>".utf8))

        XCTAssertNil(
            try? PropertyListSerialization.propertyList(from: broken, options: [], format: nil),
            "the unrepaired document must actually fail, or this tests nothing"
        )
        let samples = try PowermetricsParser.parse(broken, timestampMs: 1)
        XCTAssertEqual(samples.count, 4)
        XCTAssertEqual(samples.first?.name, "GoogleChrome")
    }

    func testTrailingSeparatorAndGarbageAreIgnored() throws {
        var data = PowermetricsFixtures.data(PowermetricsFixtures.wellFormed)
        data.append(0)
        data.append(Data("<?xml partial".utf8))
        let samples = try PowermetricsParser.parse(data, timestampMs: 1)
        XCTAssertEqual(samples.count, 4)
    }

    func testNotAPlistStillThrows() {
        XCTAssertThrowsError(try PowermetricsParser.parse(Data("powermetrics: must be run as root".utf8), timestampMs: 1))
    }
}
