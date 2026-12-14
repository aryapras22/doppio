import XCTest
@testable import IslandCore

final class CodexTrackingTests: XCTestCase {
    private func codex(
        _ name: String,
        _ extra: [String: JSONValue] = [:],
        ts: Double = 100,
        pid: Int32? = nil,
        parentSessionId: String? = nil
    ) -> BridgeEvent {
        var payload: [String: JSONValue] = [
            "session_id": .string("cx-1"),
            "cwd": .string("/work/doppio"),
            "model": .string("gpt-5.4"),
            "hook_event_name": .string(name),
            "permission_mode": .string("default"),
            "transcript_path": .null,
        ]
        payload.merge(extra) { $1 }
        return BridgeEvent(
            agent: .codex,
            name: name,
            ts: ts,
            pid: pid,
            parentSessionId: parentSessionId,
            payload: .object(payload)
        )
    }

    private func decodedCodexEvent(
        name: String,
        payload: [String: JSONValue],
        parentSessionId: String? = nil,
        ts: Double = 100
    ) throws -> BridgeEvent {
        var obj: [String: JSONValue] = [
            "agent": .string("codex"),
            "name": .string(name),
            "ts": .number(ts),
            "payload": .object(payload),
        ]
        if let parentSessionId { obj["parentSessionId"] = .string(parentSessionId) }
        return try JSONDecoder().decode(BridgeEvent.self, from: JSONEncoder().encode(JSONValue.object(obj)))
    }

    func testCodexBridgeEventDecodingAndFieldExtraction() throws {
        let json = #"{"agent":"codex","name":"SessionStart","ts":100,"parentSessionId":"c1","payload":{"hook_event_name":"SessionStart","session_id":"cx-1","cwd":"/work/doppio","model":"gpt-5.4","permission_mode":"default","source":"startup","transcript_path":null}}"#
        let decoded = try JSONDecoder().decode(BridgeEvent.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.agent, .codex)
        XCTAssertEqual(decoded.name, "SessionStart")
        XCTAssertEqual(decoded.parentSessionId, "c1")
        XCTAssertEqual(decoded.sessionId, "cx-1")
        XCTAssertEqual(decoded.cwd, "/work/doppio")

        let roundTripped = try JSONDecoder().decode(BridgeEvent.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTripped, decoded)

        let allIds = BridgeEvent(agent: .codex, name: "PreToolUse", ts: 100, payload: .object([
            "session_id": .string("s-1"),
            "thread_id": .string("t-1"),
            "conversationId": .string("c-1"),
            "conversation_id": .string("c-2"),
        ]))
        XCTAssertEqual(allIds.sessionId, "s-1")

        let emptySessionFallsBackToThread = BridgeEvent(agent: .codex, name: "PreToolUse", ts: 100, payload: .object([
            "session_id": .string(""),
            "thread_id": .string("t-1"),
            "conversationId": .string("c-1"),
            "conversation_id": .string("c-2"),
        ]))
        XCTAssertEqual(emptySessionFallsBackToThread.sessionId, "t-1")

        let conversationIdFallback = BridgeEvent(agent: .codex, name: "StepUpdate", ts: 100, payload: .object([
            "conversationId": .string("c-1"),
            "conversation_id": .string("c-2"),
        ]))
        XCTAssertEqual(conversationIdFallback.sessionId, "c-1")

        let snakeCaseConversationIdFallback = BridgeEvent(agent: .codex, name: "StepUpdate", ts: 100, payload: .object([
            "conversation_id": .string("c-2"),
        ]))
        XCTAssertEqual(snakeCaseConversationIdFallback.sessionId, "c-2")

        let missingIdsAndCwd = BridgeEvent(agent: .codex, name: "SessionStart", ts: 100, payload: .object([
            "session_id": .string(""),
            "thread_id": .string(""),
        ]))
        XCTAssertNil(missingIdsAndCwd.sessionId)
        XCTAssertNil(missingIdsAndCwd.cwd)
    }

    func testCodexHookLifecycleStateTransitions() {
        var store = SessionStore()

        store.apply(codex("SessionStart", ["source": .string("startup")], ts: 100))
        XCTAssertEqual(store.sessions["cx-1"]?.agent, .codex)
        XCTAssertEqual(store.sessions["cx-1"]?.state, .idle)
        XCTAssertEqual(store.sessions["cx-1"]?.project, "doppio")
        XCTAssertEqual(store.sessions["cx-1"]?.model, "gpt-5.4")

        store.apply(codex("UserPromptSubmit", ["prompt": .string("add codex tracking"), "turn_id": .string("t1")], ts: 110))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .working)

