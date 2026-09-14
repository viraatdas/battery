import XCTest
@testable import batteryscoped

/// The daemon launches powermetrics every 30 seconds for months, so anything
/// this leaks per call is eventually fatal. It once leaked two descriptors.
final class PowermetricsRunnerTests: XCTestCase {

    private func openDescriptors() -> Int {
        (0..<Int32(getdtablesize())).filter { fcntl($0, F_GETFD) != -1 }.count
    }

    private func run(_ script: String, timeout: TimeInterval = 10) -> Result<Data, PowermetricsRunner.RunFailure> {
        PowermetricsRunner.run(executable: "/bin/sh", arguments: ["-c", script], timeout: timeout)
    }

    func testRepeatedRunsDoNotLeakDescriptors() throws {
        _ = run("echo warm")
        let before = openDescriptors()
        for _ in 0..<30 {
            XCTAssertEqual(try run("echo out; echo err >&2").get(), Data("out\n".utf8))
            _ = PowermetricsRunner.run(executable: "/nonexistent", arguments: [], timeout: 1)
        }
        XCTAssertLessThan(openDescriptors() - before, 10, "60 launches leaked descriptors")
    }

    func testOutputLargerThanThePipeBufferIsReadWhole() throws {
        XCTAssertEqual(try run("head -c 1000000 /dev/zero").get().count, 1_000_000)
    }

    func testFailuresAreReported() {
        guard case .failure(.exited(let code, let stderr)) = run("echo nope >&2; exit 3") else {
            return XCTFail("expected an exit failure")
        }
        XCTAssertEqual(code, 3)
        XCTAssertEqual(stderr, "nope")
        guard case .failure(.emptyOutput) = run("true") else { return XCTFail("expected empty output") }
    }

    func testAProcessIgnoringTerminateIsKilled() {
        let started = Date()
        let result = run("trap '' TERM; while :; do :; done", timeout: 0.3)
        guard case .failure(.timedOut) = result else { return XCTFail("expected a timeout") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
    }
}
