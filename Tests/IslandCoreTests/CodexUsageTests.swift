import CoreGraphics
import Foundation
import XCTest
@testable import IslandCore

final class CodexUsageTests: XCTestCase {
    private func calendar(identifier: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: identifier)!
        return cal
    }

    private var utc: Calendar { calendar(identifier: "UTC") }

    private func epoch(_ iso: String) -> Double {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso) {
            return date.timeIntervalSince1970
        }
        return (try! Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(iso)).timeIntervalSince1970
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("doppio-codex-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    @discardableResult
    private func writeFile(
        root: URL,
        relativePath: String,
        lines: [String],
        modifiedAt iso: String? = nil
    ) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let content = lines.joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: url)
        if let iso {
            let date = Date(timeIntervalSince1970: epoch(iso))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        return url
    }

    private func threadSettingsLine(timestamp: String, approvalsReviewer: String) -> String {
        #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approvals_reviewer":"\#(approvalsReviewer)"}}}"#
    }

    private func tokenCountLine(
        timestamp: String,
        input: Int,
        cached: Int = 0,
        output: Int,
        fiveHour: (used: Double, resetsAt: Double)? = nil,
        sevenDay: (used: Double, resetsAt: Double)? = nil,
        limitId: String? = "codex"
    ) -> String {
        let total = input + output
        let info = """
        {"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output),"total_tokens":\(total)}}
        """
        let rateLimits: String
        if fiveHour != nil || sevenDay != nil {
            let limitIdJSON = limitId.map { "\"\($0)\"" } ?? "null"
            let primaryJSON = fiveHour.map { #"{"used_percent":\#($0.used),"window_minutes":300,"resets_at":\#($0.resetsAt)}"# } ?? "null"
            let secondaryJSON = sevenDay.map { #"{"used_percent":\#($0.used),"window_minutes":10080,"resets_at":\#($0.resetsAt)}"# } ?? "null"
            rateLimits = #"{"limit_id":\#(limitIdJSON),"primary":\#(primaryJSON),"secondary":\#(secondaryJSON)}"#
        } else {
            rateLimits = "null"
        }
        return #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":\#(info),"rate_limits":\#(rateLimits)}}"#
    }

    // Verified Codex CLI 0.177.4 schema: session_meta carries payload.id (distinct from payload.session_id on subagent threads) and token_count carries cumulative total_token_usage plus rate_limits.
    func testParsesSessionMetaAndTokenCountSchema() throws {
        let lines = [
            #"{"timestamp":"2026-12-14T10:00:00.123Z","type":"session_meta","payload":{"id":"019b1234-5678-7000-8000-000000000001","session_id":"019b0000-0000-7000-8000-000000000000","cwd":"/work/doppio","cli_version":"0.177.4"}}"#,
            #"{"timestamp":"2026-12-14T10:05:00.500Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":12000,"cached_input_tokens":9000,"cache_write_input_tokens":500,"output_tokens":800,"reasoning_output_tokens":300,"total_tokens":12800},"last_token_usage":{"input_tokens":4000,"cached_input_tokens":3000,"output_tokens":200,"reasoning_output_tokens":100,"total_tokens":4200}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":18.5,"window_minutes":300,"resets_at":1797255600},"secondary":{"used_percent":42.0,"window_minutes":10080,"resets_at":1797774000}}}}"#,
        ]
        let snapshot = CodexUsage.parse(Data((lines.joined(separator: "\n") + "\n").utf8), calendar: utc)
        XCTAssertEqual(snapshot.sessionId, "019b1234-5678-7000-8000-000000000001")
        XCTAssertEqual(snapshot.tokens(on: "2026-12-14"), 3800)
        XCTAssertEqual(snapshot.tokensByDay["2026-12-14"], 3800)
        XCTAssertEqual(
            snapshot.rateLimits,
            RateLimits(
                fiveHour: RateLimitWindow(usedPercentage: 18.5, resetsAt: 1_797_255_600),
                sevenDay: RateLimitWindow(usedPercentage: 42.0, resetsAt: 1_797_774_000)
            )
        )
        XCTAssertEqual(try XCTUnwrap(snapshot.rateLimitsAt), epoch("2026-12-14T10:05:00.500Z"), accuracy: 0.001)

        // Session ID fallback chain: payload.id -> payload.session_id -> fallback/file stem.
        let sessionIdOnly = #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"session_id":"fallback-sess-1"}}"# + "\n"
        XCTAssertEqual(CodexUsage.parse(Data(sessionIdOnly.utf8), fallbackSessionId: "stem-1", calendar: utc).sessionId, "fallback-sess-1")

        let emptyIdFallback = #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"","session_id":"fallback-sess-2"}}"# + "\n"
        XCTAssertEqual(CodexUsage.parse(Data(emptyIdFallback.utf8), fallbackSessionId: "stem-2", calendar: utc).sessionId, "fallback-sess-2")

        let noMetaLine = tokenCountLine(timestamp: "2026-12-14T10:05:00Z", input: 1500, cached: 0, output: 250) + "\n"
        XCTAssertEqual(CodexUsage.parse(Data(noMetaLine.utf8), fallbackSessionId: "stem-3", calendar: utc).sessionId, "stem-3")

        let dir = try makeTempDir()
        let rolloutURL = try writeFile(root: dir, relativePath: "rollout-2026-12-14T10-00-00-abc.jsonl", lines: [
            tokenCountLine(timestamp: "2026-12-14T10:05:00Z", input: 1500, cached: 0, output: 250),
        ])
        let fromFile = try XCTUnwrap(CodexUsage.parse(contentsOf: rolloutURL, calendar: utc))
        XCTAssertEqual(fromFile.sessionId, "rollout-2026-12-14T10-00-00-abc")
        XCTAssertEqual(fromFile.tokens(on: "2026-12-14"), 1750)
        XCTAssertNil(CodexUsage.parse(contentsOf: dir.appendingPathComponent("missing.jsonl"), calendar: utc))

        // Non-cached token calculation edge cases: missing cached_input_tokens, cached > input clamping, and total_tokens fallback.
        let noCached = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"output_tokens":250,"total_tokens":1750}}}}"# + "\n"
        XCTAssertEqual(CodexUsage.parse(Data(noCached.utf8), calendar: utc).tokens(on: "2026-12-14"), 1750)

        let clampedCached = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":400,"output_tokens":75,"total_tokens":175}}}}"# + "\n"
        XCTAssertEqual(CodexUsage.parse(Data(clampedCached.utf8), calendar: utc).tokens(on: "2026-12-14"), 75)

        let totalFallback = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":950}}}}"# + "\n"
        XCTAssertEqual(CodexUsage.parse(Data(totalFallback.utf8), calendar: utc).tokens(on: "2026-12-14"), 950)
    }

    func testRateLimitWindowMappingAndLimitIdFiltering() throws {
        // Swapped slot order: weekly in primary, 5-hour in secondary.
        let swapped = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":61.2,"window_minutes":10080,"resets_at":1797774000},"secondary":{"used_percent":12.4,"window_minutes":300,"resets_at":1797255600}}}}"# + "\n"
        XCTAssertEqual(
            CodexUsage.parse(Data(swapped.utf8), calendar: utc).rateLimits,
            RateLimits(
                fiveHour: RateLimitWindow(usedPercentage: 12.4, resetsAt: 1_797_255_600),
                sevenDay: RateLimitWindow(usedPercentage: 61.2, resetsAt: 1_797_774_000)
            )
        )

        // Missing or null secondary/primary windows.
        let onlyFiveHour = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":null,"primary":{"used_percent":25.0,"window_minutes":300,"resets_at":1797255600},"secondary":null}}}"# + "\n"
        XCTAssertEqual(
            CodexUsage.parse(Data(onlyFiveHour.utf8), calendar: utc).rateLimits,
            RateLimits(fiveHour: RateLimitWindow(usedPercentage: 25.0, resetsAt: 1_797_255_600), sevenDay: nil)
        )

        let onlyWeeklyOmittedLimitId = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"secondary":{"used_percent":80.0,"window_minutes":10080,"resets_at":1797774000}}}}"# + "\n"
        XCTAssertEqual(
            CodexUsage.parse(Data(onlyWeeklyOmittedLimitId.utf8), calendar: utc).rateLimits,
            RateLimits(fiveHour: nil, sevenDay: RateLimitWindow(usedPercentage: 80.0, resetsAt: 1_797_774_000))
        )

        // Unknown window_minutes is ignored without failing; known sibling window is kept.
        let mixedUnknownWindow = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":99.0,"window_minutes":60,"resets_at":1797240000},"secondary":{"used_percent":33.0,"window_minutes":10080,"resets_at":1797774000}}}}"# + "\n"
        XCTAssertEqual(
            CodexUsage.parse(Data(mixedUnknownWindow.utf8), calendar: utc).rateLimits,
            RateLimits(fiveHour: nil, sevenDay: RateLimitWindow(usedPercentage: 33.0, resetsAt: 1_797_774_000))
        )

        let onlyUnknownWindows = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":10.0,"window_minutes":60,"resets_at":1797240000},"secondary":{"used_percent":20.0,"window_minutes":1440,"resets_at":1797300000}}}}"# + "\n"
        XCTAssertNil(CodexUsage.parse(Data(onlyUnknownWindows.utf8), calendar: utc).rateLimits)

        let nullWindows = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":null,"secondary":null}}}"# + "\n"
        XCTAssertNil(CodexUsage.parse(Data(nullWindows.utf8), calendar: utc).rateLimits)

        // Non-codex limit_id is ignored on its own and does not overwrite an earlier accepted codex limit, nor does an earlier-timestamp event or empty-window event.
        let otherLimitOnly = #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex_bengalfox","primary":{"used_percent":91.0,"window_minutes":300,"resets_at":1797255600}}}}"# + "\n"
        XCTAssertNil(CodexUsage.parse(Data(otherLimitOnly.utf8), calendar: utc).rateLimits)

        let sequence = [
            #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":20.0,"window_minutes":300,"resets_at":1797255600}}}}"#,
            #"{"timestamp":"2026-12-14T10:10:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":null,"primary":{"used_percent":35.0,"window_minutes":300,"resets_at":1797255600},"secondary":{"used_percent":50.0,"window_minutes":10080,"resets_at":1797774000}}}}"#,
            #"{"timestamp":"2026-12-14T10:07:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":22.0,"window_minutes":300,"resets_at":1797255600}}}}"#,
            #"{"timestamp":"2026-12-14T10:15:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50,"total_tokens":550}},"rate_limits":{"limit_id":"codex_bengalfox","primary":{"used_percent":95.0,"window_minutes":300,"resets_at":1797255600}}}}"#,
            #"{"timestamp":"2026-12-14T10:20:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":null,"secondary":null}}}"#,
            #"{"timestamp":"2026-12-14T10:25:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":99.0,"window_minutes":60,"resets_at":1797255600}}}}"#,
        ]
        let parsed = CodexUsage.parse(Data((sequence.joined(separator: "\n") + "\n").utf8), calendar: utc)
        XCTAssertEqual(
            parsed.rateLimits,
            RateLimits(
                fiveHour: RateLimitWindow(usedPercentage: 35.0, resetsAt: 1_797_255_600),
                sevenDay: RateLimitWindow(usedPercentage: 50.0, resetsAt: 1_797_774_000)
            )
        )
        XCTAssertEqual(try XCTUnwrap(parsed.rateLimitsAt), epoch("2026-12-14T10:10:00Z"), accuracy: 0.001)
        XCTAssertEqual(parsed.tokens(on: "2026-12-14"), 450)
    }

    func testSkipsMalformedTruncatedUnrelatedAndNullPayloadLines() throws {
        let lines = [
            "",
            "   ",
            "not valid json at all",
            "[1, 2, 3]",
            #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"sess-resilient"}}"#,
            #"{"timestamp":"2026-12-14T10:01:00Z","type":"turn_context","payload":{"cwd":"/work/doppio"}}"#,
            #"{"timestamp":"2026-12-14T10:02:00Z","type":"response_item","payload":{"type":"message","role":"assistant"}}"#,
            #"{"timestamp":"2026-12-14T10:03:00Z","type":"event_msg","payload":{"type":"agent_message","message":"hello"}}"#,
            #"{"timestamp":"2026-12-14T10:04:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":14.0,"window_minutes":300,"resets_at":1797255600},"secondary":null}}}"#,
            #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":400,"output_tokens":150,"total_tokens":1150}},"rate_limits":null}}"#,
            #"{"timestamp":"2026-12-14T10:06:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":null}}"#,
            #"{"timestamp":"not-a-timestamp","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":99999,"cached_input_tokens":0,"output_tokens":0,"total_tokens":99999}},"rate_limits":null}}"#,
            #"{"timestamp":"2026-12-14T10:08:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1800,"cached_input_tokens":700,"output_tokens":200,"total_tokens":2000}},"rate_limits":null}}"#,
            #"{"timestamp":"2026-12-14T10:10:00Z","type":"event_msg","payload":{"type":"token_co"#,
        ]
        // Deliberately no trailing newline so the final line is a truncated in-flight write.
        let snapshot = CodexUsage.parse(Data(lines.joined(separator: "\n").utf8), calendar: utc)
        XCTAssertEqual(snapshot.sessionId, "sess-resilient")
        XCTAssertEqual(snapshot.tokens(on: "2026-12-14"), 1300)
        XCTAssertEqual(
            snapshot.rateLimits,
            RateLimits(fiveHour: RateLimitWindow(usedPercentage: 14.0, resetsAt: 1_797_255_600), sevenDay: nil)
        )
        XCTAssertEqual(try XCTUnwrap(snapshot.rateLimitsAt), epoch("2026-12-14T10:04:00Z"), accuracy: 0.001)
    }

    func testTimezoneSensitiveLocalDayBucketing() {
        let lines = [
            tokenCountLine(timestamp: "2026-12-14T03:00:00Z", input: 800, cached: 400, output: 100),
            tokenCountLine(timestamp: "2026-12-14T20:00:00Z", input: 2000, cached: 1000, output: 200),
        ]
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)

        let utcSnapshot = CodexUsage.parse(data, calendar: utc)
        XCTAssertEqual(utcSnapshot.tokens(on: "2026-12-13"), 0)
        XCTAssertEqual(utcSnapshot.tokens(on: "2026-12-14"), 1200)
        XCTAssertEqual(utcSnapshot.tokens(on: "2026-12-15"), 0)

        // Asia/Jakarta is UTC+7: 03:00Z is Dec 14 10:00, 20:00Z is Dec 15 03:00.
        let jakartaSnapshot = CodexUsage.parse(data, calendar: calendar(identifier: "Asia/Jakarta"))
        XCTAssertEqual(jakartaSnapshot.tokens(on: "2026-12-14"), 500)
        XCTAssertEqual(jakartaSnapshot.tokens(on: "2026-12-15"), 700)

        // America/Los_Angeles in December is UTC-8: 03:00Z is Dec 13 19:00, 20:00Z is Dec 14 12:00.
        let laSnapshot = CodexUsage.parse(data, calendar: calendar(identifier: "America/Los_Angeles"))
        XCTAssertEqual(laSnapshot.tokens(on: "2026-12-13"), 500)
        XCTAssertEqual(laSnapshot.tokens(on: "2026-12-14"), 700)

        // Non-Z ISO-8601 offset timestamp: 2026-12-14T23:30:00-05:00 is Dec 15 in UTC and Dec 14 in America/New_York.
        let offsetData = Data((tokenCountLine(timestamp: "2026-12-14T23:30:00-05:00", input: 300, cached: 0, output: 50) + "\n").utf8)
        XCTAssertEqual(CodexUsage.parse(offsetData, calendar: utc).tokens(on: "2026-12-15"), 350)
        XCTAssertEqual(CodexUsage.parse(offsetData, calendar: utc).tokens(on: "2026-12-14"), 0)
        XCTAssertEqual(CodexUsage.parse(offsetData, calendar: calendar(identifier: "America/New_York")).tokens(on: "2026-12-14"), 350)
        XCTAssertEqual(CodexUsage.parse(offsetData, calendar: calendar(identifier: "America/New_York")).tokens(on: "2026-12-15"), 0)
    }

    func testMidnightSpanningSessionComputesPerDayDeltas() {
        let lines = [
            tokenCountLine(timestamp: "2026-12-13T23:50:00Z", input: 2000, cached: 1200, output: 200),  // cumulative 1000
            tokenCountLine(timestamp: "2026-12-13T23:55:00Z", input: 5000, cached: 3000, output: 500),  // cumulative 2500
            tokenCountLine(timestamp: "2026-12-13T23:58:00Z", input: 5000, cached: 3000, output: 500),  // duplicate 2500
            tokenCountLine(timestamp: "2026-12-14T00:05:00Z", input: 6500, cached: 4100, output: 700),  // cumulative 3100
            tokenCountLine(timestamp: "2026-12-14T00:20:00Z", input: 9000, cached: 6000, output: 1000), // cumulative 4000
            tokenCountLine(timestamp: "2026-12-15T00:02:00Z", input: 8500, cached: 5500, output: 900),  // regression 3900 -> clamped to 0
            tokenCountLine(timestamp: "2026-12-16T01:00:00Z", input: 10500, cached: 7000, output: 1100), // cumulative 4600 -> 4600 - 4000 = 600
        ]
        let snapshot = CodexUsage.parse(Data((lines.joined(separator: "\n") + "\n").utf8), calendar: utc)
        XCTAssertEqual(snapshot.tokens(on: "2026-12-12"), 0)
        XCTAssertEqual(snapshot.tokens(on: "2026-12-13"), 2500)
        XCTAssertEqual(snapshot.tokens(on: "2026-12-14"), 1500)
        XCTAssertEqual(snapshot.tokens(on: "2026-12-15"), 0)
        XCTAssertEqual(snapshot.tokens(on: "2026-12-16"), 600)
    }

    func testScanRecursivelyAggregatesDayTokensAndLatestRateLimitsAcrossDays() throws {
        let expectedDefaultRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
            .standardizedFileURL
        XCTAssertEqual(CodexUsage.defaultSessionsRoot.standardizedFileURL, expectedDefaultRoot)

        let dir = try makeTempDir()
        let missing = dir.appendingPathComponent("does-not-exist", isDirectory: true)
        let missingResult = CodexUsage.scan(sessionsRoot: missing, day: "2026-12-14", calendar: utc)
        XCTAssertNil(missingResult.rateLimits)
        XCTAssertTrue(missingResult.tokensBySession.isEmpty)

        let emptyRoot = dir.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyRoot, withIntermediateDirectories: true)
        let emptyResult = CodexUsage.scan(sessionsRoot: emptyRoot, day: "2026-12-14", calendar: utc)
        XCTAssertNil(emptyResult.rateLimits)
        XCTAssertTrue(emptyResult.tokensBySession.isEmpty)

        let root = dir.appendingPathComponent("sessions", isDirectory: true)

        // Earlier day rollout with older mtime.
        try writeFile(
            root: root,
            relativePath: "2026/12/12/rollout-old.jsonl",
            lines: [
                #"{"timestamp":"2026-12-12T18:00:00Z","type":"session_meta","payload":{"id":"sess-old"}}"#,
                tokenCountLine(
                    timestamp: "2026-12-12T18:00:00Z",
                    input: 1000, cached: 200, output: 100,
                    fiveHour: (10, 1_797_110_000),
                    sevenDay: (20, 1_797_700_000)
                ),
            ],
            modifiedAt: "2026-12-12T18:00:00Z"
        )

        // Overnight rollout stored in yesterday's directory but modified after midnight on 2026-12-14.
        try writeFile(
            root: root,
            relativePath: "2026/12/13/rollout-overnight.jsonl",
            lines: [
                #"{"timestamp":"2026-12-13T23:50:00Z","type":"session_meta","payload":{"id":"sess-overnight"}}"#,
                tokenCountLine(timestamp: "2026-12-13T23:50:00Z", input: 3000, cached: 1200, output: 200),
                tokenCountLine(
                    timestamp: "2026-12-14T00:15:00Z",
                    input: 5000, cached: 2000, output: 500,
                    fiveHour: (25, 1_797_240_000),
                    sevenDay: (30, 1_797_770_000)
                ),
            ],
            modifiedAt: "2026-12-14T00:15:00Z"
        )

        // Today's rollout with the latest token_count event timestamp (11:00Z).
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-a.jsonl",
            lines: [
                #"{"timestamp":"2026-12-14T10:30:00Z","type":"session_meta","payload":{"id":"sess-a"}}"#,
                tokenCountLine(
                    timestamp: "2026-12-14T11:00:00Z",
                    input: 2000, cached: 1000, output: 200,
                    fiveHour: (55, 1_797_255_600),
                    sevenDay: (70, 1_797_774_000)
                ),
            ],
            modifiedAt: "2026-12-14T11:00:00Z"
        )

        // Later filename and newer file mtime (12:00Z), but older token_count event timestamp (09:00Z); rollout-a must win for rate_limits.
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-b.jsonl",
            lines: [
                #"{"timestamp":"2026-12-14T09:00:00Z","type":"session_meta","payload":{"id":"sess-b"}}"#,
                tokenCountLine(
                    timestamp: "2026-12-14T09:00:00Z",
                    input: 1000, cached: 300, output: 100,
                    fiveHour: (33, 1_797_250_000),
                    sevenDay: (44, 1_797_771_000)
                ),
            ],
            modifiedAt: "2026-12-14T12:00:00Z"
        )

        // Subagent rollout shares parent payload.session_id ("sess-a") but has its own payload.id ("subagent-1").
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-subagent.jsonl",
            lines: [
                #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"subagent-1","session_id":"sess-a"}}"#,
                tokenCountLine(timestamp: "2026-12-14T10:00:00Z", input: 500, cached: 200, output: 100),
            ],
            modifiedAt: "2026-12-14T10:00:00Z"
        )

        // Rollout with no session_meta falls back to file stem.
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-no-meta.jsonl",
            lines: [
                tokenCountLine(timestamp: "2026-12-14T08:00:00Z", input: 400, cached: 150, output: 50),
            ],
            modifiedAt: "2026-12-14T08:00:00Z"
        )

        // Non-JSONL file should be ignored.
        try writeFile(
            root: root,
            relativePath: "2026/12/14/ignore-me.txt",
            lines: [
                #"{"timestamp":"2026-12-14T13:00:00Z","type":"session_meta","payload":{"id":"ignored-txt"}}"#,
                tokenCountLine(
                    timestamp: "2026-12-14T13:00:00Z",
                    input: 9000, cached: 0, output: 1000,
                    fiveHour: (99, 1_797_299_999),
                    sevenDay: (99, 1_797_799_999)
                ),
            ],
            modifiedAt: "2026-12-14T13:00:00Z"
        )

        let expectedLatestLimits = RateLimits(
            fiveHour: RateLimitWindow(usedPercentage: 55, resetsAt: 1_797_255_600),
            sevenDay: RateLimitWindow(usedPercentage: 70, resetsAt: 1_797_774_000)
        )

        let todayScan = CodexUsage.scan(sessionsRoot: root, day: "2026-12-14", calendar: utc)
        XCTAssertEqual(todayScan.rateLimits, expectedLatestLimits)
        XCTAssertEqual(
            todayScan.tokensBySession,
            [
                "sess-overnight": 1500,
                "sess-a": 1200,
                "sess-b": 800,
                "subagent-1": 400,
                "rollout-no-meta": 300,
            ]
        )

        // On a later day with no new sessions, weekly/5-hour rate_limits from earlier days still appear while day tokens stay empty.
        let nextDayScan = CodexUsage.scan(sessionsRoot: root, day: "2026-12-15", calendar: utc)
        XCTAssertEqual(nextDayScan.rateLimits, expectedLatestLimits)
        XCTAssertTrue(nextDayScan.tokensBySession.isEmpty)
    }

    func testScanReparsesOnlyFilesThatChanged() throws {
        let root = try makeTempDir()
        func write(input: Int, modifiedAt: String) throws {
            try writeFile(
                root: root,
                relativePath: "2026/12/14/rollout-a.jsonl",
                lines: [tokenCountLine(timestamp: "2026-12-14T10:00:00Z", input: input, output: 0)],
                modifiedAt: modifiedAt
            )
        }
        func scan(_ cache: [String: CodexUsage.CachedSnapshot], calendar: Calendar) -> (tokens: Int?, cache: [String: CodexUsage.CachedSnapshot]) {
            let result = CodexUsage.scan(sessionsRoot: root, day: "2026-12-14", calendar: calendar, cache: cache)
            return (result.tokensBySession["rollout-a"], result.cache)
        }

        try write(input: 1000, modifiedAt: "2026-12-14T10:00:00Z")
        let first = scan([:], calendar: utc)
        XCTAssertEqual(first.tokens, 1000)

        // Same size and date with different content: the old count proves the file was not read again.
        try write(input: 2000, modifiedAt: "2026-12-14T10:00:00Z")
        XCTAssertEqual(scan(first.cache, calendar: utc).tokens, 1000)
        // 10:00 UTC is already Dec 15 on Kiritimati, so a cached UTC day split must not be reused.
        XCTAssertNil(scan(first.cache, calendar: calendar(identifier: "Pacific/Kiritimati")).tokens)

        try write(input: 2000, modifiedAt: "2026-12-14T10:00:30Z")
        XCTAssertEqual(scan(first.cache, calendar: utc).tokens, 2000)

        try write(input: 30000, modifiedAt: "2026-12-14T10:00:00Z")
        XCTAssertEqual(scan(first.cache, calendar: utc).tokens, 30000)
    }

    func testScanOutputFeedsDailyTotalsSetCodexWithoutDoubleCounting() throws {
        let root = try makeTempDir()
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-builder-1.jsonl",
            lines: [
                #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"019b-builder-thread"}}"#,
                tokenCountLine(timestamp: "2026-12-14T10:05:00Z", input: 2000, cached: 700, output: 200), // 1500
            ],
            modifiedAt: "2026-12-14T10:05:00Z"
        )
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-builder-2.jsonl",
            lines: [
                #"{"timestamp":"2026-12-14T10:10:00Z","type":"session_meta","payload":{"id":"019b-builder-higher"}}"#,
                tokenCountLine(timestamp: "2026-12-14T10:15:00Z", input: 2500, cached: 1000, output: 300), // 1800
            ],
            modifiedAt: "2026-12-14T10:15:00Z"
        )
        try writeFile(
            root: root,
            relativePath: "2026/12/14/rollout-standalone.jsonl",
            lines: [
                #"{"timestamp":"2026-12-14T11:00:00Z","type":"session_meta","payload":{"id":"019b-standalone-thread"}}"#,
                tokenCountLine(timestamp: "2026-12-14T11:05:00Z", input: 1000, cached: 300, output: 100), // 800
            ],
            modifiedAt: "2026-12-14T11:05:00Z"
        )

        var totals = DailyTotals(day: "2026-12-14")
        totals.setCodex(sessionId: "019b-builder-thread", tokens: 1200, day: "2026-12-14")
        totals.setCodex(sessionId: "019b-builder-higher", tokens: 2000, day: "2026-12-14")

        let firstScan = CodexUsage.scan(sessionsRoot: root, day: "2026-12-14", calendar: utc)
        for (sessionId, tokens) in firstScan.tokensBySession {
            totals.setCodex(sessionId: sessionId, tokens: tokens, day: "2026-12-14")
        }
        XCTAssertEqual(totals.codexTokens, 4300)

        let afterFirstScan = totals
        let secondScan = CodexUsage.scan(sessionsRoot: root, day: "2026-12-14", calendar: utc)
        for (sessionId, tokens) in secondScan.tokensBySession {
            totals.setCodex(sessionId: sessionId, tokens: tokens, day: "2026-12-14")
        }
        XCTAssertEqual(totals, afterFirstScan)
        XCTAssertEqual(totals.codexTokens, 4300)
    }

    func testUsageLayoutIncludesCodexSectionAndBarsWhenOpen() {
        XCTAssertEqual(UsageLayout.make(open: false, claudeBars: 2, agyBars: 2, codexBars: 2), UsageLayout(sections: 1, bars: 0))
        XCTAssertEqual(UsageLayout.make(open: true, claudeBars: 2, agyBars: 1), UsageLayout(sections: 2, bars: 3))
        XCTAssertEqual(UsageLayout.make(open: true, claudeBars: 2, agyBars: 2, codexBars: 0), UsageLayout(sections: 2, bars: 4))
        XCTAssertEqual(UsageLayout.make(open: true, claudeBars: 0, agyBars: 0, codexBars: 1), UsageLayout(sections: 2, bars: 1))
        XCTAssertEqual(UsageLayout.make(open: true, claudeBars: 2, agyBars: 0, codexBars: 2), UsageLayout(sections: 2, bars: 4))
        XCTAssertEqual(UsageLayout.make(open: true, claudeBars: 2, agyBars: 2, codexBars: 2), UsageLayout(sections: 3, bars: 6))

        XCTAssertEqual(IslandGeometry.usageSectionHeight, 22)
        XCTAssertEqual(IslandGeometry.usageBarHeight, 18)
        let layout = UsageLayout.make(open: true, claudeBars: 2, agyBars: 2, codexBars: 2)
        XCTAssertEqual(
            IslandGeometry.shapeSize(mode: .expanded, notch: CGSize(width: 185, height: 32), rowCount: 2, usage: layout).height,
            348
        )
    }

    func testApprovalsReviewerLastValidSettingWins() throws {
        XCTAssertEqual(CodexApprovalsReviewer.user.rawValue, "user")
        XCTAssertEqual(CodexApprovalsReviewer.autoReview.rawValue, "auto_review")

        let userToAuto = [
            threadSettingsLine(timestamp: "2026-12-14T10:00:00Z", approvalsReviewer: "user"),
            threadSettingsLine(timestamp: "2026-12-14T10:05:00Z", approvalsReviewer: "auto_review"),
        ]
        XCTAssertEqual(
            CodexUsage.approvalsReviewer(Data((userToAuto.joined(separator: "\n") + "\n").utf8)),
            .autoReview
        )

        let autoToUser = [
            threadSettingsLine(timestamp: "2026-12-14T10:00:00Z", approvalsReviewer: "auto_review"),
            threadSettingsLine(timestamp: "2026-12-14T10:05:00Z", approvalsReviewer: "user"),
        ]
        XCTAssertEqual(
            CodexUsage.approvalsReviewer(Data((autoToUser.joined(separator: "\n") + "\n").utf8)),
            .user
        )

        let withExtraSettings = #"{"timestamp":"2026-12-14T10:06:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approval_policy":"on-request","approvals_reviewer":"auto_review","sandbox_policy":"workspace-write"}}}"#
        XCTAssertEqual(CodexUsage.approvalsReviewer(Data(withExtraSettings.utf8)), .autoReview)

        let dir = try makeTempDir()
        let autoFile = try writeFile(root: dir, relativePath: "auto.jsonl", lines: userToAuto)
        XCTAssertEqual(CodexUsage.approvalsReviewer(contentsOf: autoFile), .autoReview)

        let userFile = try writeFile(root: dir, relativePath: "user.jsonl", lines: autoToUser)
        XCTAssertEqual(CodexUsage.approvalsReviewer(contentsOf: userFile), .user)
    }

    func testApprovalsReviewerDefaultsToUserWhenMissingOrUnreadable() throws {
        XCTAssertEqual(CodexUsage.approvalsReviewer(Data()), .user)

        let unrelatedOnly = [
            #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"sess-1"}}"#,
            tokenCountLine(timestamp: "2026-12-14T10:05:00Z", input: 500, cached: 100, output: 50),
        ]
        XCTAssertEqual(
            CodexUsage.approvalsReviewer(Data((unrelatedOnly.joined(separator: "\n") + "\n").utf8)),
            .user
        )

        let unrecognizedOnly = #"{"timestamp":"2026-12-14T10:00:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approvals_reviewer":"guardian"}}}"# + "\n"
        XCTAssertEqual(CodexUsage.approvalsReviewer(Data(unrecognizedOnly.utf8)), .user)

        let dir = try makeTempDir()
        XCTAssertEqual(CodexUsage.approvalsReviewer(contentsOf: dir.appendingPathComponent("missing.jsonl")), .user)
        XCTAssertEqual(CodexUsage.approvalsReviewer(contentsOf: dir), .user)
    }

    func testApprovalsReviewerSkipsMalformedTruncatedAndUnrelatedLines() {
        let lines = [
            "",
            "   ",
            "not valid json at all",
            "[1, 2, 3]",
            #"{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"sess-resilient"}}"#,
            #"{"timestamp":"2026-12-14T10:01:00Z","type":"turn_context","payload":{"cwd":"/work/doppio"}}"#,
            #"{"timestamp":"2026-12-14T10:02:00Z","type":"event_msg","payload":{"type":"agent_message","message":"hello"}}"#,
            threadSettingsLine(timestamp: "2026-12-14T10:03:00Z", approvalsReviewer: "auto_review"),
            "",
            "   ",
            "{broken json",
            #"{"timestamp":"2026-12-14T10:04:00Z","type":"turn_context","payload":{"type":"thread_settings_applied","thread_settings":{"approvals_reviewer":"user"}}}"#,
            #"{"timestamp":"2026-12-14T10:05:00Z","type":"event_msg","payload":{"type":"other_event","thread_settings":{"approvals_reviewer":"user"}}}"#,
            #"{"timestamp":"2026-12-14T10:06:00Z","type":"event_msg","payload":{"type":"thread_settings_applied"}}"#,
            #"{"timestamp":"2026-12-14T10:07:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{}}}"#,
            #"{"timestamp":"2026-12-14T10:08:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approvals_reviewer":null}}}"#,
            #"{"timestamp":"2026-12-14T10:09:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approvals_reviewer":"unknown"}}}"#,
            #"{"timestamp":"2026-12-14T10:10:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approvals_reviewer":"us"#,
        ]
        XCTAssertEqual(CodexUsage.approvalsReviewer(Data(lines.joined(separator: "\n").utf8)), .autoReview)
    }
}
