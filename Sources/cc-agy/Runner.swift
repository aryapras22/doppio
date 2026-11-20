import Darwin
import Foundation
import IslandCore

private struct AgyRunResult {
    var record: RunRecord
    var passed: Bool
    var agyFailed: Bool
    var text: String?
    var turns: Int?
    var window: Int?
    var streamLogPath: String
}

private func executeAgy(
    task: String,
    agyArgs: [String],
    modelSlug: String?,
    markReported: Bool,
    checkPassed: (_ record: RunRecord, _ agyFailed: Bool) -> Bool = { _, agyFailed in !agyFailed },
    afterSave: ((_ result: AgyRunResult) throws -> Void)? = nil
) throws -> AgyRunResult {
    guard var record = RunStore.load(task) else { throw Failure(message: "no run record for \(task)") }
    let dir = RunStore.dir(for: task)
    record.runnerPid = getpid()
    RunStore.save(record)

    let bin = ProcessInfo.processInfo.environment["CC_AGY_BIN"] ?? "agy"
    let usePty = ProcessInfo.processInfo.environment["CC_AGY_PTY"] == "1"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = usePty ? ["script", "-q", "/dev/null", bin] + agyArgs : [bin] + agyArgs
    process.currentDirectoryURL = URL(fileURLWithPath: record.worktree)
    var env = ProcessInfo.processInfo.environment
    env["AGENT_ISLAND_TASK"] = task
    env["AGENT_ISLAND_PARENT"] = record.parent ?? ""
    process.environment = env
    let out = Pipe()
    process.standardOutput = out
    let stderrLog = dir.appendingPathComponent("stderr.log")
    if !FileManager.default.fileExists(atPath: stderrLog.path) { FileManager.default.createFile(atPath: stderrLog.path, contents: nil) }
    let stderrHandle = try? FileHandle(forWritingTo: stderrLog)
    stderrHandle?.seekToEndOfFile()
    defer { try? stderrHandle?.close() }
    process.standardError = stderrHandle ?? FileHandle.nullDevice

    do {
        try process.run()
    } catch {
        record.status = .failed
        record.finishedAt = Date().timeIntervalSince1970
        if markReported { record.reported = true }
        RunStore.save(record)
        throw error
    }
    record.agyPid = process.processIdentifier
    RunStore.save(record)

    let streamLog = dir.appendingPathComponent("stream.jsonl")
    if !FileManager.default.fileExists(atPath: streamLog.path) { FileManager.default.createFile(atPath: streamLog.path, contents: nil) }
    let log = try FileHandle(forWritingTo: streamLog)
    log.seekToEndOfFile()
    defer { try? log.close() }

    var tally = RunTally()
    var finalText: String?
    var resultStatus: String?
    var turns: Int?
    var linked = false
    let window = modelSlug.flatMap { ContextWindows.size(for: $0) }
    var buffer = Data()

    func handle(line: String) {
        log.write(Data((line + "\n").utf8))
        guard let event = StreamEvent(line: line) else { return }
        tally.add(event)
        if !linked, let id = event.conversationId {
            record.conversationId = id
            RunStore.save(record)
            if let link = record.linkEvent { BridgeClient.send(link) }
            linked = true
        }
        guard let id = record.conversationId else { return }
        var payload: [String: JSONValue] = [
            "conversationId": .string(id),
            "inputTokens": .number(Double(tally.inputTokens)),
            "outputTokens": .number(Double(tally.outputTokens)),
        ]
        if let pct = tally.contextPercent(window: window) { payload["contextPercent"] = .number(pct) }
        switch event.type {
        case "step_update":
            if let tool = event.activeTool { payload["tool"] = .string(tool) }
            BridgeClient.send(BridgeEvent(agent: .agy, name: "StepUpdate", ts: Date().timeIntervalSince1970, payload: .object(payload)))
        case "result":
            finalText = event.text
            resultStatus = event.status
            turns = event.turns
        default:
            break
        }
    }

    while true {
        let chunk = out.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { handle(line: line) }
        }
    }
    if !buffer.isEmpty {
        let line = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty { handle(line: line) }
    }
    process.waitUntilExit()

    let agyFailed = process.terminationStatus != 0 || resultStatus?.uppercased() == "ERROR" || resultStatus == nil
    let passed = checkPassed(record, agyFailed)
    record.status = passed ? .success : .failed
    record.finishedAt = Date().timeIntervalSince1970
    record.contextPercent = tally.contextPercent(window: window)
    record.checkpoints = tally.checkpoints
    record.inputTokens = tally.inputTokens
    record.outputTokens = tally.outputTokens
    if markReported { record.reported = true }
    RunStore.save(record)

    let runResult = AgyRunResult(
        record: record,
        passed: passed,
        agyFailed: agyFailed,
        text: finalText,
        turns: turns,
        window: window,
        streamLogPath: streamLog.path
    )
    try afterSave?(runResult)

    if let id = record.conversationId {
        var payload: [String: JSONValue] = [
            "conversationId": .string(id),
            "status": .string(passed ? "SUCCESS" : "ERROR"),
            "inputTokens": .number(Double(tally.inputTokens)),
            "outputTokens": .number(Double(tally.outputTokens)),
        ]
        if let pct = record.contextPercent { payload["contextPercent"] = .number(pct) }
        if let turns { payload["turns"] = .number(Double(turns)) }
        BridgeClient.send(BridgeEvent(agent: .agy, name: "Result", ts: Date().timeIntervalSince1970, payload: .object(payload)))
    }

    return runResult
}

