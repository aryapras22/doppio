import Foundation

public extension IslandPaths {
    static var ledger: URL {
        URL(fileURLWithPath: "")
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
        self.days = [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode([String: DayTokens]())
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        ""
    }

    public mutating func record(day: String, claude: Int, agy: Int) {}

    public mutating func merge(_ totals: DailyTotals) {}

    public mutating func merge(_ other: TokenLedger) {}

    public static func load(from url: URL = IslandPaths.ledger) -> TokenLedger? {
        nil
    }

    public func save(to url: URL = IslandPaths.ledger) {}

    public static func backfill(
        claudeProjectsRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true),
        runs: [RunRecord] = RunStore.all(),
        calendar: Calendar = .current
    ) -> TokenLedger {
        TokenLedger()
    }

    public func rollup(period: LedgerPeriod, containing anchor: Date, calendar: Calendar = .current) -> LedgerRollup {
        LedgerRollup(period: period, title: "", claudeTotal: 0, agyTotal: 0, buckets: [])
    }

    public static func step(_ date: Date, period: LedgerPeriod, delta: Int, calendar: Calendar = .current) -> Date {
        Date(timeIntervalSince1970: 0)
    }
}
