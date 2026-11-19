import XCTest
@testable import IslandCore

final class AgyProcessTests: XCTestCase {
    func testInteractivePidsKeepsOnlyInteractiveAgy() {
        let ps = """
          101 /opt/homebrew/bin/agy
          102 agy -p Write a story
          103 agy --print hello
          104 agy --prompt hello
          105 agy -i first prompt
          106 agy --model gemini-4-hydrogen-high
          107 agy acp
          108 agy mcp list
          109 /usr/bin/python agy.py
          110 /Users/arya/bin/agy-helper --x
          111 agy -p=/usage
        """
        XCTAssertEqual(AgyProcessScan.interactivePids(psOutput: ps), [101, 105, 106])
    }

    func testSyncAddsIdleSessionForUnseenProcess() {
        var store = SessionStore()
        store.syncIdleAgy([AgyProcess(pid: 500, cwd: "/Users/arya/Projects/doppio")], now: 1000)
        let s = store.sessions["agy-pid-500"]
        XCTAssertEqual(s?.agent, .agy)
        XCTAssertEqual(s?.project, "doppio")
        XCTAssertEqual(s?.state, .idle)
        XCTAssertEqual(s?.pid, 500)
        XCTAssertEqual(s?.parentId, nil)
    }

    func testSyncIsIdempotentAndKeepsStartTime() {
        var store = SessionStore()
        store.syncIdleAgy([AgyProcess(pid: 500, cwd: "/a/b")], now: 1000)
        store.syncIdleAgy([AgyProcess(pid: 500, cwd: "/a/b")], now: 2000)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions["agy-pid-500"]?.startedAt, 1000)
    }

    func testSyncSkipsProcessAlreadyOwnedByHookSession() {
        var store = SessionStore()
        store.apply(BridgeEvent(agent: .agy, name: "PreInvocation", ts: 1, pid: 500,
                                payload: .object(["conversationId": .string("c1"), "workspacePaths": .array([.string("/a/b")])])))
        store.syncIdleAgy([AgyProcess(pid: 500, cwd: "/a/b")], now: 2)
        XCTAssertEqual(Set(store.sessions.keys), ["c1"])
    }

    func testHookEventFromSamePidReplacesPlaceholder() {
        var store = SessionStore()
        store.syncIdleAgy([AgyProcess(pid: 500, cwd: "/a/b")], now: 1)
        store.apply(BridgeEvent(agent: .agy, name: "PreInvocation", ts: 2, pid: 500,
                                payload: .object(["conversationId": .string("c1"), "workspacePaths": .array([.string("/a/b")])])))
        XCTAssertEqual(Set(store.sessions.keys), ["c1"])
        XCTAssertEqual(store.sessions["c1"]?.state, .working)
    }

    func testSyncDropsPlaceholderWhoseProcessIsGoneButNotHookSessions() {
        var store = SessionStore()
        store.syncIdleAgy([AgyProcess(pid: 500, cwd: "/a/b")], now: 1)
        store.apply(BridgeEvent(agent: .agy, name: "PreInvocation", ts: 1, pid: 600,
                                payload: .object(["conversationId": .string("c2")])))
        store.syncIdleAgy([], now: 2)
        XCTAssertEqual(Set(store.sessions.keys), ["c2"])
    }
}
