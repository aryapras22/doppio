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
        0
    }
}

public enum CodexUsage {
    public static var defaultSessionsRoot: URL {
        URL(fileURLWithPath: "")
    }

    public static func parse(
        _ data: Data,
        fallbackSessionId: String? = nil,
        calendar: Calendar = .current
    ) -> CodexSessionSnapshot {
        CodexSessionSnapshot()
    }

    public static func parse(
        contentsOf url: URL,
        calendar: Calendar = .current
    ) -> CodexSessionSnapshot? {
        nil
    }

    public static func scan(
        sessionsRoot: URL = defaultSessionsRoot,
        day: String,
        calendar: Calendar = .current
    ) -> (rateLimits: RateLimits?, tokensBySession: [String: Int]) {
        (nil, [:])
    }
}
