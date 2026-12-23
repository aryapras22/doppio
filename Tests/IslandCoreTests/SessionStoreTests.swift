import XCTest
@testable import IslandCore

final class SessionStoreTests: XCTestCase {
    private func claude(_ name: String, _ extra: [String: JSONValue] = [:], ts: Double = 100, pid: Int32? = nil) -> BridgeEvent {
        var p: [String: JSONValue] = ["session_id": .string("c1"), "cwd": .string("/work/web-store")]
        p.merge(extra) { $1 }
        return BridgeEvent(agent: .claude, name: name, ts: ts, pid: pid, payload: .object(p))
    }

    private func agy(_ name: String, _ extra: [String: JSONValue] = [:], ts: Double = 100) -> BridgeEvent {
        var p: [String: JSONValue] = ["conversationId": .string("a1"), "workspacePaths": .array([.string("/work/agent-island")]), "modelName": .string("gemini-4-hydrogen-high")]
        p.merge(extra) { $1 }
        return BridgeEvent(agent: .agy, name: name, ts: ts, payload: .object(p))
    }

    private func codex(
        _ name: String,
        _ extra: [String: JSONValue] = [:],
        ts: Double = 100,
        approvalsReviewer: CodexApprovalsReviewer? = nil
    ) -> BridgeEvent {
        var p: [String: JSONValue] = ["session_id": .string("cx1"), "cwd": .string("/work/doppio")]
        p.merge(extra) { $1 }
        return BridgeEvent(agent: .codex, name: name, ts: ts, approvalsReviewer: approvalsReviewer, payload: .object(p))
    }

    private func agyStatusLine(_ extra: [String: JSONValue] = [:], ts: Double = 100, pid: Int32? = nil) -> BridgeEvent {
        var p: [String: JSONValue] = [
            "conversation_id": .string(""),
            "cwd": .string("/work/doppio"),
            "model": .object([
                "id": .string("Gemini 4 Neon (High)"),
                "display_name": .string("Gemini 4 Neon (High)"),
                "effort": .string("high"),
            ]),
        ]
        p.merge(extra) { $1 }
        return BridgeEvent(agent: .agy, name: "StatusLine", ts: ts, pid: pid, payload: .object(p))
    }

    func testClaudeToolCycleAndPermissionRequest() {
        var store = SessionStore()
        store.apply(claude("UserPromptSubmit"))
        XCTAssertEqual(store.sessions["c1"]?.state, .working)
        XCTAssertEqual(store.sessions["c1"]?.project, "web-store")

        store.apply(claude("PreToolUse", ["tool_name": .string("Bash")]))
        XCTAssertEqual(store.sessions["c1"]?.state, .runningTool)
        XCTAssertEqual(store.sessions["c1"]?.currentTool, "Bash")

        store.apply(claude("PermissionRequest"))
        XCTAssertEqual(store.sessions["c1"]?.state, .needsYou)
        XCTAssertNil(store.sessions["c1"]?.currentTool)

        store.apply(claude("Stop"))
        XCTAssertEqual(store.sessions["c1"]?.state, .idle)
    }

    func testRemoveDropsSessionUntilItsNextEvent() {
        var store = SessionStore()
        store.apply(claude("Stop", pid: 42))
        store.remove(id: "c1")
        XCTAssertNil(store.sessions["c1"])

        store.apply(claude("UserPromptSubmit", ts: 200))
        XCTAssertEqual(store.sessions["c1"]?.state, .working)
        XCTAssertEqual(store.sessions["c1"]?.startedAt, 200)
    }

    func testAgyStopOnlyIdlesWhenFullyIdleAndFailsOnError() {
        var store = SessionStore()
        store.apply(agy("PreInvocation"))
        store.apply(agy("Stop", ["fullyIdle": .bool(true), "error": .string("")]))
        XCTAssertEqual(store.sessions["a1"]?.state, .idle)
        store.apply(agy("PreInvocation"))
        store.apply(agy("Stop", ["fullyIdle": .bool(false)]))
        XCTAssertEqual(store.sessions["a1"]?.state, .working)

        store.apply(agy("Stop", ["fullyIdle": .bool(true)]))
        XCTAssertEqual(store.sessions["a1"]?.state, .idle)

        store.apply(agy("Stop", ["error": .string("boom")]))
        XCTAssertEqual(store.sessions["a1"]?.state, .failed)
        XCTAssertEqual(store.sessions["a1"]?.model, "gemini-4-hydrogen-high")
    }