        store.apply(codex("PreToolUse", [
            "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string("swift test")]),
            "tool_use_id": .string("tu-1"),
            "turn_id": .string("t1"),
        ], ts: 120))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .runningTool)
        XCTAssertEqual(store.sessions["cx-1"]?.currentTool, "Bash")

        store.apply(codex("PostToolUse", [
            "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string("swift test")]),
            "tool_response": .object(["exit_code": .number(0)]),
            "tool_use_id": .string("tu-1"),
            "turn_id": .string("t1"),
        ], ts: 130))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .working)
        XCTAssertNil(store.sessions["cx-1"]?.currentTool)

        store.apply(codex("PermissionRequest", [
            "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string("git status")]),
            "turn_id": .string("t1"),
        ], ts: 140))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .needsYou)
        XCTAssertNil(store.sessions["cx-1"]?.currentTool)
        XCTAssertEqual(store.sessions["cx-1"]?.detail, "Bash wants approval: git status")

        store.apply(codex("PermissionRequest", [
            "tool_name": .string("Edit"),
            "tool_input": .object(["file_path": .string("/work/doppio/Package.swift")]),
            "turn_id": .string("t1"),
        ], ts: 145))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .needsYou)
        XCTAssertEqual(store.sessions["cx-1"]?.detail, "Edit wants approval: /work/doppio/Package.swift")

        store.apply(codex("PermissionRequest", [
            "tool_name": .string("WebFetch"),
            "tool_input": .object([:]),
            "turn_id": .string("t1"),
        ], ts: 148))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .needsYou)
        XCTAssertEqual(store.sessions["cx-1"]?.detail, "WebFetch wants approval")

        store.apply(codex("Notification", ["message": .string("Approval required")], ts: 150))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .needsYou)
        XCTAssertEqual(store.sessions["cx-1"]?.detail, "Approval required")

        store.apply(codex("Stop", [
            "last_assistant_message": .string("Done"),
            "stop_hook_active": .bool(false),
            "turn_id": .string("t1"),
        ], ts: 160))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .idle)
        XCTAssertNil(store.sessions["cx-1"]?.detail)
        XCTAssertNil(store.sessions["cx-1"]?.currentTool)
        XCTAssertEqual(store.sessions["cx-1"]?.cupReady, false)

        store.apply(BridgeEvent(agent: .codex, name: "SessionEnd", ts: 300, payload: .object([
            "session_id": .string("cx-1"),
            "cwd": .string("/work/doppio"),
            "hook_event_name": .string("SessionEnd"),
            "reason": .string("other"),
            "transcript_path": .null,
        ])))
        XCTAssertEqual(store.sessions["cx-1"]?.state, .ended)
        XCTAssertEqual(store.sessions["cx-1"]?.endedAt, 300)

        store.sweep(now: 359) { _ in false }
        XCTAssertNotNil(store.sessions["cx-1"])
        store.sweep(now: 361) { _ in false }
        XCTAssertNil(store.sessions["cx-1"])
    }

    func testCodexCapturesModelOnlyWhenNil() {
        var store = SessionStore()
        store.apply(codex("SessionStart", ["model": .string("")], ts: 100))
        XCTAssertNil(store.sessions["cx-1"]?.model)

        store.apply(codex("UserPromptSubmit", ["model": .string("gpt-5.4")], ts: 110))
        XCTAssertEqual(store.sessions["cx-1"]?.model, "gpt-5.4")

        store.apply(codex("PreToolUse", ["model": .string("gpt-5.4-mini"), "tool_name": .string("Bash")], ts: 120))
        XCTAssertEqual(store.sessions["cx-1"]?.model, "gpt-5.4")
    }

    func testCodexParentNestingViaParentSessionIdAndLink() throws {
        var store = SessionStore()
        let first = try decodedCodexEvent(
            name: "UserPromptSubmit",
            payload: ["session_id": .string("cx-1"), "cwd": .string("/work/doppio")],
            parentSessionId: "c1",
            ts: 100
        )
        store.apply(first)
        XCTAssertEqual(store.sessions["cx-1"]?.parentId, "c1")

        let second = try decodedCodexEvent(
            name: "PreToolUse",
            payload: ["session_id": .string("cx-1"), "tool_name": .string("Bash")],
            parentSessionId: "c2",
            ts: 110
        )
        store.apply(second)
        XCTAssertEqual(store.sessions["cx-1"]?.parentId, "c1")

        let emptyParent = try decodedCodexEvent(
            name: "SessionStart",
            payload: ["session_id": .string("cx-empty"), "cwd": .string("/work/doppio")],
            parentSessionId: "",
            ts: 100
        )
        store.apply(emptyParent)
        XCTAssertNil(store.sessions["cx-empty"]?.parentId)

        store.apply(BridgeEvent(agent: .codex, name: "link", ts: 100, payload: .object([
            "conversationId": .string("cx-linked"),
            "parent": .string("c9"),
            "task": .string("T40"),
        ])))
        let hookAfterLink = try decodedCodexEvent(
            name: "UserPromptSubmit",
            payload: ["session_id": .string("cx-linked"), "cwd": .string("/work/doppio")],
            parentSessionId: "c1",
            ts: 110
        )
        store.apply(hookAfterLink)
        XCTAssertEqual(store.sessions["cx-linked"]?.parentId, "c9")
    }

    func testCodexBuilderLifecyclePreservesCupReadyAndIgnoresTrailingStopAndSessionEnd() {
        var store = SessionStore()

        store.apply(codex("SessionStart", ["session_id": .string("thr-1")], ts: 90))
        store.apply(BridgeEvent(agent: .codex, name: "link", ts: 100, payload: .object([
            "conversationId": .string("thr-1"),
            "parent": .string("c1"),
            "task": .string("T40"),
            "title": .string("codex tracking"),
            "model": .string("gpt-5.4"),
            "effort": .string("high"),
            "worktree": .string("/tmp/doppio-T40"),
            "pid": .number(55),
            "project": .string("doppio"),
        ])))
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions["thr-1"]?.parentId, "c1")
        XCTAssertEqual(store.sessions["thr-1"]?.taskId, "T40")
        XCTAssertEqual(store.sessions["thr-1"]?.title, "codex tracking")
        XCTAssertEqual(store.sessions["thr-1"]?.model, "gpt-5.4")
        XCTAssertEqual(store.sessions["thr-1"]?.effort, "high")
        XCTAssertEqual(store.sessions["thr-1"]?.worktree, "/tmp/doppio-T40")
        XCTAssertEqual(store.sessions["thr-1"]?.pid, 55)
        XCTAssertEqual(store.sessions["thr-1"]?.project, "doppio")
        XCTAssertEqual(store.sessions["thr-1"]?.state, .working)

        store.apply(BridgeEvent(agent: .codex, name: "StepUpdate", ts: 120, payload: .object([
            "conversationId": .string("thr-1"),
            "tool": .string("exec_command"),
            "inputTokens": .number(3000),
            "outputTokens": .number(400),
            "contextPercent": .number(14),
        ])))
        XCTAssertEqual(store.sessions["thr-1"]?.state, .runningTool)
        XCTAssertEqual(store.sessions["thr-1"]?.currentTool, "exec_command")
        XCTAssertEqual(store.sessions["thr-1"]?.totalTokens, 3400)
        XCTAssertEqual(store.sessions["thr-1"]?.contextPercent, 14)

        store.apply(BridgeEvent(agent: .codex, name: "StepUpdate", ts: 130, payload: .object([
            "conversationId": .string("thr-1"),
            "inputTokens": .number(4200),
            "outputTokens": .number(500),
        ])))
        XCTAssertEqual(store.sessions["thr-1"]?.state, .working)
        XCTAssertNil(store.sessions["thr-1"]?.currentTool)
        XCTAssertEqual(store.sessions["thr-1"]?.totalTokens, 4700)

        store.apply(codex("SessionEnd", ["session_id": .string("thr-1"), "reason": .string("other")], ts: 150))
        XCTAssertEqual(store.sessions["thr-1"]?.state, .working)
        XCTAssertNil(store.sessions["thr-1"]?.endedAt)

        store.apply(BridgeEvent(agent: .codex, name: "Result", ts: 200, payload: .object([
            "conversationId": .string("thr-1"),
            "status": .string("SUCCESS"),
            "turns": .number(4),
            "inputTokens": .number(5000),
            "outputTokens": .number(800),
            "contextPercent": .number(22),
        ])))
        XCTAssertEqual(store.sessions["thr-1"]?.state, .idle)
        XCTAssertEqual(store.sessions["thr-1"]?.cupReady, true)
        XCTAssertNil(store.sessions["thr-1"]?.currentTool)
        XCTAssertEqual(store.sessions["thr-1"]?.turns, 4)
        XCTAssertEqual(store.sessions["thr-1"]?.totalTokens, 5800)
        XCTAssertEqual(store.sessions["thr-1"]?.contextPercent, 22)
        XCTAssertEqual(store.sessions["thr-1"]?.finishedAt, 200)
        XCTAssertNil(store.sessions["thr-1"]?.endedAt)

        store.apply(codex("Stop", ["session_id": .string("thr-1"), "stop_hook_active": .bool(false)], ts: 201))
        XCTAssertEqual(store.sessions["thr-1"]?.state, .idle)
        XCTAssertEqual(store.sessions["thr-1"]?.cupReady, true)
        XCTAssertEqual(store.sessions["thr-1"]?.finishedAt, 200)

        store.apply(codex("SessionEnd", ["session_id": .string("thr-1"), "reason": .string("other")], ts: 202))
        XCTAssertEqual(store.sessions["thr-1"]?.state, .idle)
        XCTAssertEqual(store.sessions["thr-1"]?.cupReady, true)
        XCTAssertNil(store.sessions["thr-1"]?.endedAt)
        XCTAssertEqual(store.sessions["thr-1"]?.finishedAt, 200)

        store.apply(BridgeEvent(agent: .codex, name: "Result", ts: 200, payload: .object([
            "thread_id": .string("thr-2"),
            "status": .string("ERROR"),
        ])))
        XCTAssertEqual(store.sessions["thr-2"]?.state, .failed)
        XCTAssertEqual(store.sessions["thr-2"]?.cupReady, false)
        XCTAssertEqual(store.sessions["thr-2"]?.finishedAt, 200)

        store.apply(codex("SessionEnd", ["session_id": .string("thr-2"), "reason": .string("other")], ts: 201))
        XCTAssertEqual(store.sessions["thr-2"]?.state, .failed)
        XCTAssertNil(store.sessions["thr-2"]?.endedAt)
    }

    func testCodexResultClearsEndedAtSoFinishedBuilderLingers() {
        var store = SessionStore()
        store.apply(BridgeEvent(agent: .codex, name: "link", ts: 100, payload: .object([
            "conversationId": .string("thr-3"),
            "parent": .string("c1"),
            "task": .string("T41"),
            "pid": .number(77),
        ])))

        store.sweep(now: 150) { _ in false }
        XCTAssertEqual(store.sessions["thr-3"]?.state, .ended)
        XCTAssertEqual(store.sessions["thr-3"]?.endedAt, 150)

        store.apply(BridgeEvent(agent: .codex, name: "Result", ts: 180, payload: .object([
            "conversationId": .string("thr-3"),
            "status": .string("SUCCESS"),
        ])))
        XCTAssertEqual(store.sessions["thr-3"]?.state, .idle)
        XCTAssertEqual(store.sessions["thr-3"]?.cupReady, true)
        XCTAssertEqual(store.sessions["thr-3"]?.finishedAt, 180)
        XCTAssertNil(store.sessions["thr-3"]?.endedAt)

        store.sweep(now: 250) { _ in false }
        XCTAssertEqual(store.sessions["thr-3"]?.state, .idle)
        XCTAssertEqual(store.sessions["thr-3"]?.cupReady, true)

        store.sweep(now: 481) { _ in false }
        XCTAssertNil(store.sessions["thr-3"])
    }

    func testDailyTotalsDecodesLegacyJSONAndPersistsCodexTokens() throws {
        let legacyJSON = #"{"day":"2026-11-18","claudeTokensBySession":{"c1":1200},"agyTokensBySession":{"a1":3400}}"#
        var totals = try JSONDecoder().decode(DailyTotals.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(totals.day, "2026-11-18")
        XCTAssertEqual(totals.claudeTokens, 1200)
        XCTAssertEqual(totals.agyTokens, 3400)
        XCTAssertEqual(totals.codexTokens, 0)

        totals.setCodex(sessionId: "cx-1", tokens: 950, day: "2026-11-18")
        XCTAssertEqual(totals.codexTokens, 950)
        XCTAssertEqual(totals.claudeTokens, 1200)
        XCTAssertEqual(totals.agyTokens, 3400)

        let roundTripped = try JSONDecoder().decode(DailyTotals.self, from: JSONEncoder().encode(totals))
        XCTAssertEqual(roundTripped, totals)
        XCTAssertEqual(roundTripped.codexTokens, 950)
    }

    func testDailyTotalsSetCodexUsesMonotonicMaxAndResetsOnNewDay() {
        var totals = DailyTotals(day: "2026-11-18")
        totals.setClaude(sessionId: "c1", tokens: 500, day: "2026-11-18")
        totals.setCodex(sessionId: "x1", tokens: 5000, day: "2026-11-18")
        totals.setCodex(sessionId: "x1", tokens: 7000, day: "2026-11-18")
        totals.setCodex(sessionId: "x1", tokens: 0, day: "2026-11-18")
        totals.setCodex(sessionId: "x1", tokens: 3000, day: "2026-11-18")
        totals.setCodex(sessionId: "x2", tokens: 1000, day: "2026-11-18")
        XCTAssertEqual(totals.codexTokens, 8000)
        XCTAssertEqual(totals.claudeTokens, 500)
        XCTAssertEqual(totals.agyTokens, 0)

        totals.setCodex(sessionId: "x3", tokens: 400, day: "2026-11-19")
        XCTAssertEqual(totals.day, "2026-11-19")
        XCTAssertEqual(totals.codexTokens, 400)
        XCTAssertEqual(totals.claudeTokens, 0)
        XCTAssertEqual(totals.agyTokens, 0)
    }
}
