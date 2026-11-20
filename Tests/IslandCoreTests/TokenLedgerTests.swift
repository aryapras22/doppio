import XCTest
@testable import IslandCore

final class TokenLedgerTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private var jakarta: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Jakarta")!
        return calendar
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("token-ledger-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func assistantLine(
        id: String,
        timestamp: String,
        input: Int,
        cacheCreation: Int = 0,
        cacheRead: Int = 0,
        output: Int
    ) -> String {
        #"{"type":"assistant","timestamp":"\#(timestamp)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(cacheCreation),"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output)}}}"#
    }

    private func makeRun(
        task: String,
        conversationId: String?,
        startedAt: Date,
        inputTokens: Int,
        outputTokens: Int
    ) -> RunRecord {
        RunRecord(
            task: task,
            title: nil,
            parent: nil,
            conversationId: conversationId,
            model: "gemini-4-neon",
            effort: "high",
            repo: "/tmp/repo",
            worktree: "/tmp/wt",
            branch: "agy/\(task)",
            base: "main",
            acceptance: "swift test",
            agyPid: nil,
            runnerPid: nil,
            status: .success,
            rounds: 1,
            startedAt: startedAt.timeIntervalSince1970,
            finishedAt: nil,
            contextPercent: nil,
            checkpoints: 0,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            reported: false
        )
    }

    func testLedgerPathIsInDoppioApplicationSupportDirectory() {
        XCTAssertEqual(IslandPaths.ledger.lastPathComponent, "ledger.json")
        XCTAssertEqual(
            IslandPaths.ledger.deletingLastPathComponent(),
            IslandPaths.totals.deletingLastPathComponent()
        )
    }

    func testTranscriptTallyFlushIngestsTrailingLineAndPreventsCrossFileMerge() {
        var tally = TranscriptTally(calendar: utc)
        let first = assistantLine(
            id: "m1",
            timestamp: "2026-11-18T10:00:00.000Z",
            input: 10,
            cacheCreation: 20,
            cacheRead: 5000,
            output: 30
        )
        let second = assistantLine(
            id: "m2",
            timestamp: "2026-11-18T11:00:00.000Z",
            input: 40,
            cacheCreation: 10,
            cacheRead: 3000,
            output: 40
        )

        tally.ingest(Data(first.utf8))
        XCTAssertEqual(tally.tokens(on: "2026-11-18"), 0)

        tally.flush()
        XCTAssertEqual(tally.tokensByDay, ["2026-11-18": 60])
        XCTAssertEqual(tally.tokens(on: "2026-11-18"), 60)

        tally.ingest(Data(second.utf8))
        tally.flush()
        XCTAssertEqual(tally.tokensByDay, ["2026-11-18": 150])

        tally.flush()
        XCTAssertEqual(tally.tokensByDay, ["2026-11-18": 150])
    }

    func testWeekRollupCrossesMonthBoundaryAndMapsSundayToPrecedingMonday() {
        let ledger = TokenLedger(days: [
            "2026-02-22": DayTokens(claude: 999, agy: 999),
            "2026-02-23": DayTokens(claude: 100, agy: 10),
            "2026-02-28": DayTokens(claude: 200, agy: 20),
            "2026-03-01": DayTokens(claude: 300, agy: 30),
            "2026-03-02": DayTokens(claude: 888, agy: 888),
        ])

        let rollup = ledger.rollup(period: .week, containing: utcDate(2026, 3, 1), calendar: utc)

        XCTAssertEqual(rollup.period, .week)
        XCTAssertEqual(rollup.buckets.map(\.id), [
            "2026-02-23", "2026-02-24", "2026-02-25", "2026-02-26",
            "2026-02-27", "2026-02-28", "2026-03-01",
        ])
        XCTAssertEqual(rollup.buckets.map(\.label), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(rollup.buckets.map(\.claude), [100, 0, 0, 0, 0, 200, 300])
        XCTAssertEqual(rollup.buckets.map(\.agy), [10, 0, 0, 0, 0, 20, 30])
        XCTAssertEqual(rollup.claudeTotal, 600)
        XCTAssertEqual(rollup.agyTotal, 60)
        XCTAssertTrue(rollup.title.contains("Feb"))
        XCTAssertTrue(rollup.title.contains("23"))
        XCTAssertTrue(rollup.title.contains("Mar"))
        XCTAssertTrue(rollup.title.contains("1"))
    }

    func testWeekRollupCrossesYearBoundaryForMidweekAndSundayAnchors() {
        let ledger = TokenLedger(days: [
            "2025-12-28": DayTokens(claude: 500, agy: 50),
            "2025-12-29": DayTokens(claude: 110, agy: 11),
            "2025-12-31": DayTokens(claude: 220, agy: 22),
            "2026-01-01": DayTokens(claude: 330, agy: 33),
            "2026-01-04": DayTokens(claude: 440, agy: 44),
            "2026-01-05": DayTokens(claude: 600, agy: 60),
        ])

        var sundayFirstUTC = utc
        sundayFirstUTC.firstWeekday = 1

        let thursdayRollup = ledger.rollup(period: .week, containing: utcDate(2026, 1, 1), calendar: sundayFirstUTC)
        let sundayRollup = ledger.rollup(period: .week, containing: utcDate(2026, 1, 4), calendar: sundayFirstUTC)

        XCTAssertEqual(thursdayRollup, sundayRollup)
        XCTAssertEqual(sundayRollup.buckets.map(\.id), [
            "2025-12-29", "2025-12-30", "2025-12-31", "2026-01-01",
            "2026-01-02", "2026-01-03", "2026-01-04",
        ])
        XCTAssertEqual(sundayRollup.buckets.map(\.label), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(sundayRollup.buckets.map(\.claude), [110, 0, 220, 330, 0, 0, 440])
        XCTAssertEqual(sundayRollup.buckets.map(\.agy), [11, 0, 22, 33, 0, 0, 44])
        XCTAssertEqual(sundayRollup.claudeTotal, 1100)
        XCTAssertEqual(sundayRollup.agyTotal, 110)
        XCTAssertTrue(sundayRollup.title.contains("Dec"))
        XCTAssertTrue(sundayRollup.title.contains("29"))
        XCTAssertTrue(sundayRollup.title.contains("Jan"))
        XCTAssertTrue(sundayRollup.title.contains("4"))
    }

    func testMonthRollupHandlesLeapFebruaryNonLeapFebruary30And31DayMonths() {
        let ledger = TokenLedger(days: [
            "2024-02-01": DayTokens(claude: 100, agy: 10),
            "2024-02-29": DayTokens(claude: 250, agy: 25),
            "2024-03-01": DayTokens(claude: 999, agy: 99),
            "2026-02-28": DayTokens(claude: 40, agy: 4),
            "2026-03-31": DayTokens(claude: 310, agy: 31),
            "2026-04-30": DayTokens(claude: 300, agy: 30),
        ])

        let leapFeb = ledger.rollup(period: .month, containing: utcDate(2024, 2, 15), calendar: utc)
        XCTAssertEqual(leapFeb.period, .month)
        XCTAssertEqual(leapFeb.title, "February 2024")
        XCTAssertEqual(leapFeb.buckets.count, 29)
        XCTAssertEqual(leapFeb.buckets.map(\.label), (1...29).map(String.init))
        XCTAssertEqual(leapFeb.buckets.first, LedgerBucket(id: "2024-02-01", label: "1", claude: 100, agy: 10))
        XCTAssertEqual(leapFeb.buckets.last, LedgerBucket(id: "2024-02-29", label: "29", claude: 250, agy: 25))
        XCTAssertEqual(leapFeb.claudeTotal, 350)
        XCTAssertEqual(leapFeb.agyTotal, 35)

        let nonLeapFeb = ledger.rollup(period: .month, containing: utcDate(2026, 2, 15), calendar: utc)
        XCTAssertEqual(nonLeapFeb.title, "February 2026")
        XCTAssertEqual(nonLeapFeb.buckets.count, 28)
        XCTAssertEqual(nonLeapFeb.buckets.last, LedgerBucket(id: "2026-02-28", label: "28", claude: 40, agy: 4))
        XCTAssertEqual(nonLeapFeb.claudeTotal, 40)
        XCTAssertEqual(nonLeapFeb.agyTotal, 4)

        let march = ledger.rollup(period: .month, containing: utcDate(2026, 3, 10), calendar: utc)
        XCTAssertEqual(march.title, "March 2026")
        XCTAssertEqual(march.buckets.count, 31)
        XCTAssertEqual(march.buckets.last, LedgerBucket(id: "2026-03-31", label: "31", claude: 310, agy: 31))
        XCTAssertEqual(march.claudeTotal, 310)
        XCTAssertEqual(march.agyTotal, 31)

        let april = ledger.rollup(period: .month, containing: utcDate(2026, 4, 10), calendar: utc)
        XCTAssertEqual(april.title, "April 2026")
        XCTAssertEqual(april.buckets.count, 30)
        XCTAssertEqual(april.buckets.last, LedgerBucket(id: "2026-04-30", label: "30", claude: 300, agy: 30))
        XCTAssertEqual(april.claudeTotal, 300)
        XCTAssertEqual(april.agyTotal, 30)
    }

    func testYearRollupAggregatesAllTwelveMonthsAndExcludesOtherYears() {
        let ledger = TokenLedger(days: [
            "2025-12-31": DayTokens(claude: 9999, agy: 9999),
            "2026-01-01": DayTokens(claude: 100, agy: 10),
            "2026-01-31": DayTokens(claude: 50, agy: 5),
            "2026-06-15": DayTokens(claude: 200, agy: 20),
            "2026-12-31": DayTokens(claude: 300, agy: 30),
            "2027-01-01": DayTokens(claude: 8888, agy: 8888),
        ])

        let rollup = ledger.rollup(period: .year, containing: utcDate(2026, 7, 4), calendar: utc)

        XCTAssertEqual(rollup.period, .year)
        XCTAssertEqual(rollup.title, "2026")
        XCTAssertEqual(rollup.buckets.map(\.id), (1...12).map { String(format: "2026-%02d", $0) })
        XCTAssertEqual(rollup.buckets.map(\.label), [
            "Jan", "Feb", "Mar", "Apr", "May", "Jun",
            "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
        ])
        XCTAssertEqual(rollup.buckets.map(\.claude), [150, 0, 0, 0, 0, 200, 0, 0, 0, 0, 0, 300])
        XCTAssertEqual(rollup.buckets.map(\.agy), [15, 0, 0, 0, 0, 20, 0, 0, 0, 0, 0, 30])
        XCTAssertEqual(rollup.claudeTotal, 650)
        XCTAssertEqual(rollup.agyTotal, 65)
    }

    func testDayRollupAndStepNavigationAcrossPeriods() {
        let ledger = TokenLedger(days: [
            "2026-11-05": DayTokens(claude: 420, agy: 80),
            "2026-11-06": DayTokens(claude: 999, agy: 999),
        ])

        let dayRollup = ledger.rollup(period: .day, containing: utcDate(2026, 11, 5), calendar: utc)
        XCTAssertEqual(dayRollup.period, .day)
        XCTAssertEqual(dayRollup.title, "Nov 5, 2026")
        XCTAssertEqual(dayRollup.buckets, [
            LedgerBucket(id: "2026-11-05", label: "Nov 5", claude: 420, agy: 80),
        ])
        XCTAssertEqual(dayRollup.claudeTotal, 420)
        XCTAssertEqual(dayRollup.agyTotal, 80)

        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 1, 31), period: .day, delta: 1, calendar: utc), calendar: utc),
            "2026-02-01"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 1, 31), period: .day, delta: -1, calendar: utc), calendar: utc),
            "2026-01-30"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 2, 23), period: .week, delta: 1, calendar: utc), calendar: utc),
            "2026-03-02"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 2, 23), period: .week, delta: -1, calendar: utc), calendar: utc),
            "2026-02-16"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 1, 15), period: .month, delta: 1, calendar: utc), calendar: utc),
            "2026-02-15"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 1, 15), period: .month, delta: -1, calendar: utc), calendar: utc),
            "2025-12-15"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 6, 10), period: .year, delta: 1, calendar: utc), calendar: utc),
            "2027-06-10"
        )
        XCTAssertEqual(
            TokenLedger.dayKey(for: TokenLedger.step(utcDate(2026, 6, 10), period: .year, delta: -1, calendar: utc), calendar: utc),
            "2025-06-10"
        )
    }

    func testTimezoneSensitiveDayKeysInBackfillAndRollup() throws {
        // 2026-11-18 20:00 UTC is 2026-11-19 03:00 in Asia/Jakarta (UTC+7).
        let instant = utcDate(2026, 11, 18, hour: 20, minute: 0)

        XCTAssertEqual(TokenLedger.dayKey(for: instant, calendar: utc), "2026-11-18")
        XCTAssertEqual(TokenLedger.dayKey(for: instant, calendar: jakarta), "2026-11-19")

        let root = try makeTempDir()
        let line = assistantLine(
            id: "tz-msg",
            timestamp: "2026-11-18T20:00:00.000Z",
            input: 100,
            cacheRead: 5000,
            output: 20
        )
        try (line + "\n").write(to: root.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)

        let runs = [
            makeRun(task: "TZ1", conversationId: "conv-tz", startedAt: instant, inputTokens: 30, outputTokens: 10),
        ]

        let utcLedger = TokenLedger.backfill(claudeProjectsRoot: root, runs: runs, calendar: utc)
        XCTAssertEqual(utcLedger.days, ["2026-11-18": DayTokens(claude: 120, agy: 40)])
        let utcRollup = utcLedger.rollup(period: .day, containing: instant, calendar: utc)
        XCTAssertEqual(utcRollup.title, "Nov 18, 2026")
        XCTAssertEqual(utcRollup.buckets, [LedgerBucket(id: "2026-11-18", label: "Nov 18", claude: 120, agy: 40)])

        let jakartaLedger = TokenLedger.backfill(claudeProjectsRoot: root, runs: runs, calendar: jakarta)
        XCTAssertEqual(jakartaLedger.days, ["2026-11-19": DayTokens(claude: 120, agy: 40)])
        let jakartaRollup = jakartaLedger.rollup(period: .day, containing: instant, calendar: jakarta)
        XCTAssertEqual(jakartaRollup.title, "Nov 19, 2026")
        XCTAssertEqual(jakartaRollup.buckets, [LedgerBucket(id: "2026-11-19", label: "Nov 19", claude: 120, agy: 40)])
    }

    func testBackfillDeduplicatesClaudeMessagesAcrossNestedFilesFlushesNoNewlineAndDeduplicatesAgyRuns() throws {
        let root = try makeTempDir()
        let dirA = root.appendingPathComponent("alpha/sub", isDirectory: true)
        let dirB = root.appendingPathComponent("beta/deep", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        // Intentionally omit trailing newline on a.jsonl to verify flush() prevents merging into b.jsonl.
        let fileAContent = [
            assistantLine(id: "dup-in-file", timestamp: "2026-11-18T10:00:00.000Z", input: 100, cacheCreation: 50, cacheRead: 9000, output: 25),
            assistantLine(id: "dup-in-file", timestamp: "2026-11-18T10:00:01.000Z", input: 100, cacheCreation: 50, cacheRead: 9000, output: 25),
            assistantLine(id: "dup-across-files", timestamp: "2026-11-18T11:00:00.000Z", input: 40, cacheCreation: 10, cacheRead: 4000, output: 10),
        ].joined(separator: "\n")
        try fileAContent.write(to: dirA.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)

        let fileBContent = [
            assistantLine(id: "dup-across-files", timestamp: "2026-11-18T11:00:00.000Z", input: 40, cacheCreation: 10, cacheRead: 4000, output: 10),
            assistantLine(id: "only-in-b", timestamp: "2026-11-19T09:00:00.000Z", input: 200, cacheRead: 8000, output: 50),
        ].joined(separator: "\n") + "\n"
        try fileBContent.write(to: dirB.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)

        let ignoredTxt = assistantLine(id: "ignored-txt", timestamp: "2026-11-18T12:00:00.000Z", input: 9999, output: 1) + "\n"
        try ignoredTxt.write(to: dirB.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let runs = [
            makeRun(task: "T1", conversationId: "conv-1", startedAt: utcDate(2026, 11, 18, hour: 8), inputTokens: 100, outputTokens: 50),
            makeRun(task: "T1-retry", conversationId: "conv-1", startedAt: utcDate(2026, 11, 18, hour: 9), inputTokens: 300, outputTokens: 100),
            makeRun(task: "T2", conversationId: nil, startedAt: utcDate(2026, 11, 18, hour: 10), inputTokens: 80, outputTokens: 20),
            makeRun(task: "T2", conversationId: nil, startedAt: utcDate(2026, 11, 18, hour: 11), inputTokens: 50, outputTokens: 10),
            makeRun(task: "T3", conversationId: nil, startedAt: utcDate(2026, 11, 18, hour: 12), inputTokens: 20, outputTokens: 5),
            makeRun(task: "T4", conversationId: "conv-1", startedAt: utcDate(2026, 11, 19, hour: 10), inputTokens: 70, outputTokens: 30),
            makeRun(task: "T5", conversationId: nil, startedAt: utcDate(2026, 11, 20, hour: 10), inputTokens: 0, outputTokens: 0),
        ]

        let ledger = TokenLedger.backfill(claudeProjectsRoot: root, runs: runs, calendar: utc)

        XCTAssertEqual(ledger.days, [
            "2026-11-18": DayTokens(claude: 235, agy: 525),
            "2026-11-19": DayTokens(claude: 250, agy: 100),
        ])

        let missingRoot = root.appendingPathComponent("does-not-exist", isDirectory: true)
        let runsOnly = TokenLedger.backfill(claudeProjectsRoot: missingRoot, runs: runs, calendar: utc)
        XCTAssertEqual(runsOnly.days, [
            "2026-11-18": DayTokens(claude: 0, agy: 525),
            "2026-11-19": DayTokens(claude: 0, agy: 100),
        ])
    }

    func testPersistenceRoundTripTopLevelDayKeysAndMonotonicMerges() throws {
        let dir = try makeTempDir()
        let ledgerURL = dir.appendingPathComponent("ledger.json")
        let corruptURL = dir.appendingPathComponent("corrupt.json")
        try Data("not valid json".utf8).write(to: corruptURL)

        XCTAssertNil(TokenLedger.load(from: ledgerURL))
        XCTAssertNil(TokenLedger.load(from: corruptURL))

        var ledger = TokenLedger()
        ledger.record(day: "2026-11-17", claude: 0, agy: 0)
        XCTAssertNil(ledger.days["2026-11-17"])

        ledger.record(day: "2026-11-19", claude: 500, agy: 100)
        ledger.record(day: "2026-11-18", claude: 200, agy: 300)

        var totals = DailyTotals(day: "2026-11-18")
        totals.setClaude(sessionId: "s1", tokens: 150, day: "2026-11-18")
        totals.setAgy(sessionId: "a1", tokens: 450, day: "2026-11-18")
        ledger.merge(totals)
        XCTAssertEqual(ledger.days["2026-11-18"], DayTokens(claude: 200, agy: 450))

        let other = TokenLedger(days: [
            "2026-11-18": DayTokens(claude: 350, agy: 100),
            "2026-11-20": DayTokens(claude: 75, agy: 25),
        ])
        ledger.merge(other)
        XCTAssertEqual(ledger.days, [
            "2026-11-18": DayTokens(claude: 350, agy: 450),
            "2026-11-19": DayTokens(claude: 500, agy: 100),
            "2026-11-20": DayTokens(claude: 75, agy: 25),
        ])

        ledger.save(to: ledgerURL)

        let raw = try Data(contentsOf: ledgerURL)
        let decodedMap = try JSONDecoder().decode([String: [String: Int]].self, from: raw)
        XCTAssertEqual(decodedMap, [
            "2026-11-18": ["agy": 450, "claude": 350],
            "2026-11-19": ["agy": 100, "claude": 500],
            "2026-11-20": ["agy": 25, "claude": 75],
        ])

        let text = try XCTUnwrap(String(data: raw, encoding: .utf8))
        XCTAssertTrue(text.contains("\n"))
        let idx18 = try XCTUnwrap(text.range(of: "\"2026-11-18\"")?.lowerBound)
        let idx19 = try XCTUnwrap(text.range(of: "\"2026-11-19\"")?.lowerBound)
        let idx20 = try XCTUnwrap(text.range(of: "\"2026-11-20\"")?.lowerBound)
        XCTAssertLessThan(idx18, idx19)
        XCTAssertLessThan(idx19, idx20)

        let reloaded = TokenLedger.load(from: ledgerURL)
        XCTAssertEqual(reloaded, ledger)
    }
}