    func testStatusLineFillsContextWithoutChangingState() {
        var store = SessionStore()
        store.apply(claude("PreToolUse", ["tool_name": .string("Edit")]))
        store.apply(claude("StatusLine", [
            "model": .object(["id": .string("claude-opus-5-5")]),
            "context_window": .object(["used_percentage": .number(34), "total_input_tokens": .number(60_000), "total_output_tokens": .number(8_000)]),
        ]))
        let s = store.sessions["c1"]
        XCTAssertEqual(s?.state, .runningTool)
        XCTAssertEqual(s?.model, "claude-opus-5-5")
        XCTAssertEqual(s?.contextPercent, 34)
        XCTAssertEqual(s?.totalTokens, 68_000)
    }

    func testAgyStatusLineSetsModelOnIdleProcessSession() {
        var store = SessionStore()
        store.syncIdleAgy([AgyProcess(pid: 7, cwd: "/work/doppio")], now: 100)
        store.apply(agyStatusLine(ts: 110, pid: 7))

        XCTAssertEqual(Set(store.sessions.keys), ["agy-pid-7"])
        XCTAssertEqual(store.sessions["agy-pid-7"]?.model, "Gemini 4 Neon (High)")
        XCTAssertEqual(store.sessions["agy-pid-7"]?.project, "doppio")
    }

    func testAgyStatusLineKeysByConversationIdAndTakesProjectFromCwd() {
        var store = SessionStore()
        store.apply(agyStatusLine(["conversation_id": .string("a1"), "cwd": .string("/work/doppio")]))

        XCTAssertEqual(Set(store.sessions.keys), ["a1"])
        XCTAssertEqual(store.sessions["a1"]?.project, "doppio")
    }

    func testAgyHookDoesNotReplaceStatusLineModel() {
        var store = SessionStore()
        store.apply(agyStatusLine(["conversation_id": .string("a1")], ts: 100))
        store.apply(agy("PreInvocation", ["modelName": .string("gemini-4-neon-high")], ts: 110))
        XCTAssertEqual(store.sessions["a1"]?.model, "Gemini 4 Neon (High)")

        store.apply(agy("PreInvocation", ["conversationId": .string("a2"), "modelName": .string("gemini-4-neon-high")], ts: 120))
        XCTAssertEqual(store.sessions["a2"]?.model, "gemini-4-neon-high")
    }

    func testSweepEndsDeadPidThenRemovesAfterLinger() {
        var store = SessionStore()
        store.apply(claude("UserPromptSubmit", pid: 4242))
        store.sweep(now: 200) { _ in true }
        XCTAssertEqual(store.sessions["c1"]?.state, .working)

        store.sweep(now: 200) { _ in false }
        XCTAssertEqual(store.sessions["c1"]?.state, .ended)

        store.sweep(now: 259) { _ in false }
        XCTAssertNotNil(store.sessions["c1"])
        store.sweep(now: 261) { _ in false }
        XCTAssertNil(store.sessions["c1"])
    }

    func testSessionWithoutPidIsNeverSweptAsDead() {
        var store = SessionStore()
        store.apply(claude("UserPromptSubmit"))
        store.sweep(now: 500) { _ in false }
        XCTAssertEqual(store.sessions["c1"]?.state, .working)
    }

    private func decodedEvent(agent: Agent, name: String, payload: [String: JSONValue], parentSessionId: String? = nil, ts: Double = 100) throws -> BridgeEvent {
        var obj: [String: JSONValue] = [
            "agent": .string(agent.rawValue),
            "name": .string(name),
            "ts": .number(ts),
            "payload": .object(payload),
        ]
        if let parentSessionId { obj["parentSessionId"] = .string(parentSessionId) }
        return try JSONDecoder().decode(BridgeEvent.self, from: JSONEncoder().encode(JSONValue.object(obj)))
    }

