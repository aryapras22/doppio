import XCTest
@testable import IslandCore

final class SystemUsageTests: XCTestCase {
    func testCPULoadIsShareOfTicksBetweenReads() {
        let before = CPUTicks(user: 100, system: 50, idle: 1000, nice: 0)
        let after = CPUTicks(user: 120, system: 60, idle: 1060, nice: 10)
        XCTAssertEqual(CPULoad(from: before, to: after), CPULoad(user: 0.3, system: 0.1))
    }

    func testCPULoadSurvivesCounterWraparoundAndNoElapsedTicks() {
        let before = CPUTicks(user: .max - 9, system: 0, idle: 0, nice: 0)
        let after = CPUTicks(user: 10, system: 0, idle: 20, nice: 0)
        XCTAssertEqual(CPULoad(from: before, to: after), CPULoad(user: 0.5, system: 0))
        XCTAssertNil(CPULoad(from: after, to: after))
    }

    func testMemoryUsedCountsAppWiredAndCompressedPages() {
        let memory = MemoryUsage(internalPages: 50, purgeablePages: 10, wiredPages: 20, compressedPages: 15, pageSize: 2, totalBytes: 300)
        XCTAssertEqual(memory.appBytes, 80)
        XCTAssertEqual(memory.usedBytes, 150)
        XCTAssertEqual(memory.usedShare, 0.5)
    }
}
