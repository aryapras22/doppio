import AppKit
import Darwin
import Foundation
import IslandCore
import os
import ServiceManagement
import SwiftUI

struct PeekItem: Equatable {
    let sessionId: String
    let label: String
    let color: Color
    let title: String
    let detail: String
}

struct SessionRowItem: Identifiable {
    let session: Session
    let indented: Bool
    var id: String { session.id }
}

/// Drives the menu bar animation; it only ticks while a session is brewing.
@MainActor
final class FrameTicker: ObservableObject {
    @Published private(set) var frame = 0
    private var timer: Timer?

    func run(_ on: Bool) {
        if on, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.frame += 1 }
            }
        } else if !on, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }
}

@MainActor
final class IslandModel: ObservableObject {
    static let peekSeconds = 4.0

    let menuTicker = FrameTicker()
    let localModels = LocalModelMonitor()
    let system = SystemMonitor()
    @Published private(set) var store = SessionStore() {
        didSet { menuTicker.run(isBrewing(.claude) || isBrewing(.agy) || isBrewing(.codex)) }
    }
    @Published private(set) var totals = IslandModel.loadTotals()
    @Published private(set) var agyUsage: [AgyQuotaBucket] = []
    @Published private(set) var codexUsage: RateLimits?
    @Published private(set) var claudeLoggedOut = false
    @Published private(set) var peek: PeekItem?
    @Published var expanded = false
    @Published var notch = CGSize(width: 200, height: 32)
    @Published var showIsland = UserDefaults.standard.object(forKey: "showIsland") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showIsland, forKey: "showIsland") }
    }
    @Published var usageOpen = UserDefaults.standard.object(forKey: "usageOpen") as? Bool ?? false {
        didSet { UserDefaults.standard.set(usageOpen, forKey: "usageOpen") }
    }
    @Published var pinned = UserDefaults.standard.object(forKey: "islandPinned") as? Bool ?? false {
        didSet { UserDefaults.standard.set(pinned, forKey: "islandPinned") }
    }
    @Published var playSounds = UserDefaults.standard.object(forKey: "playSounds") as? Bool ?? true {
        didSet { UserDefaults.standard.set(playSounds, forKey: "playSounds") }
    }

    private enum ClaudeUsagePollResult: Sendable {
        case limits(RateLimits)
        case authStatus(Bool)
        case unknown
    }

    private struct TranscriptState: Sendable {
        var tally = TranscriptTally()
        var offset: UInt64 = 0
    }

    private var server: SocketServer?
    private var sweepTimer: Timer?
    private var agyUsageTimer: Timer?
    private var processScanTimer: Timer?
    private var codexScanTimer: Timer?
    private var agyUsageRefreshWork: DispatchWorkItem?
    private var codexUsageRefreshWork: DispatchWorkItem?
    private var isFetchingAgyUsage = false
    private var isFetchingClaudeUsage = false
    private var isScanningProcesses = false
    private var isScanningCodexUsage = false
    private var codexScanCache: [String: CodexUsage.CachedSnapshot] = [:]
    private var peekClear: DispatchWorkItem?
    private var transcripts: [String: TranscriptState] = [:]
    private var transcriptTasks: [String: Task<Void, Never>] = [:]

    init() {
        replayRunningBuilders()
        let server = SocketServer { [weak self] event in
            // The main queue keeps the events in order; separate tasks promise no order.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event) } }
        }
        do { try server.start() } catch { NSLog("island socket failed: \(error)") }
        self.server = server

        sweepTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                var swept = self.store
                swept.sweep(now: Date().timeIntervalSince1970) { pid in kill(pid, 0) == 0 || errno == EPERM }
                if swept != self.store { self.store = swept }
                self.transcripts = self.transcripts.filter { self.store.sessions[$0.key] != nil }
                self.transcriptTasks = self.transcriptTasks.filter { self.store.sessions[$0.key] != nil }
            }
        }
        agyUsageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAgyUsage()
                self?.refreshClaudeUsage()
                self?.refreshCodexUsage()
            }
        }
        processScanTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scanProcesses() }
        }
        codexScanTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCodexUsage() }
        }
        refreshAgyUsage()
        refreshClaudeUsage()
        refreshCodexUsage()
        scanProcesses()
    }

    // MARK: derived state

    var sessions: [Session] { store.sessions.values.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) } }
    var live: [Session] { sessions.filter { $0.state != .ended } }
    var cupCount: Int { live.filter { $0.agent == .claude || $0.parentId == nil }.count }
    var builderCount: Int { live.filter { $0.parentId != nil }.count }
    var orderUpCount: Int { live.filter { $0.state == .needsYou }.count }
    var brewingCount: Int { live.filter { $0.state == .working || $0.state == .runningTool }.count }
    var needsYou: Bool { orderUpCount > 0 }
    func hasLive(_ agent: Agent) -> Bool {
        live.contains { $0.agent == agent }
    }
    func isBrewing(_ agent: Agent) -> Bool {
        live.contains { $0.agent == agent && ($0.state == .working || $0.state == .runningTool) }
    }
    var visibleAgyUsage: [AgyQuotaBucket] { AgyUsage.visible(agyUsage) }

    /// Used share of the agent's 5-hour limit in whole percent, nil until it is known.
    func fiveHourUsage(_ agent: Agent) -> Int? {
        let percentage = switch agent {
        case .claude: claudeLoggedOut ? nil : store.rateLimits?.fiveHour?.usedPercentage
        case .agy: visibleAgyUsage.first { $0.window == .fiveHour }?.usedPercentage
        case .codex: codexUsage?.fiveHour?.usedPercentage
        }
        return percentage.map { Int($0.rounded()) }
    }

    var mode: IslandMode {
        IslandMode.current(expanded: expanded, pinned: pinned, peeking: peek != nil)
    }

    var usageLayout: UsageLayout { usageLayout(open: usageOpen) }
    var openUsageLayout: UsageLayout { usageLayout(open: true) }

    private func usageLayout(open: Bool) -> UsageLayout {
        let claudeBars = (store.rateLimits?.fiveHour != nil ? 1 : 0) + (store.rateLimits?.sevenDay != nil ? 1 : 0)
        let agyBars = visibleAgyUsage.count
        let codexBars = (codexUsage?.fiveHour != nil ? 1 : 0) + (codexUsage?.sevenDay != nil ? 1 : 0)
        return UsageLayout.make(
            open: open,
            claudeBars: claudeBars,
            agyBars: agyBars,
            codexBars: codexBars,
            claudeLoggedOut: claudeLoggedOut
        )
    }

    /// Top-level sessions in start order, each followed by its builders; a builder whose parent is gone is promoted to top level.
    var rows: [SessionRowItem] {
        let all = live
        let ids = Set(all.map(\.id))
        return all.filter { $0.parentId.map(ids.contains) != true }.flatMap { top in
            [SessionRowItem(session: top, indented: false)] + all.filter { $0.parentId == top.id }.map { SessionRowItem(session: $0, indented: true) }
        }
    }

    var projects: [(name: String, rows: [SessionRowItem])] {
        let grouped = Dictionary(grouping: rows.filter { !$0.indented }, by: \.session.project)
        return grouped.keys.sorted().map { name in
            let items = rows.filter { item in
                let top = item.indented ? live.first { $0.id == item.session.parentId } : item.session
                return top?.project == name
            }
            return (name, items)
        }
    }

    func children(of session: Session) -> [Session] { live.filter { $0.parentId == session.id } }

    func subtitle(for s: Session) -> String {
        let model = s.model ?? "unknown model"
        let prefix = s.agent == .codex ? "Codex · " : ""
        if s.agent == .agy || (s.agent == .codex && s.taskId != nil) {
            return "\(prefix)\(model)\(s.effort.map { " / \($0)" } ?? "")"
        }
        let kids = children(of: s).filter { $0.state != .ended }.count
        if kids > 0 { return "\(prefix)\(model) · orchestrating \(kids)" }
        if s.state == .idle {
            let minutes = Int((Date().timeIntervalSince1970 - s.lastEventAt) / 60)
            return "\(prefix)\(model) · idle \(minutes) min"
        }
        return "\(prefix)\(model)\(s.terminalApp.map { " · \($0.replacingOccurrences(of: ".app", with: ""))" } ?? "")"
    }

    // MARK: actions

    func stop(_ session: Session) {
        // A bare SIGTERM on a builder makes the cc-agy runner record the run as failed; cancel records it as cancelled.
        if session.agent != .claude, let task = session.taskId {
            let ccAgy = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/cc-agy")
            if (try? Process.run(ccAgy, arguments: ["cancel", task])) != nil { return }
        }
        guard let pid = session.pid else { return }
        kill(pid, SIGTERM)
    }

    func remove(_ session: Session) {
        store.remove(id: session.id)
    }

    func jump(to session: Session) {
        if session.agent != .claude, let task = session.taskId {
            NSWorkspace.shared.open(RunStore.dir(for: task).appendingPathComponent("result.txt"))
            return
        }
        TerminalJumper.jump(to: session, parent: store.sessions[session.parentId ?? ""])
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { NSLog("launch at login failed: \(error)") }
            objectWillChange.send()
        }
    }

    // MARK: events

    private func handle(_ event: BridgeEvent) {
        let previous = store
        let before = event.sessionId.flatMap { store.sessions[$0] }
        store.apply(event)
        guard let id = event.sessionId, let after = store.sessions[id] else { return }
        showPeek(from: before, to: after)
        let root = after.parentId ?? id
        // An idle_prompt Notification lands on an already idle session, which already chimed when it stopped.
        let askedForInput = after.state == .needsYou && before?.state != .needsYou && before?.state != .idle
        let finishedEverything = Self.isBrewing(root: root, in: previous) && Self.awaitsPrompt(root: root, in: store)
        if playSounds, askedForInput || finishedEverything {
            NSSound(named: "Brewed")?.play()
        }
        recordTotals(after)
        if event.agent == .claude, let path = event.payload["transcript_path"]?.string, !path.isEmpty {
            ingestTranscript(sessionId: id, path: path)
        }
        if event.agent == .agy, event.name == "Result" {
            scheduleAgyUsageRefresh(after: 5)
        }
        if event.agent == .codex, event.name == "Stop" || event.name == "SessionEnd" || event.name == "Result" {
            scheduleCodexUsageRefresh(after: 2)
        }
    }

    private static func isBrewing(root: String, in store: SessionStore) -> Bool {
        store.sessions.values.contains { ($0.id == root || $0.parentId == root) && ($0.state == .working || $0.state == .runningTool) }
    }

    private static func awaitsPrompt(root: String, in store: SessionStore) -> Bool {
        store.sessions[root]?.agent == .claude && store.sessions[root]?.state == .idle && !isBrewing(root: root, in: store)
    }

    private func scheduleAgyUsageRefresh(after delay: TimeInterval) {
        agyUsageRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshAgyUsage() }
        agyUsageRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleCodexUsageRefresh(after delay: TimeInterval) {
        codexUsageRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshCodexUsage() }
        codexUsageRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshCodexUsage() {
        guard !isScanningCodexUsage else { return }
        isScanningCodexUsage = true
        let day = Self.today
        let cache = codexScanCache
        Task { [weak self] in
            let scan = await Task.detached(priority: .utility) {
                CodexUsage.scan(day: day, cache: cache)
            }.value
            guard let self else { return }
            self.isScanningCodexUsage = false
            self.codexScanCache = scan.cache
            if let limits = scan.rateLimits, self.codexUsage != limits {
                self.codexUsage = limits
            }
            if !scan.tokensBySession.isEmpty, day >= self.totals.day {
                var updated = self.totals
                for (sessionId, tokens) in scan.tokensBySession {
                    updated.setCodex(sessionId: sessionId, tokens: tokens, day: day)
                }
                if updated != self.totals {
                    self.totals = updated
                    self.saveTotals()
                }
            }
        }
    }

    private func refreshAgyUsage() {
        guard !isFetchingAgyUsage, let path = Self.findAgyBinary() else { return }
        isFetchingAgyUsage = true
        Task { [weak self] in
            let (resolved, buckets) = await Task.detached(priority: .utility) { () -> (resolved: Bool, buckets: [AgyQuotaBucket]?) in
                // agy -p /usage opens a browser OAuth tab if run before oauth2.googleapis.com resolves after a restart.
                var addrInfo: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo("oauth2.googleapis.com", nil, nil, &addrInfo)
                if let addrInfo {
                    freeaddrinfo(addrInfo)
                }
                guard status == 0 else { return (false, nil) }
                return (true, Self.fetchAgyUsage(executablePath: path))
            }.value
            guard let self else { return }
            self.isFetchingAgyUsage = false
            if !resolved {
                self.scheduleAgyUsageRefresh(after: 10)
            } else if let buckets {
                self.agyUsage = buckets
            }
        }
    }

    private func refreshClaudeUsage() {
        guard !isFetchingClaudeUsage, let path = Self.findClaudeBinary() else { return }
        isFetchingClaudeUsage = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.fetchClaudeUsage(executablePath: path)
            }.value
            guard let self else { return }
            self.isFetchingClaudeUsage = false
            switch result {
            case .limits(let limits):
                self.store.updateRateLimits(limits)
                if self.claudeLoggedOut { self.claudeLoggedOut = false }
            case .authStatus(let loggedIn):
                let loggedOut = !loggedIn
                if self.claudeLoggedOut != loggedOut { self.claudeLoggedOut = loggedOut }
            case .unknown:
                break
            }
        }
    }

    private nonisolated static func findAgyBinary() -> String? {
        let homeLocal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path
        let candidates = ["/opt/homebrew/bin/agy", "/usr/local/bin/agy", homeLocal]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private nonisolated static func findClaudeBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            home.appendingPathComponent(".local/bin/claude").path,
            home.appendingPathComponent(".claude/local/claude").path,
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private nonisolated static func fetchAgyUsage(executablePath: String) -> [AgyQuotaBucket]? {
        guard let data = runUsageCommand(executablePath: executablePath, arguments: ["-p", "/usage", "--output-format", "json"]) else {
            return nil
        }
        return try? AgyUsage.parse(data)
    }

    private nonisolated static func fetchClaudeUsage(executablePath: String) -> ClaudeUsagePollResult {
        let arguments = [
            "-p", "/usage",
            "--output-format", "json",
            "--no-session-persistence",
            "--settings", #"{"disableAllHooks":true}"#,
        ]
        guard let data = runUsageCommand(executablePath: executablePath, arguments: arguments, allowNonZeroExit: true) else {
            return .unknown
        }
        if let limits = ClaudeUsage.parse(data) {
            return .limits(limits)
        }
        guard let authData = runUsageCommand(executablePath: executablePath, arguments: ["auth", "status"], allowNonZeroExit: true),
              let loggedIn = ClaudeUsage.parseAuthStatus(authData) else {
            return .unknown
        }
        return .authStatus(loggedIn)
    }

    private func scanProcesses() {
        guard !isScanningProcesses else { return }
        isScanningProcesses = true
        Task { [weak self] in
            let scan = await Task.detached(priority: .utility) { () -> (ps: String, agy: [AgyProcess])? in
                guard let ps = Self.runOutput("/bin/ps", ["-axo", "pid=,command="]) else { return nil }
                return (ps, Self.interactiveAgy(psOutput: ps))
            }.value
            guard let self else { return }
            self.isScanningProcesses = false
            guard let (ps, procs) = scan else { return }
            self.localModels.update(psOutput: ps)
            var updated = self.store
            updated.syncIdleAgy(procs, now: Date().timeIntervalSince1970)
            if updated != self.store { self.store = updated }
        }
    }

    private nonisolated static func interactiveAgy(psOutput: String) -> [AgyProcess] {
        AgyProcessScan.interactivePids(psOutput: psOutput).map { pid in
            AgyProcess(pid: pid, cwd: processCwd(pid: pid))
        }
    }

    private nonisolated static func processCwd(pid: Int32) -> String? {
        guard let out = runOutput("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"]) else { return nil }
        return out.split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
    }

    private nonisolated static func runOutput(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private nonisolated static func runUsageCommand(
        executablePath: String,
        arguments: [String],
        allowNonZeroExit: Bool = false
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let timeoutWork = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.withLock { $0 = true }
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeoutWork)
        defer { timeoutWork.cancel() }

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeoutWork.cancel()
        guard !timedOut.withLock({ $0 }), process.terminationReason == .exit else { return nil }
        guard allowNonZeroExit || process.terminationStatus == 0 else { return nil }
        return data
    }

    private func showPeek(from before: Session?, to after: Session) {
        var item: PeekItem?
        if after.state == .needsYou, before?.state != .needsYou {
            item = PeekItem(sessionId: after.id, label: "ORDER UP!", color: .tomato,
                            title: "\(after.project) · \(after.agent.displayName)", detail: after.detail ?? "needs you")
        } else if after.state == .failed, before?.state != .failed {
            item = PeekItem(sessionId: after.id, label: "SPILLED", color: .tomato, title: after.rowTitle, detail: subtitle(for: after))
        } else if after.cupReady, before?.cupReady != true, after.parentId != nil {
            let turns = after.turns > 0 ? " · \(after.turns) turns" : ""
            let builder = after.agent == .codex ? "codex builder" : "agy builder"
            item = PeekItem(sessionId: after.id, label: "CUP READY", color: .mint,
                            title: "\(builder) \(after.taskId ?? "") · \(after.project)",
                            detail: "\(subtitle(for: after))\(turns) · back to Claude")
        }
        guard let item else { return }
        peek = item
        peekClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.peek = nil }
        peekClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.peekSeconds, execute: work)
    }

    private func recordTotals(_ s: Session) {
        switch s.agent {
        case .agy:
            totals.setAgy(sessionId: s.id, tokens: s.totalTokens, day: Self.today)
        case .codex:
            totals.setCodex(sessionId: s.id, tokens: s.totalTokens, day: Self.today)
        case .claude:
            return
        }
        saveTotals()
    }

    private func saveTotals() {
        if let data = try? JSONEncoder().encode(totals) {
            try? data.write(to: IslandPaths.totals, options: .atomic)
        }
    }

    private func ingestTranscript(sessionId: String, path: String) {
        let previous = transcriptTasks[sessionId]
        transcriptTasks[sessionId] = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let state = self.transcripts[sessionId] ?? TranscriptState()
            let updated: TranscriptState? = await Task.detached(priority: .utility) {
                Self.readNewLines(path: path, after: state)
            }.value
            guard let updated else { return }
            self.transcripts[sessionId] = updated
            let today = Self.today
            self.store.updateTranscript(sessionId: sessionId, model: updated.tally.model)
            self.totals.setClaude(sessionId: sessionId, tokens: updated.tally.tokens(on: today), day: today)
            self.saveTotals()
        }
    }

    /// Nil when nothing was added. Reads in pieces because transcripts of long sessions grow to hundreds of megabytes.
    private nonisolated static func readNewLines(path: String, after state: TranscriptState) -> TranscriptState? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: state.offset)) != nil else { return nil }
        var next = state
        var reachedEnd = false
        while !reachedEnd {
            autoreleasepool {
                guard let piece = try? handle.read(upToCount: 1 << 20), !piece.isEmpty else {
                    reachedEnd = true
                    return
                }
                next.tally.ingest(piece)
                next.offset += UInt64(piece.count)
            }
        }
        return next.offset > state.offset ? next : nil
    }

    private func replayRunningBuilders() {
        for run in RunStore.all() where run.status == .running && isAliveProcess(run.agyPid) {
            if let link = run.linkEvent { store.apply(link) }
        }
    }

    private func isAliveProcess(_ pid: Int32?) -> Bool {
        guard let pid else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private static var today: String { day(of: Date()) }

    private static func day(of date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Run records are the durable source for builder tokens, so a missing or unreadable totals.json loses nothing.
    private static func loadTotals() -> DailyTotals {
        let today = today
        let saved = (try? Data(contentsOf: IslandPaths.totals)).flatMap { try? JSONDecoder().decode(DailyTotals.self, from: $0) }
        var totals = saved?.day == today ? saved! : DailyTotals(day: today)
        for run in RunStore.all() where day(of: Date(timeIntervalSince1970: run.startedAt)) == today {
            let sessionId = run.conversationId ?? run.task
            let tokens = run.inputTokens + run.outputTokens
            switch run.effectiveAgent {
            case .codex:
                totals.setCodex(sessionId: sessionId, tokens: tokens, day: today)
            case .agy:
                totals.setAgy(sessionId: sessionId, tokens: tokens, day: today)
            case .claude:
                break
            }
        }
        return totals
    }
}