    func testBridgeEventRoundTripsThroughJSON() throws {
        let e = claude("PreToolUse", ["tool_name": .string("Bash")], pid: 7)
        let decoded = try JSONDecoder().decode(BridgeEvent.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(decoded, e)
    }

    func testAgyEventWithParentSessionIdNestsUnderParent() throws {
        var store = SessionStore()
        let event = try decodedEvent(
            agent: .agy,
            name: "PreInvocation",
            payload: ["conversationId": .string("a1"), "workspacePaths": .array([.string("/work/agent-island")])],
            parentSessionId: "c1"
        )
        store.apply(event)
        XCTAssertEqual(store.sessions["a1"]?.parentId, "c1")
    }

    func testAgyParentSessionIdDoesNotOverrideLinkParent() throws {
        var store = SessionStore()
        store.apply(agy("link", ["parent": .string("c9")]))
        let hook = try decodedEvent(
            agent: .agy,
            name: "PreInvocation",
            payload: ["conversationId": .string("a1"), "workspacePaths": .array([.string("/work/agent-island")])],
            parentSessionId: "c1",
            ts: 110
        )
        store.apply(hook)
        XCTAssertEqual(store.sessions["a1"]?.parentId, "c9")
    }

    func testClaudeEventIgnoresParentSessionId() throws {
        var store = SessionStore()
        let event = try decodedEvent(
            agent: .claude,
            name: "UserPromptSubmit",
            payload: ["session_id": .string("c1"), "cwd": .string("/work/web-store")],
            parentSessionId: "x"
        )
        store.apply(event)
        let session = try XCTUnwrap(store.sessions["c1"])
        XCTAssertNil(session.parentId)
    }

    func testBridgeEventDecodesWithoutParentSessionId() throws {
        let json = #"{"agent":"agy","name":"PreInvocation","ts":100,"payload":{"conversationId":"a1","workspacePaths":["/work/agent-island"],"modelName":"gemini-4-hydrogen-high"}}"#
        let decoded = try JSONDecoder().decode(BridgeEvent.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, agy("PreInvocation"))

        let reencoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(decoded))
        XCTAssertNil(reencoded["parentSessionId"])
    }

    func testCodexPermissionRequestAutoReviewRunsToolAndClearsDetail() {
        var store = SessionStore()
        store.apply(codex("Notification", ["message": .string("waiting")], ts: 100))
        XCTAssertEqual(store.sessions["cx1"]?.state, .needsYou)
        XCTAssertEqual(store.sessions["cx1"]?.detail, "waiting")

        store.apply(codex(
            "PermissionRequest",
            ["tool_name": .string("Bash"), "tool_input": .object(["command": .string("git status")])],
            ts: 110,
            approvalsReviewer: .autoReview
        ))
        XCTAssertEqual(store.sessions["cx1"]?.state, .runningTool)
        XCTAssertEqual(store.sessions["cx1"]?.currentTool, "Bash")
        XCTAssertNil(store.sessions["cx1"]?.detail)

        store.apply(codex("PermissionRequest", [:], ts: 120, approvalsReviewer: .autoReview))
        XCTAssertEqual(store.sessions["cx1"]?.state, .runningTool)
        XCTAssertEqual(store.sessions["cx1"]?.currentTool, "Bash")
        XCTAssertNil(store.sessions["cx1"]?.detail)
    }

    func testCodexPermissionRequestUserAndNilNeedApproval() {
        var store = SessionStore()
        store.apply(codex(
            "PermissionRequest",
            ["tool_name": .string("Bash"), "tool_input": .object(["command": .string("rm -rf build")])],
            ts: 100,
            approvalsReviewer: .user
        ))
        XCTAssertEqual(store.sessions["cx1"]?.state, .needsYou)
        XCTAssertNil(store.sessions["cx1"]?.currentTool)
        XCTAssertEqual(store.sessions["cx1"]?.detail, "Bash wants approval: rm -rf build")

        store.apply(codex("PreToolUse", ["tool_name": .string("Edit")], ts: 110))
        store.apply(codex(
            "PermissionRequest",
            ["tool_name": .string("Edit"), "tool_input": .object(["file_path": .string("/work/doppio/Package.swift")])],
            ts: 120,
            approvalsReviewer: nil
        ))
        XCTAssertEqual(store.sessions["cx1"]?.state, .needsYou)
        XCTAssertNil(store.sessions["cx1"]?.currentTool)
        XCTAssertEqual(store.sessions["cx1"]?.detail, "Edit wants approval: /work/doppio/Package.swift")
    }

    func testClaudePermissionRequestStaysNeedsYouEvenWithAutoReview() {
        var store = SessionStore()
        store.apply(claude("PreToolUse", ["tool_name": .string("Bash")], ts: 100))
        store.apply(BridgeEvent(
            agent: .claude,
            name: "PermissionRequest",
            ts: 110,
            approvalsReviewer: .autoReview,
            payload: .object([
                "session_id": .string("c1"),
                "cwd": .string("/work/web-store"),
                "tool_name": .string("Bash"),
                "tool_input": .object(["command": .string("ls")]),
            ])
        ))
        XCTAssertEqual(store.sessions["c1"]?.state, .needsYou)
        XCTAssertNil(store.sessions["c1"]?.currentTool)
        XCTAssertEqual(store.sessions["c1"]?.detail, "Bash wants approval: ls")
    }

