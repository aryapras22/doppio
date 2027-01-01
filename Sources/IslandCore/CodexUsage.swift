import Foundation

public struct CodexSessionSnapshot: Equatable, Sendable {
    public var sessionId: String?
    public var rateLimits: RateLimits?
    public var rateLimitsAt: Double?
    public var tokensByDay: [String: Int]

    public init(
        sessionId: String? = nil,
        rateLimits: RateLimits? = nil,
        rateLimitsAt: Double? = nil,
        tokensByDay: [String: Int] = [:]
    ) {
        self.sessionId = sessionId
        self.rateLimits = rateLimits
        self.rateLimitsAt = rateLimitsAt
        self.tokensByDay = tokensByDay
    }

    public func tokens(on day: String) -> Int {
        tokensByDay[day, default: 0]
    }
}

public enum CodexApprovalsReviewer: String, Codable, Equatable, Sendable {
    case user = "user"
    case autoReview = "auto_review"
}

public enum CodexUsage {
    public static var defaultSessionsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    private static let isoWithFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWithoutFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
    private static let threadSettingsAppliedBytes = Data("thread_settings_applied".utf8)

    public static func approvalsReviewer(_ data: Data) -> CodexApprovalsReviewer {
        let decoder = JSONDecoder()
        var reviewer: CodexApprovalsReviewer = .user

        for slice in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard slice.range(of: threadSettingsAppliedBytes) != nil else { continue }
            let lineData = Data(slice)
            guard let line = try? decoder.decode(ThreadSettingsLine.self, from: lineData),
                  line.type == "event_msg",
                  line.payload?.type == "thread_settings_applied",
                  let raw = line.payload?.thread_settings?.approvals_reviewer,
                  let parsed = CodexApprovalsReviewer(rawValue: raw) else {
                continue
            }
            reviewer = parsed
        }
        return reviewer
    }

    public static func approvalsReviewer(contentsOf url: URL) -> CodexApprovalsReviewer {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true,
              let data = try? Data(contentsOf: url) else {
            return .user
        }
        return approvalsReviewer(data)
    }

    public static func parse(
        _ data: Data,
        fallbackSessionId: String? = nil,
        calendar: Calendar = .current
    ) -> CodexSessionSnapshot {
        let cal = isoCalendar(from: calendar)
        let decoder = JSONDecoder()

        var metaId: String?
        var metaSessionId: String?
        var maxCumulativeByDay: [String: Int] = [:]
        var bestRateLimits: RateLimits?
        var bestRateLimitsAt: Double?

        for slice in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let lineData = Data(slice)
            guard let probe = try? decoder.decode(TypeProbe.self, from: lineData) else { continue }

            switch probe.type {
            case "session_meta":
                guard let meta = try? decoder.decode(SessionMetaLine.self, from: lineData),
                      let payload = meta.payload else { continue }
                if metaId == nil, let id = payload.id, !id.isEmpty {
                    metaId = id
                }
                if metaSessionId == nil, let sid = payload.session_id, !sid.isEmpty {
                    metaSessionId = sid
                }

            case "event_msg":
                guard let eventProbe = try? decoder.decode(EventTypeProbe.self, from: lineData),
                      eventProbe.payload?.type == "token_count",
                      let line = try? decoder.decode(TokenCountLine.self, from: lineData),
                      let ts = line.timestamp,
                      let date = parseTimestamp(ts) else { continue }

                if let usage = line.payload?.info?.total_token_usage,
                   let cumulative = nonCachedTokens(from: usage),
                   let dayKey = dayKey(for: date, calendar: cal) {
                    maxCumulativeByDay[dayKey] = max(maxCumulativeByDay[dayKey] ?? 0, cumulative)
                }

                if let rawLimits = line.payload?.rate_limits,
                   let limits = parseRateLimits(rawLimits) {
                    let eventTime = date.timeIntervalSince1970
                    if bestRateLimitsAt == nil || eventTime >= bestRateLimitsAt! {
                        bestRateLimits = limits
                        bestRateLimitsAt = eventTime
                    }
                }

            default:
                continue
            }
        }

        var tokensByDay: [String: Int] = [:]
        var previousMax = 0
        for day in maxCumulativeByDay.keys.sorted() {
            let dayMax = maxCumulativeByDay[day]!
            let delta = max(0, dayMax - previousMax)
            if delta > 0 {
                tokensByDay[day] = delta
            }
            previousMax = max(previousMax, dayMax)
        }

        let resolvedFallback = fallbackSessionId.flatMap { $0.isEmpty ? nil : $0 }
        return CodexSessionSnapshot(
            sessionId: metaId ?? metaSessionId ?? resolvedFallback,
            rateLimits: bestRateLimits,
            rateLimitsAt: bestRateLimitsAt,
            tokensByDay: tokensByDay
        )
    }

    public static func parse(
        contentsOf url: URL,
        calendar: Calendar = .current
    ) -> CodexSessionSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let fallback = url.deletingPathExtension().lastPathComponent
        return parse(data, fallbackSessionId: fallback, calendar: calendar)
    }

    public struct CachedSnapshot: Sendable {
        let modifiedAt: Date
        let size: Int
        let timeZone: TimeZone
        let snapshot: CodexSessionSnapshot
    }

    /// Pass the returned cache to the next scan: a day's logs reach tens of MB, and only changed files need parsing again.
    public static func scan(
        sessionsRoot: URL = defaultSessionsRoot,
        day: String,
        calendar: Calendar = .current,
        cache: [String: CachedSnapshot] = [:]
    ) -> (rateLimits: RateLimits?, tokensBySession: [String: Int], cache: [String: CachedSnapshot]) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sessionsRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return (nil, [:], [:])
        }

        struct CandidateFile {
            let url: URL
            let resolvedPath: String
            let modifiedAt: Date
            let size: Int
        }

        var files: [CandidateFile] = []
        if let enumerator = FileManager.default.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }
                files.append(CandidateFile(
                    url: fileURL,
                    resolvedPath: fileURL.resolvingSymlinksInPath().standardizedFileURL.path,
                    modifiedAt: values?.contentModificationDate ?? .distantPast,
                    size: values?.fileSize ?? 0
                ))
            }
        }
        guard !files.isEmpty else { return (nil, [:], [:]) }

        files.sort {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.resolvedPath < $1.resolvedPath
        }

        let startOfDay = parseDayStart(day, calendar: calendar)
        let dayDirPrefix = dayDirectoryPrefix(sessionsRoot: sessionsRoot, day: day)

        var bestRateLimits: RateLimits?
        var bestRateLimitsAt: Double?
        var tokensBySession: [String: Int] = [:]
        var scannedPaths: Set<String> = []
        var usedCache: [String: CachedSnapshot] = [:]

        func snapshot(of file: CandidateFile) -> CodexSessionSnapshot? {
            if let hit = cache[file.resolvedPath], hit.modifiedAt == file.modifiedAt, hit.size == file.size, hit.timeZone == calendar.timeZone {
                usedCache[file.resolvedPath] = hit
                return hit.snapshot
            }
            guard let parsed = parse(contentsOf: file.url, calendar: calendar) else { return nil }
            usedCache[file.resolvedPath] = CachedSnapshot(modifiedAt: file.modifiedAt, size: file.size, timeZone: calendar.timeZone, snapshot: parsed)
            return parsed
        }

        func record(_ snapshot: CodexSessionSnapshot, includeTokens: Bool) {
            if includeTokens, let sessionId = snapshot.sessionId, !sessionId.isEmpty {
                let dayTokens = snapshot.tokens(on: day)
                if dayTokens > 0 {
                    tokensBySession[sessionId] = max(tokensBySession[sessionId] ?? 0, dayTokens)
                }
            }
            if let limits = snapshot.rateLimits, let at = snapshot.rateLimitsAt {
                if let currentAt = bestRateLimitsAt {
                    if at > currentAt {
                        bestRateLimits = limits
                        bestRateLimitsAt = at
                    }
                } else {
                    bestRateLimits = limits
                    bestRateLimitsAt = at
                }
            }
        }

        for file in files {
            let inDayDir = dayDirPrefix.map { file.resolvedPath.hasPrefix($0) } ?? false
            let modifiedOnOrAfterDay = startOfDay.map { file.modifiedAt >= $0 } ?? true
            guard inDayDir || modifiedOnOrAfterDay else { continue }
            scannedPaths.insert(file.resolvedPath)
            if let snapshot = snapshot(of: file) {
                record(snapshot, includeTokens: true)
            }
        }

        // Fall back to recent pre-day files so weekly/5-hour quotas still appear before any session runs today.
        let maxFallbackFiles = 50
        var fallbackScanned = 0
        for file in files {
            if scannedPaths.contains(file.resolvedPath) { continue }
            if let currentAt = bestRateLimitsAt, file.modifiedAt.timeIntervalSince1970 < currentAt {
                break
            }
            guard fallbackScanned < maxFallbackFiles else { break }
            fallbackScanned += 1
            if let snapshot = snapshot(of: file) {
                record(snapshot, includeTokens: false)
            }
        }

        return (bestRateLimits, tokensBySession, usedCache)
    }

    private static func nonCachedTokens(from usage: RawTokenUsage) -> Int? {
        if let input = usage.input_tokens, let output = usage.output_tokens {
            return max(0, input - (usage.cached_input_tokens ?? 0)) + max(0, output)
        }
        if let total = usage.total_tokens {
            return max(0, total)
        }
        if usage.input_tokens != nil || usage.output_tokens != nil {
            return max(0, (usage.input_tokens ?? 0) - (usage.cached_input_tokens ?? 0)) + max(0, usage.output_tokens ?? 0)
        }
        return nil
    }

    private static func parseRateLimits(_ raw: RawRateLimits) -> RateLimits? {
        if let limitId = raw.limit_id, limitId != "codex" {
            return nil
        }
        var fiveHour: RateLimitWindow?
        var sevenDay: RateLimitWindow?
        for slot in [raw.primary, raw.secondary].compactMap({ $0 }) {
            guard let used = slot.used_percent, used.isFinite,
                  let resetsAt = slot.resets_at, resetsAt.isFinite,
                  let windowMinutes = slot.window_minutes else {
                continue
            }
            let window = RateLimitWindow(usedPercentage: used, resetsAt: resetsAt)
            switch windowMinutes {
            case 300: fiveHour = window
            case 10080: sevenDay = window
            default: continue
            }
        }
        guard fiveHour != nil || sevenDay != nil else { return nil }
        return RateLimits(fiveHour: fiveHour, sevenDay: sevenDay)
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        if let date = try? isoWithFractional.parse(value) {
            return date
        }
        return try? isoWithoutFractional.parse(value)
    }

    private static func isoCalendar(from calendar: Calendar) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        cal.locale = Locale(identifier: "en_US_POSIX")
        return cal
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String? {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func parseDayStart(_ day: String, calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2]) else {
            return nil
        }
        return isoCalendar(from: calendar).date(from: DateComponents(year: year, month: month, day: dayNum))
    }

    private static func dayDirectoryPrefix(sessionsRoot: URL, day: String) -> String? {
        let parts = day.split(separator: "-")
        guard parts.count == 3 else { return nil }
        let dir = sessionsRoot
            .resolvingSymlinksInPath()
            .appendingPathComponent(String(parts[0]), isDirectory: true)
            .appendingPathComponent(String(parts[1]), isDirectory: true)
            .appendingPathComponent(String(parts[2]), isDirectory: true)
            .standardizedFileURL
            .path
        return dir.hasSuffix("/") ? dir : dir + "/"
    }

    private struct TypeProbe: Decodable {
        let type: String?
    }

    private struct SessionMetaLine: Decodable {
        let payload: Payload?

        struct Payload: Decodable {
            let id: String?
            let session_id: String?
        }
    }

    private struct EventTypeProbe: Decodable {
        let payload: Payload?

        struct Payload: Decodable {
            let type: String?
        }
    }

    private struct TokenCountLine: Decodable {
        let timestamp: String?
        let payload: Payload?

        struct Payload: Decodable {
            let info: RawTokenInfo?
            let rate_limits: RawRateLimits?
        }
    }

    private struct RawTokenInfo: Decodable {
        let total_token_usage: RawTokenUsage?
    }

    private struct RawTokenUsage: Decodable {
        let input_tokens: Int?
        let cached_input_tokens: Int?
        let output_tokens: Int?
        let total_tokens: Int?
    }

    private struct RawRateLimits: Decodable {
        let limit_id: String?
        let primary: RawRateLimitWindow?
        let secondary: RawRateLimitWindow?
    }

    private struct RawRateLimitWindow: Decodable {
        let used_percent: Double?
        let window_minutes: Int?
        let resets_at: Double?
    }

    private struct ThreadSettingsLine: Decodable {
        let type: String?
        let payload: Payload?

        struct Payload: Decodable {
            let type: String?
            let thread_settings: ThreadSettings?
        }

        struct ThreadSettings: Decodable {
            let approvals_reviewer: String?
        }
    }
}
