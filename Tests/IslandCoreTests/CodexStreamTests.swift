import XCTest
@testable import IslandCore

final class CodexStreamTests: XCTestCase {
    func testPacketBackendDetectsCodexAndPreservesAgyModels() {
        for model in ["codex", "CODEX", "codex/gpt-5.4", "Codex/gpt-5.4", "codex/", "gpt-5.3-codex", "GPT-5.3-CODEX", "gpt-5.3-codex-mini"] {
            XCTAssertEqual(Packet.backend(for: model).rawValue, "codex", "expected codex backend for \(model)")
        }
        for model in ["gpt-oss-120b-medium", "gemini-4-hydrogen", "gemini-4-neon-high", "gemini-pro-orchestrator-neon", "claude-opus-5-5", "claude-sonnet-5-5-high", ""] {
            XCTAssertEqual(Packet.backend(for: model), .agy, "expected agy backend for \(model)")
        }
    }

    func testPacketCodexModelExtractsOptionalModelFlag() {
        XCTAssertNil(Packet.codexModel(for: "codex"))
        XCTAssertNil(Packet.codexModel(for: "CODEX"))
        XCTAssertNil(Packet.codexModel(for: "codex/"))
        XCTAssertEqual(Packet.codexModel(for: "codex/gpt-5.4"), "gpt-5.4")
        XCTAssertEqual(Packet.codexModel(for: "Codex/gpt-5.4"), "gpt-5.4")
        XCTAssertEqual(Packet.codexModel(for: "gpt-5.3-codex"), "gpt-5.3-codex")
        XCTAssertEqual(Packet.codexModel(for: "GPT-5.3-CODEX"), "GPT-5.3-CODEX")
        XCTAssertNil(Packet.codexModel(for: "gpt-oss-120b-medium"))
        XCTAssertNil(Packet.codexModel(for: "gemini-4-hydrogen"))
        XCTAssertNil(Packet.codexModel(for: "claude-opus-5-5"))
    }

    func testPacketSlugLeavesCodexModelsUnchanged() throws {
        XCTAssertEqual(Packet.slug(model: "codex", effort: "high"), "codex")
        XCTAssertEqual(Packet.slug(model: "codex/gpt-5.4", effort: "high"), "codex/gpt-5.4")
        XCTAssertEqual(Packet.slug(model: "gpt-5.3-codex", effort: "xhigh"), "gpt-5.3-codex")

        let packet = try Packet.parse("---\nid: T41\nmodel: codex/gpt-5.4\neffort: xhigh\nacceptance: swift test\n---\n# Goal\nx")
        XCTAssertEqual(packet.modelSlug, "codex/gpt-5.4")

        XCTAssertEqual(Packet.slug(model: "gpt-oss-120b-medium", effort: "high"), "gpt-oss-120b-medium")
        XCTAssertEqual(Packet.slug(model: "gemini-4-hydrogen", effort: "high"), "gemini-4-hydrogen-high")
        XCTAssertEqual(Packet.slug(model: "claude-sonnet-5-5", effort: "high"), "claude-sonnet-5-5-high")
    }

    func testRunRecordDecodesLegacyJsonWithoutAgentField() throws {
        let agyJSON = """
        {
          "acceptance": "swift test",
          "base": "abc123",
          "branch": "agy/T1",
          "checkpoints": 0,
          "conversationId": "conv-agy-1",
          "effort": "high",
          "inputTokens": 120,
          "model": "gemini-4-hydrogen",
          "outputTokens": 45,
          "repo": "/work/doppio",
          "reported": false,
          "rounds": 1,
          "startedAt": 100,
          "status": "running",
          "task": "T1",
          "worktree": "/work/doppio-T1"
        }
        """
        let agyRecord = try JSONDecoder().decode(RunRecord.self, from: Data(agyJSON.utf8))
        XCTAssertNil(agyRecord.agent)
        XCTAssertEqual(agyRecord.effectiveAgent, .agy)
        XCTAssertEqual(agyRecord.linkEvent?.agent, .agy)

        let codexJSON = """
        {
          "acceptance": "swift test",
          "base": "abc123",
          "branch": "agy/T41",
          "checkpoints": 0,
          "conversationId": "0199a213-81c0-7800-8aa1-bbab2a035a53",
          "effort": "high",
          "inputTokens": 0,
          "model": "gpt-5.3-codex",
          "outputTokens": 0,
          "repo": "/work/doppio",
          "reported": false,
          "rounds": 1,
          "startedAt": 100,
          "status": "running",
          "task": "T41",
          "worktree": "/work/doppio-T41"
        }
        """
        let codexRecord = try JSONDecoder().decode(RunRecord.self, from: Data(codexJSON.utf8))
        XCTAssertNil(codexRecord.agent)
        XCTAssertEqual(codexRecord.effectiveAgent.rawValue, "codex")
        XCTAssertEqual(codexRecord.linkEvent?.agent.rawValue, "codex")
    }