    func testBridgeEventDecodesWithoutApprovalsReviewer() throws {
        let json = #"{"agent":"codex","name":"PermissionRequest","ts":100,"payload":{"session_id":"cx1","cwd":"/work/doppio","tool_name":"Bash"}}"#
        let decoded = try JSONDecoder().decode(BridgeEvent.self, from: Data(json.utf8))
        XCTAssertNil(decoded.approvalsReviewer)
        XCTAssertEqual(decoded, codex("PermissionRequest", ["tool_name": .string("Bash")]))

        let reencoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(decoded))
        XCTAssertNil(reencoded["approvalsReviewer"])

        let autoJSON = #"{"agent":"codex","name":"PermissionRequest","ts":100,"approvalsReviewer":"auto_review","payload":{"session_id":"cx1","cwd":"/work/doppio"}}"#
        let autoDecoded = try JSONDecoder().decode(BridgeEvent.self, from: Data(autoJSON.utf8))
        XCTAssertEqual(autoDecoded.approvalsReviewer, .autoReview)
        let roundTripped = try JSONDecoder().decode(BridgeEvent.self, from: JSONEncoder().encode(autoDecoded))
        XCTAssertEqual(roundTripped, autoDecoded)
    }
}

final class BuilderRunTests: XCTestCase {
    private func ev(_ name: String, _ p: [String: JSONValue], ts: Double = 100) -> BridgeEvent {
        var payload = p
        payload["conversationId"] = .string("a1")
        return BridgeEvent(agent: .agy, name: name, ts: ts, payload: .object(payload))
    }

    func testLinkAttachesBuilderToParentAndResultMakesCupReady() {
        var store = SessionStore()
        store.apply(ev("link", ["parent": .string("c1"), "task": .string("T3"), "title": .string("coupon rules"), "pid": .number(55)]))
        XCTAssertEqual(store.sessions["a1"]?.parentId, "c1")
        XCTAssertEqual(store.sessions["a1"]?.taskId, "T3")

        store.apply(ev("Result", ["status": .string("SUCCESS"), "inputTokens": .number(5000)], ts: 200))
        XCTAssertEqual(store.sessions["a1"]?.cupReady, true)
        XCTAssertEqual(store.sessions["a1"]?.state, .idle)

        store.apply(ev("Stop", ["fullyIdle": .bool(true)], ts: 201))
        XCTAssertEqual(store.sessions["a1"]?.cupReady, true)
    }

    func testFinishedBuilderIsNotEndedByDeadPidButIsRemovedAfterLinger() {
        var store = SessionStore()
        store.apply(ev("link", ["pid": .number(55)]))
        store.apply(ev("Result", ["status": .string("SUCCESS")], ts: 200))
        store.sweep(now: 250) { _ in false }
        XCTAssertEqual(store.sessions["a1"]?.state, .idle)
        store.sweep(now: 501) { _ in false }
        XCTAssertNil(store.sessions["a1"])
    }

    func testStepUpdateSetsToolAndErrorResultFails() {
        var store = SessionStore()
        store.apply(ev("StepUpdate", ["tool": .string("run_command"), "contextPercent": .number(12)]))
        XCTAssertEqual(store.sessions["a1"]?.state, .runningTool)
        XCTAssertEqual(store.sessions["a1"]?.currentTool, "run_command")
        store.apply(ev("Result", ["status": .string("ERROR")], ts: 200))
        XCTAssertEqual(store.sessions["a1"]?.state, .failed)
        XCTAssertEqual(store.sessions["a1"]?.cupReady, false)
    }
}

final class ParsingTests: XCTestCase {
    func testPacketRequiresAcceptanceAndJoinsModelWithEffort() throws {
        let text = "---\nid: T3\nmodel: gemini-4-argon\neffort: xhigh\nacceptance: npm test -- cart\nscope: [src/cart/**, src/api/cart.ts]\n---\n# Goal\nx"
        let packet = try Packet.parse(text)
        XCTAssertEqual(packet.modelSlug, "gemini-4-argon-xhigh")
        XCTAssertEqual(packet.scope, ["src/cart/**", "src/api/cart.ts"])
        XCTAssertThrowsError(try Packet.parse("---\nid: T4\n---\nbody")) { XCTAssertEqual($0 as? Packet.ParseError, .missing("acceptance")) }
        XCTAssertEqual(Packet.slug(model: "gemini-4-hydrogen-high", effort: "xhigh"), "gemini-4-hydrogen-high")
    }

