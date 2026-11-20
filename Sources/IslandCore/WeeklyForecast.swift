import Foundation

public struct WeeklyForecast: Equatable, Sendable {
    public static let windowDuration: Double = 0
    public static let minimumElapsed: Double = 0

    public let projectedExhaustion: Double
    public let exhaustsBeforeReset: Bool

    public init(projectedExhaustion: Double, exhaustsBeforeReset: Bool) {
        self.projectedExhaustion = projectedExhaustion
        self.exhaustsBeforeReset = exhaustsBeforeReset
    }

    public static func compute(window: RateLimitWindow, now: Double = Date().timeIntervalSince1970) -> WeeklyForecast? {
        nil
    }

    public func text(calendar: Calendar = .current) -> String {
        ""
    }
}

public struct WeeklyForecastPeekTracker: Equatable, Sendable {
    public private(set) var peekedWindowResetsAt: Double?

    public init(peekedWindowResetsAt: Double? = nil) {
        self.peekedWindowResetsAt = peekedWindowResetsAt
    }

    public mutating func shouldPeek(window: RateLimitWindow, forecast: WeeklyForecast?) -> Bool {
        false
    }
}
