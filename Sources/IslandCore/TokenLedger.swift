import Foundation

public extension IslandPaths {
    static var ledger: URL {
        URL(fileURLWithPath: socket).deletingLastPathComponent().appendingPathComponent("ledger.json")
    }
}

public struct DayTokens: Codable, Equatable, Sendable {
    public var claude: Int
    public var agy: Int

    public init(claude: Int = 0, agy: Int = 0) {
        self.claude = claude
        self.agy = agy
    }
}

public enum LedgerPeriod: String, CaseIterable, Equatable, Sendable {
    case day, week, month, year
}

public struct LedgerBucket: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var claude: Int
    public var agy: Int

    public init(id: String, label: String, claude: Int, agy: Int) {
        self.id = id
        self.label = label
        self.claude = claude
        self.agy = agy
    }
}

public struct LedgerRollup: Equatable, Sendable {
    public var period: LedgerPeriod
    public var title: String
    public var claudeTotal: Int
    public var agyTotal: Int
    public var buckets: [LedgerBucket]

    public init(period: LedgerPeriod, title: String, claudeTotal: Int, agyTotal: Int, buckets: [LedgerBucket]) {
        self.period = period
        self.title = title
        self.claudeTotal = claudeTotal
        self.agyTotal = agyTotal
        self.buckets = buckets
    }
}

public struct TokenLedger: Codable, Equatable, Sendable {
    public var days: [String: DayTokens]

    public init(days: [String: DayTokens] = [:]) {
        self.days = days
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.days = try container.decode([String: DayTokens].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(days)
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let cal = isoCalendar(from: calendar)
        let components = cal.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return ""
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public mutating func record(day: String, claude: Int, agy: Int) {
        if let existing = days[day] {
            days[day] = DayTokens(
                claude: max(existing.claude, claude),
                agy: max(existing.agy, agy)
            )
        } else if claude > 0 || agy > 0 {
            days[day] = DayTokens(claude: max(0, claude), agy: max(0, agy))
        }
    }

    public mutating func merge(_ totals: DailyTotals) {
        record(day: totals.day, claude: totals.claudeTokens, agy: totals.agyTokens)
    }

    public mutating func merge(_ other: TokenLedger) {
        for (day, tokens) in other.days {
            record(day: day, claude: tokens.claude, agy: tokens.agy)
        }
    }

    public static func load(from url: URL = IslandPaths.ledger) -> TokenLedger? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TokenLedger.self, from: data)
    }