    func testOrchestratorModelsKeepSlugWithoutEffortSuffix() throws {
        let orchestrators = [
            "gemini-pro-orchestrator",
            "gemini-pro-orchestrator-neon",
            "gemini-pro-orchestrator-argon",
        ]
        for model in orchestrators {
            for effort in ["low", "medium", "high", "xhigh", "max"] {
                XCTAssertEqual(Packet.slug(model: model, effort: effort), model)
            }

            let defaultEffortPacket = try Packet.parse("---\nid: T32\nmodel: \(model)\nacceptance: swift test\n---\n# Goal\nx")
            XCTAssertEqual(defaultEffortPacket.effort, Packet.defaultEffort)
            XCTAssertEqual(defaultEffortPacket.modelSlug, model)

            let explicitEffortPacket = try Packet.parse("---\nid: T32\nmodel: \(model)\neffort: xhigh\nacceptance: swift test\n---\n# Goal\nx")
            XCTAssertEqual(explicitEffortPacket.modelSlug, model)
        }
    }

    func testNonOrchestratorModelsAppendOrPreserveEffortSuffix() throws {
        XCTAssertEqual(Packet.slug(model: "gemini-4-hydrogen", effort: "high"), "gemini-4-hydrogen-high")
        XCTAssertEqual(Packet.slug(model: "gemini-4-argon", effort: "xhigh"), "gemini-4-argon-xhigh")
        XCTAssertEqual(Packet.slug(model: "gemini-4-neon-low", effort: "max"), "gemini-4-neon-low")

        let defaultEffortPacket = try Packet.parse("---\nid: T32\nmodel: gemini-4-hydrogen\nacceptance: swift test\n---\n# Goal\nx")
        XCTAssertEqual(defaultEffortPacket.modelSlug, "gemini-4-hydrogen-high")

        let suffixedPacket = try Packet.parse("---\nid: T32\nmodel: gemini-4-hydrogen-medium\neffort: xhigh\nacceptance: swift test\n---\n# Goal\nx")
        XCTAssertEqual(suffixedPacket.modelSlug, "gemini-4-hydrogen-medium")
    }

    func testPacketWithoutModelDefaultsToGeminiHeliumHigh() throws {
        let packet = try Packet.parse("---\nid: T55\nacceptance: swift test\n---\n# Goal\nx")
        XCTAssertEqual(packet.modelSlug, "gemini-helium-high")
    }