    func testRunRecordLinkEventUsesCodexAgentForCodexRuns() throws {
        let inferred = RunRecord(
            task: "T41", title: "codex backend", parent: "c1",
            conversationId: "0199a213-81c0-7800-8aa1-bbab2a035a53",
            model: "codex/gpt-5.4", effort: "high", repo: "/work/doppio",
            worktree: "/work/doppio-T41", branch: "agy/T41", base: "abc123",
            acceptance: "swift test", agyPid: 4242, runnerPid: 4241,
            status: .running, rounds: 1, startedAt: 100, finishedAt: nil,
            contextPercent: nil, checkpoints: 0, inputTokens: 0, outputTokens: 0,
            reported: false
        )
        XCTAssertNil(inferred.agent)
        XCTAssertEqual(inferred.effectiveAgent.rawValue, "codex")

        let link = try XCTUnwrap(inferred.linkEvent)
        XCTAssertEqual(link.agent.rawValue, "codex")
        XCTAssertEqual(link.name, "link")
        XCTAssertEqual(link.payload["conversationId"]?.string, "0199a213-81c0-7800-8aa1-bbab2a035a53")
        XCTAssertEqual(link.payload["task"]?.string, "T41")
        XCTAssertEqual(link.payload["model"]?.string, "codex/gpt-5.4")

        let explicitJSON = """
        {
          "acceptance": "swift test",
          "agent": "codex",
          "base": "abc123",
          "branch": "agy/T41",
          "checkpoints": 0,
          "conversationId": "thread-explicit-1",
          "effort": "high",
          "inputTokens": 0,
          "model": "gpt-5.4",
          "outputTokens": 0,
          "repo": "/work/doppio",
          "reported": false,
          "rounds": 1,
          "startedAt": 100,
          "status": "running",
          "task": "T41",
          "worktree": "/work/doppio-T41"
        }
        """
        let explicit = try JSONDecoder().decode(RunRecord.self, from: Data(explicitJSON.utf8))
        XCTAssertEqual(explicit.agent?.rawValue, "codex")
        XCTAssertEqual(explicit.effectiveAgent.rawValue, "codex")
        XCTAssertEqual(explicit.linkEvent?.agent.rawValue, "codex")
    }

    func testCodexStreamExtractsThreadId() throws {
        let started = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"thread.started","thread_id":"0199a213-81c0-7800-8aa1-bbab2a035a53"}"#))
        XCTAssertEqual(started.type, "thread.started")
        XCTAssertEqual(started.threadId, "0199a213-81c0-7800-8aa1-bbab2a035a53")

        var tally = CodexRunTally()
        tally.add(started)
        tally.add(try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.started"}"#)))
        XCTAssertEqual(tally.threadId, "0199a213-81c0-7800-8aa1-bbab2a035a53")
    }

