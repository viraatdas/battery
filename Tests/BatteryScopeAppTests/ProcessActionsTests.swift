import BatteryCore
import Darwin
import XCTest
@testable import BatteryScopeApp

final class ProcessActionsTests: XCTestCase {

    func testNameMatchAllowsTruncatedKernelNames() {
        XCTAssertTrue(ProcessActions.matches(
            path: "/Applications/YouTube Music.app/Contents/Frameworks/YouTube Music Helper (Renderer).app/Contents/MacOS/YouTube Music Helper (Renderer)",
            sampledName: "YouTube Music He"
        ))
        XCTAssertTrue(ProcessActions.matches(path: "/Applications/DigUp.app/Contents/Helpers/digup", sampledName: "digup"))
    }

    func testNameMismatchMeansThePidWasReused() {
        XCTAssertFalse(ProcessActions.matches(path: "/usr/bin/ssh", sampledName: "digup"))
        XCTAssertFalse(ProcessActions.matches(path: "/usr/bin/ssh", sampledName: nil))
    }

    func testOutermostBundleIsTheLaunchedApp() {
        let path = "/Applications/Arc.app/Contents/Frameworks/ArcCore.framework/Helpers/Browser Helper.app/Contents/MacOS/Browser Helper"
        XCTAssertEqual(ProcessActions.outermostBundle(path)?.path, "/Applications/Arc.app")
        XCTAssertNil(ProcessActions.outermostBundle("/usr/bin/ssh"))
    }

    func testOwnProcessIsNeverOffered() {
        let row = EnergyRanking.Row(
            id: "self", label: "BatteryScope", detail: nil, kind: .application, category: .other,
            cost: 1, residentBytes: nil, pid: getpid(),
            processName: ProcessActions.executablePath(getpid()).map { URL(fileURLWithPath: $0).lastPathComponent }
        )
        // The test runner's ancestor below launchd may be another process; it
        // must never resolve to this process itself.
        XCTAssertNotEqual(ProcessActions.resolve(row)?.pid, getpid())
    }

    func testExitedProcessIsNotOffered() {
        let row = EnergyRanking.Row(
            id: "gone", label: "Gone", detail: nil, kind: .application, category: .other,
            cost: 1, residentBytes: nil, pid: 99_999_9, processName: "gone"
        )
        XCTAssertNil(ProcessActions.resolve(row))
    }

    func testRemainderRowsAreNeverActionable() {
        let row = EnergyRanking.Row(
            id: "system", label: "System", detail: nil, kind: .remainder, category: .other,
            cost: 1, residentBytes: nil, pid: getpid(), processName: "x"
        )
        XCTAssertNil(ProcessActions.resolve(row))
    }
}