    public func save(to url: URL = IslandPaths.ledger) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func backfill(
        claudeProjectsRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true),
        runs: [RunRecord] = RunStore.all(),
        calendar: Calendar = .current
    ) -> TokenLedger {
        var ledger = TokenLedger()

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: claudeProjectsRoot.path, isDirectory: &isDir), isDir.boolValue {
            var jsonlFiles: [URL] = []
            if let enumerator = FileManager.default.enumerator(
                at: claudeProjectsRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsPackageDescendants]
            ) {
                for case let fileURL as URL in enumerator {
                    guard fileURL.pathExtension == "jsonl" else { continue }
                    let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                    if values?.isRegularFile == true {
                        jsonlFiles.append(fileURL)
                    }
                }
            }
            jsonlFiles.sort { $0.path < $1.path }

            var tally = TranscriptTally(calendar: Self.isoCalendar(from: calendar))
            let chunkSize = 65_536
            for fileURL in jsonlFiles {
                guard let handle = try? FileHandle(forReadingFrom: fileURL) else { continue }
                defer { try? handle.close() }
                while true {
                    let readChunk = autoreleasepool { () -> Bool in
                        guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                            return false
                        }
                        tally.ingest(chunk)
                        return true
                    }
                    if !readChunk { break }
                }
                autoreleasepool {
                    tally.flush()
                }
            }
            for (day, claudeTokens) in tally.tokensByDay {
                ledger.record(day: day, claude: claudeTokens, agy: 0)
            }
        }

        var agyByDayAndKey: [String: [String: Int]] = [:]
        for run in runs {
            let day = dayKey(for: Date(timeIntervalSince1970: run.startedAt), calendar: calendar)
            let key = run.conversationId ?? run.task
            let tokens = run.inputTokens + run.outputTokens
            agyByDayAndKey[day, default: [:]][key] = max(agyByDayAndKey[day, default: [:]][key] ?? 0, tokens)
        }
        for (day, byKey) in agyByDayAndKey {
            let total = byKey.values.reduce(0, +)
            ledger.record(day: day, claude: 0, agy: total)
        }

        return ledger
    }

    public func rollup(period: LedgerPeriod, containing anchor: Date, calendar: Calendar = .current) -> LedgerRollup {
        let cal = Self.isoCalendar(from: calendar)
        let anchorDay = cal.startOfDay(for: anchor)

        let title: String
        let buckets: [LedgerBucket]

        switch period {
        case .day:
            let id = Self.dayKey(for: anchorDay, calendar: cal)
            let entry = days[id]
            let label = Self.format(anchorDay, format: "MMM d", calendar: cal)
            title = Self.format(anchorDay, format: "MMM d, yyyy", calendar: cal)
            buckets = [
                LedgerBucket(id: id, label: label, claude: entry?.claude ?? 0, agy: entry?.agy ?? 0)
            ]

        case .week:
            let weekday = cal.component(.weekday, from: anchorDay)
            let offsetFromMonday = (weekday + 5) % 7
            let monday = cal.date(byAdding: .day, value: -offsetFromMonday, to: anchorDay) ?? anchorDay
            let sunday = cal.date(byAdding: .day, value: 6, to: monday) ?? monday
            let weekdayLabels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

            buckets = (0..<7).map { offset in
                let date = cal.date(byAdding: .day, value: offset, to: monday) ?? monday
                let id = Self.dayKey(for: date, calendar: cal)
                let entry = days[id]
                return LedgerBucket(
                    id: id,
                    label: weekdayLabels[offset],
                    claude: entry?.claude ?? 0,
                    agy: entry?.agy ?? 0
                )
            }

            let startYear = cal.component(.year, from: monday)
            let endYear = cal.component(.year, from: sunday)
            if startYear == endYear {
                let startText = Self.format(monday, format: "MMM d", calendar: cal)
                let endText = Self.format(sunday, format: "MMM d, yyyy", calendar: cal)
                title = "\(startText) - \(endText)"
            } else {
                let startText = Self.format(monday, format: "MMM d, yyyy", calendar: cal)
                let endText = Self.format(sunday, format: "MMM d, yyyy", calendar: cal)
                title = "\(startText) - \(endText)"
            }

        case .month:
            let comps = cal.dateComponents([.year, .month], from: anchorDay)
            let year = comps.year ?? 1970
            let month = comps.month ?? 1
            let firstOfMonth = cal.date(from: DateComponents(year: year, month: month, day: 1)) ?? anchorDay
            let dayRange = cal.range(of: .day, in: .month, for: firstOfMonth) ?? 1..<29

            title = Self.format(firstOfMonth, format: "MMMM yyyy", calendar: cal)
            buckets = dayRange.map { day in
                let id = String(format: "%04d-%02d-%02d", year, month, day)
                let entry = days[id]
                return LedgerBucket(
                    id: id,
                    label: "\(day)",
                    claude: entry?.claude ?? 0,
                    agy: entry?.agy ?? 0
                )
            }

        case .year:
            let year = cal.component(.year, from: anchorDay)
            let monthLabels = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            title = String(format: "%04d", year)
            buckets = (1...12).map { month in
                let firstOfMonth = cal.date(from: DateComponents(year: year, month: month, day: 1)) ?? anchorDay
                let dayRange = cal.range(of: .day, in: .month, for: firstOfMonth) ?? 1..<29
                var claude = 0
                var agy = 0
                for day in dayRange {
                    let key = String(format: "%04d-%02d-%02d", year, month, day)
                    if let entry = days[key] {
                        claude += entry.claude
                        agy += entry.agy
                    }
                }
                return LedgerBucket(
                    id: String(format: "%04d-%02d", year, month),
                    label: monthLabels[month - 1],
                    claude: claude,
                    agy: agy
                )
            }
        }

        let claudeTotal = buckets.reduce(0) { $0 + $1.claude }
        let agyTotal = buckets.reduce(0) { $0 + $1.agy }
        return LedgerRollup(
            period: period,
            title: title,
            claudeTotal: claudeTotal,
            agyTotal: agyTotal,
            buckets: buckets
        )
    }

    public static func step(_ date: Date, period: LedgerPeriod, delta: Int, calendar: Calendar = .current) -> Date {
        let stepped: Date? = switch period {
        case .day: calendar.date(byAdding: .day, value: delta, to: date)
        case .week: calendar.date(byAdding: .day, value: delta * 7, to: date)
        case .month: calendar.date(byAdding: .month, value: delta, to: date)
        case .year: calendar.date(byAdding: .year, value: delta, to: date)
        }
        return stepped ?? date
    }

    private static func isoCalendar(from calendar: Calendar) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        cal.firstWeekday = 2
        cal.locale = Locale(identifier: "en_US_POSIX")
        return cal
    }

    private static func format(_ date: Date, format: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