    func testContextWindowsSizes() {
        XCTAssertEqual(ContextWindows.size(for: "gemini-helium"), 524_288)
        XCTAssertEqual(ContextWindows.size(for: "gemini-helium-high"), 524_288)
        XCTAssertEqual(ContextWindows.size(for: "gemini-4-neon-high"), 524_288)
        XCTAssertEqual(ContextWindows.size(for: "gemini-4-carbon-high"), 1_048_576)
        XCTAssertEqual(ContextWindows.size(for: "gemini-4-hydrogen-high"), 1_048_576)
        XCTAssertNil(ContextWindows.size(for: "claude-opus-5-5-high"))
    }

    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)"), encoding: .utf8)
    }

    func testRealAgyStreamTalliesTokensToolsAndResult() throws {
        let events = try fixture("agy-stream.jsonl").split(separator: "\n").compactMap { StreamEvent(line: String($0)) }
        XCTAssertEqual(events.count, 8)
        XCTAssertEqual(events.first?.type, "init")
        XCTAssertEqual(events.compactMap(\.conversationId).first, "f0daa944-dd06-4b71-945c-eb22d86f5f85")
        XCTAssertEqual(events.compactMap(\.activeTool), ["write_file"])

        var tally = RunTally()
        events.forEach { tally.add($0) }
        let result = try XCTUnwrap(events.last)
        XCTAssertEqual(result.status, "SUCCESS")
        XCTAssertEqual(result.text, "DONE\n")
        XCTAssertEqual(result.turns, 1)
        XCTAssertEqual(tally.inputTokens, 13582)
        XCTAssertEqual(tally.outputTokens, 108)
        // Last turn: 2230 fresh input + 9298 cached, over the Gemini 4 window.
        XCTAssertEqual(try XCTUnwrap(tally.contextPercent(window: 1_048_576)), 11528.0 / 1_048_576 * 100, accuracy: 0.0001)
    }

    func testCheckpointStepsAreCounted() throws {
        var tally = RunTally()
        tally.add(try XCTUnwrap(StreamEvent(line: #"{"event":"step_update","step_update":{"conversation_id":"x","step_type":"checkpoint","state":"DONE"}}"#)))
        XCTAssertEqual(tally.checkpoints, 1)
    }

    func testRealAgyStopPayloadIsIdleNotFailed() throws {
        let payload = try JSONDecoder().decode(JSONValue.self, from: Data(fixture("agy-Stop.json").utf8))
        var store = SessionStore()
        store.apply(BridgeEvent(agent: .agy, name: "Stop", ts: 1, payload: payload))
        XCTAssertEqual(store.sessions.values.first?.state, .idle)
        XCTAssertEqual(store.sessions.values.first?.project, "ws1")
        XCTAssertEqual(store.sessions.values.first?.model, "gemini-4-hydrogen-low")
    }

    func testRealClaudeHookPayloadsDriveTheStore() throws {
        var store = SessionStore()
        for (file, name) in [("claude-PreToolUse.json", "PreToolUse"), ("claude-Stop.json", "Stop")] {
            let payload = try JSONDecoder().decode(JSONValue.self, from: Data(fixture(file).utf8))
            store.apply(BridgeEvent(agent: .claude, name: name, ts: 1, pid: 3911, payload: payload))
            if name == "PreToolUse" {
                XCTAssertEqual(store.sessions.values.first?.state, .runningTool)
                XCTAssertEqual(store.sessions.values.first?.currentTool, "Bash")
            }
        }
        XCTAssertEqual(store.sessions.values.first?.state, .idle)
        XCTAssertEqual(store.sessions.values.first?.project, "cl")
    }
}

final class RunStoreTests: XCTestCase {
    func testNextAskIdAllocatesAfterHighestValidAskId() {
        XCTAssertEqual(RunStore.nextAskId(existing: []), "A1")
        XCTAssertEqual(RunStore.nextAskId(existing: ["T1", "T2", "T10"]), "A1")
        XCTAssertEqual(RunStore.nextAskId(existing: ["A1", "A2"]), "A3")
        XCTAssertEqual(RunStore.nextAskId(existing: ["A1", "A3"]), "A4")
        XCTAssertEqual(RunStore.nextAskId(existing: ["A", "Afoo", "A0", "A-1", "A+2", "A1b", "a9"]), "A1")
        XCTAssertEqual(RunStore.nextAskId(existing: ["T4", "Afoo", "A2", "A10", "A0"]), "A11")
    }

    func testNextAskIdInDirectoryScansExistingEntries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("doppio-next-ask-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertEqual(RunStore.nextAskId(in: dir), "A1")

        for name in ["T1", "A1", "A3", "Abad"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
        XCTAssertEqual(RunStore.nextAskId(in: dir), "A4")
    }

    func testRunRecordLinkEventOmitsEmptyModelAndEffort() throws {
        let ask = RunRecord(
            task: "A1", title: "check code", parent: "c1", conversationId: "a1", model: "", effort: "",
            repo: "/work/doppio", worktree: "/work/doppio", branch: "", base: "", acceptance: "",
            agyPid: 99, runnerPid: 98, status: .running, rounds: 1, startedAt: 100, finishedAt: nil,
            contextPercent: nil, checkpoints: 0, inputTokens: 0, outputTokens: 0, reported: true
        )
        let askEvent = try XCTUnwrap(ask.linkEvent)
        XCTAssertNil(askEvent.payload["model"])
        XCTAssertNil(askEvent.payload["effort"])
        XCTAssertEqual(askEvent.payload["title"]?.string, "check code")
        XCTAssertEqual(askEvent.payload["parent"]?.string, "c1")

        var store = SessionStore()
        store.apply(askEvent)
        store.apply(BridgeEvent(
            agent: .agy,
            name: "PreInvocation",
            ts: 110,
            payload: .object(["conversationId": .string("a1"), "modelName": .string("gemini-4-neon-high")])
        ))
        XCTAssertEqual(store.sessions["a1"]?.model, "gemini-4-neon-high")

        var withModel = ask
        withModel.model = "gemini-4-neon"
        withModel.effort = "high"
        let withModelEvent = try XCTUnwrap(withModel.linkEvent)
        XCTAssertEqual(withModelEvent.payload["model"]?.string, "gemini-4-neon")
        XCTAssertEqual(withModelEvent.payload["effort"]?.string, "high")
    }
}