    func testCodexStreamTracksActiveToolItems() throws {
        let cmdStarted = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"swift test","aggregated_output":"","status":"in_progress"}}"#))
        XCTAssertEqual(cmdStarted.itemType, "command_execution")
        XCTAssertEqual(cmdStarted.activeTool, "command_execution")

        let cmdUpdated = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.updated","item":{"id":"item_1","type":"command_execution","command":"swift test","aggregated_output":"building...","status":"in_progress"}}"#))
        XCTAssertEqual(cmdUpdated.activeTool, "command_execution")

        let cmdDone = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"swift test","aggregated_output":"ok","exit_code":0,"status":"completed"}}"#))
        XCTAssertNil(cmdDone.activeTool)

        let fileStarted = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.started","item":{"id":"item_2","type":"file_change","changes":[{"path":"Sources/IslandCore/CodexStream.swift","kind":"add"}],"status":"in_progress"}}"#))
        XCTAssertEqual(fileStarted.itemType, "file_change")
        XCTAssertEqual(fileStarted.activeTool, "file_change")

        let fileDone = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_2","type":"file_change","changes":[{"path":"Sources/IslandCore/CodexStream.swift","kind":"add"}],"status":"completed"}}"#))
        XCTAssertNil(fileDone.activeTool)

        let mcpStarted = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.started","item":{"id":"item_3","type":"mcp_tool_call","server":"docs","tool":"search_docs","arguments":{"q":"codex"},"status":"in_progress"}}"#))
        XCTAssertEqual(mcpStarted.itemType, "mcp_tool_call")
        XCTAssertEqual(mcpStarted.activeTool, "search_docs")

        let mcpUnnamed = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.started","item":{"id":"item_4","type":"mcp_tool_call","server":"docs","status":"in_progress"}}"#))
        XCTAssertEqual(mcpUnnamed.activeTool, "mcp_tool_call")

        let mcpDone = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_3","type":"mcp_tool_call","server":"docs","tool":"search_docs","status":"completed"}}"#))
        XCTAssertNil(mcpDone.activeTool)

        let reasoning = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.started","item":{"id":"item_0","type":"reasoning","text":"Checking tests"}}"#))
        XCTAssertNil(reasoning.activeTool)

        let message = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.started","item":{"id":"item_5","type":"agent_message","text":""}}"#))
        XCTAssertNil(message.activeTool)
    }

    func testCodexStreamExtractsAssistantMessagesIgnoringReasoning() throws {
        let first = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"Initial plan"}}"#))
        let reasoning = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_2","type":"reasoning","text":"Internal thought"}}"#))
        let final = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"All tests pass."}}"#))

        XCTAssertEqual(first.text, "Initial plan")
        XCTAssertNil(reasoning.text)
        XCTAssertEqual(final.text, "All tests pass.")

        var tally = CodexRunTally()
        tally.add(first)
        tally.add(reasoning)
        XCTAssertEqual(tally.lastMessage, "Initial plan")
        tally.add(final)
        XCTAssertEqual(tally.lastMessage, "All tests pass.")
    }

    func testCodexStreamDetectsTurnFailedAndErrorEvents() throws {
        let turnFailed = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.failed","error":{"message":"rate limit exceeded"}}"#))
        XCTAssertTrue(turnFailed.isFailure)
        XCTAssertEqual(turnFailed.errorMessage, "rate limit exceeded")

        var failedTally = CodexRunTally()
        failedTally.add(turnFailed)
        XCTAssertTrue(failedTally.failed)
        XCTAssertEqual(failedTally.errorMessage, "rate limit exceeded")

        let streamError = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"error","message":"stream disconnected"}"#))
        XCTAssertTrue(streamError.isFailure)
        XCTAssertEqual(streamError.errorMessage, "stream disconnected")

        var errorTally = CodexRunTally()
        errorTally.add(streamError)
        XCTAssertTrue(errorTally.failed)
        XCTAssertEqual(errorTally.errorMessage, "stream disconnected")

        // A failing shell command inside a turn does not fail the run when the turn recovers and completes.
        let failedCmd = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"swift test","aggregated_output":"fail","exit_code":1,"status":"failed"}}"#))
        let completedTurn = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.completed","usage":{"input_tokens":500,"cached_input_tokens":0,"output_tokens":50}}"#))
        XCTAssertFalse(failedCmd.isFailure)
        var recoveredTally = CodexRunTally()
        recoveredTally.add(failedCmd)
        recoveredTally.add(completedTurn)
        XCTAssertFalse(recoveredTally.failed)
        XCTAssertNil(recoveredTally.errorMessage)
    }

    func testCodexStreamSkipsMalformedAndUnrecognizedLines() {
        for bad in ["", "   ", "WARNING: non-json output", "{truncated", "[1, 2, 3]", #"{"foo":"bar"}"#] {
            XCTAssertNil(CodexStreamEvent(line: bad), "expected nil for \(bad)")
        }

        let lines = [
            "WARNING: startup notice",
            #"{"type":"thread.started","thread_id":"thread-mixed-1"}"#,
            "{not valid json",
            #"{"type":"unknown.future.event","payload":{"nested":true}}"#,
            #"{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"Done."}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":400,"cached_input_tokens":100,"output_tokens":25}}"#,
        ]
        var tally = CodexRunTally()
        for line in lines {
            if let event = CodexStreamEvent(line: line) {
                tally.add(event)
            }
        }
        XCTAssertEqual(tally.threadId, "thread-mixed-1")
        XCTAssertEqual(tally.lastMessage, "Done.")
        XCTAssertEqual(tally.turns, 1)
        XCTAssertEqual(tally.inputTokens, 300)
        XCTAssertEqual(tally.outputTokens, 25)
        XCTAssertFalse(tally.failed)
    }

    // Codex input_tokens includes cached_input_tokens; Doppio counts non-cached input tokens so multi-turn cache reads do not inflate totals.
    func testCodexRunTallySumsMultiTurnUsageExcludingCachedInput() throws {
        let turn1 = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.completed","usage":{"input_tokens":10000,"cached_input_tokens":7000,"output_tokens":250}}"#))
        XCTAssertEqual(turn1.inputTokens, 10000)
        XCTAssertEqual(turn1.cachedInputTokens, 7000)
        XCTAssertEqual(turn1.outputTokens, 250)

        let turn2 = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.completed","usage":{"input_tokens":14000,"cached_input_tokens":11500,"output_tokens":400}}"#))
        let turn3 = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.completed","usage":{"input_tokens":500,"output_tokens":50}}"#))
        XCTAssertNil(turn3.cachedInputTokens)

        var tally = CodexRunTally()
        tally.add(turn1)
        tally.add(turn2)
        tally.add(turn3)
        XCTAssertEqual(tally.turns, 3)
        XCTAssertEqual(tally.inputTokens, 6000)
        XCTAssertEqual(tally.cachedInputTokens, 18500)
        XCTAssertEqual(tally.outputTokens, 700)

        let clamped = try XCTUnwrap(CodexStreamEvent(line: #"{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":200,"output_tokens":10}}"#))
        tally.add(clamped)
        XCTAssertEqual(tally.turns, 4)
        XCTAssertEqual(tally.inputTokens, 6000)
        XCTAssertEqual(tally.outputTokens, 710)
    }
}