/// The detached half of `start` and `continue`: owns one agy process, mirrors its stream to the app, and writes the result block.
func runBuilder(task: String, promptFile: String, resume: Bool) throws {
    guard let initial = RunStore.load(task) else { throw Failure(message: "no run record for \(task)") }
    let prompt = try String(contentsOfFile: promptFile, encoding: .utf8)
    let slug = Packet.slug(model: initial.model, effort: initial.effort)
    var agyArgs = ["-p", prompt, "--output-format", "stream-json", "--model", slug, "--agent", "builder",
                   "--dangerously-skip-permissions", "--sandbox", "--print-timeout", "30m"]
    if resume, let id = initial.conversationId { agyArgs += ["--conversation", id] }

    var acceptance: (status: Int32, output: String) = (0, "")
    _ = try executeAgy(
        task: task,
        agyArgs: agyArgs,
        modelSlug: slug,
        markReported: false,
        checkPassed: { record, agyFailed in
            acceptance = run("sh", ["-c", record.acceptance], cwd: record.worktree)
            return !agyFailed && acceptance.status == 0
        },
        afterSave: { result in
            let block = resultBlock(
                record: result.record,
                passed: result.passed,
                agyFailed: result.agyFailed,
                acceptance: acceptance,
                turns: result.turns,
                window: result.window,
                text: result.text,
                logPath: result.streamLogPath
            )
            try block.write(to: RunStore.dir(for: task).appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        }
    )
}

func runAsk(task: String, prompt: String, modelSlug: String?, mode: String?) throws -> (text: String?, succeeded: Bool) {
    var agyArgs = ["-p", prompt, "--output-format", "stream-json", "--print-timeout", "30m"]
    if let modelSlug, !modelSlug.isEmpty { agyArgs += ["--model", modelSlug] }
    if let mode, !mode.isEmpty { agyArgs += ["--mode", mode] }

    let result = try executeAgy(
        task: task,
        agyArgs: agyArgs,
        modelSlug: modelSlug,
        markReported: true
    )
    return (result.text, result.passed)
}

func resultBlock(record: RunRecord, passed: Bool, agyFailed: Bool, acceptance: (status: Int32, output: String),
                 turns: Int?, window: Int?, text: String?, logPath: String) -> String {
    let verdict = passed ? "SUCCESS" : (agyFailed ? "FAILED (agy)" : "FAILED (acceptance)")
    let conv = record.conversationId.map { String($0.prefix(4)) + "…" } ?? "none"
    var header = "\(record.task) \(verdict) · conv \(conv) · \(record.model)/\(record.effort)"
    if let turns { header += " · \(turns) turns" }
    header += " · \(formatDuration((record.finishedAt ?? 0) - record.startedAt))"

    let tail = acceptance.output.split(separator: "\n").last.map(String.init) ?? ""
    let acceptanceLine = "acceptance: \(record.acceptance) → \(acceptance.status == 0 ? tail : "exit \(acceptance.status) \(tail)")"

    let used = (record.contextPercent ?? 0) / 100 * Double(window ?? 0)
    let context = window.map { w in
        "context ~\(formatTokens(Int(used)))/\(formatTokens(w)) (\(Int((record.contextPercent ?? 0).rounded()))%)"
    } ?? "context unknown (window not published)"
    let usage = "\(context) · checkpoints \(record.checkpoints) · tokens in \(formatTokens(record.inputTokens)) out \(formatTokens(record.outputTokens))"

    let tracked = (try? git(["diff", "--name-only", record.base], cwd: record.worktree)) ?? ""
    let untracked = (try? git(["ls-files", "--others", "--exclude-standard"], cwd: record.worktree)) ?? ""
    let files = (tracked + "\n" + untracked).split(separator: "\n").map(String.init)

    return [header, "files: \(files.isEmpty ? "none" : files.joined(separator: ", "))", acceptanceLine, usage, "log: \(logPath)", text ?? ""]
        .joined(separator: "\n") + "\n"
}
