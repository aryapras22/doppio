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

    func testNetworkRateIsBitsPerSecondAndSkipsCounterResets() {
        let before = NetworkCounters(received: 5000, sent: 2000)
        let after = NetworkCounters(received: 7000, sent: 3000)
        let rate = NetworkRate(from: before, to: after, seconds: 2)
        XCTAssertEqual(rate?.downBitsPerSecond, 8000)
        XCTAssertEqual(rate?.upBitsPerSecond, 4000)
        XCTAssertNil(NetworkRate(from: before, to: after, seconds: 0))
        XCTAssertNil(NetworkRate(from: after, to: before, seconds: 2))
    }

    func testNetworkRateTextChangesUnitWithoutShowingAThousand() {
        XCTAssertEqual(NetworkRate.text(bitsPerSecond: 0), "0 Kb/s")
        XCTAssertEqual(NetworkRate.text(bitsPerSecond: 999_400), "999 Kb/s")
        XCTAssertEqual(NetworkRate.text(bitsPerSecond: 999_600), "1.0 Mb/s")
        XCTAssertEqual(NetworkRate.text(bitsPerSecond: 100_440_000), "100.4 Mb/s")
        XCTAssertEqual(NetworkRate.text(bitsPerSecond: 999_960_000), "1.0 Gb/s")
    }

    func testShortNetworkRateTextNeverExceedsFourCharacters() {
        let texts = [0, 999_400, 999_600, 9_940_000, 9_960_000, 999_400_000, 999_600_000, 2_500_000_000].map(NetworkRate.shortText)
        XCTAssertEqual(texts, ["0K", "999K", "1.0M", "9.9M", "10M", "999M", "1.0G", "2.5G"])
    }
}
