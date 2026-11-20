import Foundation

public struct WeeklyForecast: Equatable, Sendable {
    public static let windowDuration: Double = 7 * 24 * 3600
    public static let minimumElapsed: Double = 3600

    public let projectedExhaustion: Double
    public let exhaustsBeforeReset: Bool
    public let projectedAtReset: Double

    public init(projectedExhaustion: Double, exhaustsBeforeReset: Bool, projectedAtReset: Double = 0) {
        self.projectedExhaustion = projectedExhaustion
        self.exhaustsBeforeReset = exhaustsBeforeReset
        self.projectedAtReset = projectedAtReset
    }

    public static func compute(window: RateLimitWindow, now: Double = Date().timeIntervalSince1970) -> WeeklyForecast? {
        guard window.usedPercentage.isFinite, window.usedPercentage > 0 else {
            return nil
        }

        let windowStart = window.resetsAt - windowDuration
        let elapsed = now - windowStart
        guard elapsed >= minimumElapsed else {
            return nil
        }

        let pace = window.usedPercentage / elapsed
        let projectedExhaustion = now + max(0, 100 - window.usedPercentage) / pace
        let exhaustsBeforeReset = projectedExhaustion < window.resetsAt
        let projectedAtReset = window.usedPercentage * windowDuration / elapsed
        return WeeklyForecast(
            projectedExhaustion: projectedExhaustion,
            exhaustsBeforeReset: exhaustsBeforeReset,
            projectedAtReset: projectedAtReset
        )
    }

    public func text(calendar: Calendar = .current) -> String {
        guard exhaustsBeforeReset else {
            return "at this pace: ~\(Int(projectedAtReset.rounded()))% at reset"
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE HH:mm"
        let formattedDate = formatter.string(from: Date(timeIntervalSince1970: projectedExhaustion))
        return "at this pace: out \(formattedDate)"
    }
}

public struct WeeklyForecastPeekTracker: Equatable, Sendable {
    public private(set) var peekedWindowResetsAt: Double?

    public init(peekedWindowResetsAt: Double? = nil) {
        self.peekedWindowResetsAt = peekedWindowResetsAt
    }

    public mutating func shouldPeek(window: RateLimitWindow, forecast: WeeklyForecast?) -> Bool {
        guard let forecast, forecast.exhaustsBeforeReset else {
            return false
        }

        if let previous = peekedWindowResetsAt, abs(previous - window.resetsAt) < 3600 {
            return false
        }

        peekedWindowResetsAt = window.resetsAt
        return true
    }
}
