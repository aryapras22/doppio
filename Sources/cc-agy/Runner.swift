import Darwin
import Foundation
import IslandCore

private struct AgentRunResult {
    var record: RunRecord
    var passed: Bool
    var agentFailed: Bool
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
    checkPassed: (_ record: RunRecord, _ agentFailed: Bool) -> Bool = { _, agentFailed in !agentFailed },
    afterSave: ((_ result: AgentRunResult) throws -> Void)? = nil
) throws -> AgentRunResult {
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

    let runResult = AgentRunResult(
        record: record,
        passed: passed,
        agentFailed: agyFailed,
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

private func codexExecArgs(
    prompt: String,
    model: String?,
    sandbox: String,
    lastMessagePath: String,
    resumeConversationId: String?
) -> [String] {
    if let id = resumeConversationId, !id.isEmpty {
        // Codex CLI 0.177.4 accepts -s on `exec` (before `resume`) and --json/-o/-m/-c on `resume`.
        var args = [
            "exec",
            "-s", sandbox,
            "resume",
            "--json",
            "--skip-git-repo-check",
            "-c", "approval_policy=\"never\"",
            "-o", lastMessagePath,
        ]
        if let model, !model.isEmpty { args += ["-m", model] }
        args += ["--", id, prompt]
        return args
    }
    var args = [
        "exec",
        "--json",
        "--skip-git-repo-check",
        "-s", sandbox,
        "-c", "approval_policy=\"never\"",
        "-o", lastMessagePath,
    ]
    if let model, !model.isEmpty { args += ["-m", model] }
    args += ["--", prompt]
    return args
}

private func executeCodex(
    task: String,
    codexArgs: [String],
    lastMessageFile: URL,
    resume: Bool,
    markReported: Bool,
    checkPassed: (_ record: RunRecord, _ agentFailed: Bool) -> Bool = { _, agentFailed in !agentFailed },
    afterSave: ((_ result: AgentRunResult) throws -> Void)? = nil
) throws -> AgentRunResult {
    guard var record = RunStore.load(task) else { throw Failure(message: "no run record for \(task)") }
    let dir = RunStore.dir(for: task)
    let priorInputTokens = resume ? record.inputTokens : 0
    let priorOutputTokens = resume ? record.outputTokens : 0
    record.agent = .codex
    record.runnerPid = getpid()
    RunStore.save(record)
    try? FileManager.default.removeItem(at: lastMessageFile)

    let bin = ProcessInfo.processInfo.environment["CC_CODEX_BIN"].flatMap { $0.isEmpty ? nil : $0 } ?? "codex"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [bin] + codexArgs
    process.currentDirectoryURL = URL(fileURLWithPath: record.worktree)
    var env = ProcessInfo.processInfo.environment
    env["AGENT_ISLAND_TASK"] = task
    env["AGENT_ISLAND_PARENT"] = record.parent ?? ""
    process.environment = env
    process.standardInput = FileHandle.nullDevice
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

    var tally = CodexRunTally()
    var linked = false
    var sawTurnFailure = false
    var unrecoveredError = false
    var buffer = Data()

    func handle(line: String) {
        log.write(Data((line + "\n").utf8))
        guard let event = CodexStreamEvent(line: line) else { return }
        tally.add(event)
        switch event.type {
        case "turn.failed":
            sawTurnFailure = true
        case "error":
            unrecoveredError = true
        case "turn.completed":
            unrecoveredError = false
        default:
            break
        }
        if !linked, let id = event.threadId ?? record.conversationId {
            record.conversationId = id
            RunStore.save(record)
            if let link = record.linkEvent { BridgeClient.send(link) }
            linked = true
        }
        guard let id = record.conversationId else { return }
        switch event.type {
        case "turn.started", "turn.completed", "item.started", "item.updated", "item.completed":
            var payload: [String: JSONValue] = [
                "conversationId": .string(id),
                "inputTokens": .number(Double(priorInputTokens + tally.inputTokens)),
                "outputTokens": .number(Double(priorOutputTokens + tally.outputTokens)),
            ]
            if let tool = event.activeTool { payload["tool"] = .string(tool) }
            BridgeClient.send(BridgeEvent(agent: .codex, name: "StepUpdate", ts: Date().timeIntervalSince1970, payload: .object(payload)))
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

    let outputFileText = (try? String(contentsOf: lastMessageFile, encoding: .utf8)).flatMap { raw -> String? in
        var text = raw
        while text.hasSuffix("\n") || text.hasSuffix("\r") { text.removeLast() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
    let codexFailed = process.terminationStatus != 0 || sawTurnFailure || unrecoveredError || (tally.turns == 0 && outputFileText == nil)
    let finalText = outputFileText ?? tally.lastMessage ?? (codexFailed ? tally.errorMessage : nil)
    let totalInputTokens = priorInputTokens + tally.inputTokens
    let totalOutputTokens = priorOutputTokens + tally.outputTokens
    let turns = tally.turns > 0 ? tally.turns : nil

    let passed = checkPassed(record, codexFailed)
    record.agent = .codex
    record.status = passed ? .success : .failed
    record.finishedAt = Date().timeIntervalSince1970
    record.contextPercent = nil
    record.checkpoints = 0
    record.inputTokens = totalInputTokens
    record.outputTokens = totalOutputTokens
    if markReported { record.reported = true }
    RunStore.save(record)

    let runResult = AgentRunResult(
        record: record,
        passed: passed,
        agentFailed: codexFailed,
        text: finalText,
        turns: turns,
        window: nil,
        streamLogPath: streamLog.path
    )
    try afterSave?(runResult)

    if let id = record.conversationId {
        var payload: [String: JSONValue] = [
            "conversationId": .string(id),
            "status": .string(passed ? "SUCCESS" : "ERROR"),
            "inputTokens": .number(Double(totalInputTokens)),
            "outputTokens": .number(Double(totalOutputTokens)),
        ]
        if let turns { payload["turns"] = .number(Double(turns)) }
        BridgeClient.send(BridgeEvent(agent: .codex, name: "Result", ts: Date().timeIntervalSince1970, payload: .object(payload)))
    }

    return runResult
}

/// The detached half of `start` and `continue`: owns one builder process, mirrors its stream to the app, and writes the result block.
func runBuilder(task: String, promptFile: String, resume: Bool) throws {
    guard let initial = RunStore.load(task) else { throw Failure(message: "no run record for \(task)") }
    let prompt = try String(contentsOfFile: promptFile, encoding: .utf8)

    var acceptance: (status: Int32, output: String) = (0, "")
    let checkPassed: (RunRecord, Bool) -> Bool = { record, agentFailed in
        acceptance = run("sh", ["-c", record.acceptance], cwd: record.worktree)
        return !agentFailed && acceptance.status == 0
    }
    let afterSave: (AgentRunResult) throws -> Void = { result in
        let block = resultBlock(
            record: result.record,
            passed: result.passed,
            agentFailed: result.agentFailed,
            acceptance: acceptance,
            turns: result.turns,
            window: result.window,
            text: result.text,
            logPath: result.streamLogPath
        )
        try block.write(to: RunStore.dir(for: task).appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
    }

    if initial.effectiveAgent == .codex {
        let lastMessageFile = RunStore.dir(for: task).appendingPathComponent("last-message.txt")
        let codexArgs = codexExecArgs(
            prompt: prompt,
            model: Packet.codexModel(for: initial.model),
            sandbox: "workspace-write",
            lastMessagePath: lastMessageFile.path,
            resumeConversationId: resume ? initial.conversationId : nil
        )
        _ = try executeCodex(
            task: task,
            codexArgs: codexArgs,
            lastMessageFile: lastMessageFile,
            resume: resume,
            markReported: false,
            checkPassed: checkPassed,
            afterSave: afterSave
        )
        return
    }

    let slug = Packet.slug(model: initial.model, effort: initial.effort)
    var agyArgs = ["-p", prompt, "--output-format", "stream-json", "--model", slug, "--agent", "builder",
                   "--dangerously-skip-permissions", "--sandbox", "--print-timeout", "30m"]
    if resume, let id = initial.conversationId { agyArgs += ["--conversation", id] }

    _ = try executeAgy(
        task: task,
        agyArgs: agyArgs,
        modelSlug: slug,
        markReported: false,
        checkPassed: checkPassed,
        afterSave: afterSave
    )
}

func runAsk(task: String, prompt: String, modelSlug: String?, mode: String?) throws -> (text: String?, succeeded: Bool) {
    let initial = RunStore.load(task)
    let isCodex = modelSlug.map { Packet.backend(for: $0) == .codex } ?? false || initial?.effectiveAgent == .codex
    if isCodex {
        let lastMessageFile = RunStore.dir(for: task).appendingPathComponent("last-message.txt")
        let model = modelSlug ?? initial?.model ?? ""
        let sandbox = mode == "accept-edits" ? "workspace-write" : "read-only"
        let codexArgs = codexExecArgs(
            prompt: prompt,
            model: Packet.codexModel(for: model),
            sandbox: sandbox,
            lastMessagePath: lastMessageFile.path,
            resumeConversationId: nil
        )
        let result = try executeCodex(
            task: task,
            codexArgs: codexArgs,
            lastMessageFile: lastMessageFile,
            resume: false,
            markReported: true
        )
        return (result.text, result.passed)
    }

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

func resultBlock(record: RunRecord, passed: Bool, agentFailed: Bool, acceptance: (status: Int32, output: String),
                 turns: Int?, window: Int?, text: String?, logPath: String) -> String {
    let verdict = passed ? "SUCCESS" : (agentFailed ? "FAILED (\(record.effectiveAgent.rawValue))" : "FAILED (acceptance)")
    let conv = record.conversationId.map { String($0.prefix(4)) + "…" } ?? "none"
    let modelEffort = record.effort.isEmpty ? record.model : "\(record.model)/\(record.effort)"
    var header = "\(record.task) \(verdict) · conv \(conv) · \(modelEffort)"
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
