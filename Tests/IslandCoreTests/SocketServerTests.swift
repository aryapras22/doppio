import os
import XCTest
@testable import IslandCore

final class SocketServerTests: XCTestCase {
    private let received = OSAllocatedUnfairLock(initialState: [BridgeEvent]())

    func testEventsArriveInTheOrderTheyWereSent() throws {
        // Fewer than the 128 waiting connections that macOS allows, so none is refused.
        let path = try startServer(expecting: 100)
        let names = (0..<100).map(String.init)
        for name in names { try send(event(name), to: path) }
        waitForExpectations(timeout: 5)
        XCTAssertEqual(received.withLock { $0.map(\.name) }, names)
    }

    func testLargeEventArrivesWithinTheSendersTimeout() throws {
        let path = try startServer(expecting: 1)
        let started = Date()
        try send(event("big", output: String(repeating: "x", count: 2_000_000)), to: path)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
        waitForExpectations(timeout: 5)
    }

    private func event(_ name: String, output: String = "") -> BridgeEvent {
        BridgeEvent(agent: .claude, name: name, ts: 0, payload: .object(["output": .string(output)]))
    }

    private func startServer(expecting count: Int) throws -> String {
        let path = NSTemporaryDirectory() + "doppio-\(UUID().uuidString.prefix(8)).sock"
        let all = expectation(description: "all events")
        all.expectedFulfillmentCount = count
        let received = received
        try SocketServer(path: path) { event in
            received.withLock { $0.append(event) }
            all.fulfill()
        }.start()
        addTeardownBlock { unlink(path) }
        return path
    }

    private func send(_ event: BridgeEvent, to path: String) throws {
        let line = try JSONEncoder().encode(event) + [0x0A]
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = try makeSockAddr(path)
        let status = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(status, 0)
        XCTAssertEqual(line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }, line.count)
    }
}
