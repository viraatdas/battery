import BatteryCore
import XCTest
@testable import batteryscoped

final class WorthStoringTests: XCTestCase {

    private func row(_ pid: Int32, _ ppid: Int32?, energy: Double, cpu: Double = 0) -> ProcessSample {
        ProcessSample(timestampMs: 0, pid: pid, name: "p\(pid)", energyImpact: energy,
                      cpuMsPerS: cpu, category: .other, ppid: ppid)
    }

    func testDropsIdleProcessesButKeepsWhatLaunchedTheBusyOnes() {
        let rows = [
            row(10, 1, energy: 0),          // terminal, idle, launched 11
            row(11, 10, energy: 0.01),      // shell, idle, launched 12
            row(12, 11, energy: 40),        // busy
            row(20, 1, energy: 0.02),       // idle, launched nothing: dropped
            row(21, 1, energy: 0, cpu: 5),  // CPU counts too
            row(-1, nil, energy: 900),      // DEAD_TASKS
        ]
        XCTAssertEqual(Sampler.worthStoring(rows).map(\.pid), [10, 11, 12, 21, -1])
    }

    func testACycleInAncestryEnds() {
        XCTAssertEqual(Sampler.worthStoring([row(5, 6, energy: 1), row(6, 5, energy: 0)]).count, 2)
    }
}
