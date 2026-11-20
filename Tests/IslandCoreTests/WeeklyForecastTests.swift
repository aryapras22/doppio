import Foundation
import XCTest
import IslandCore

final class WeeklyForecastTests: XCTestCase {
    private let hour: Double = 3600
    private let day: Double = 24 * 3600
    private let week: Double = 7 * 24 * 3600
    // Mon 2026-11-16 00:00:00 UTC
    private let windowStart: Double = 1_794_787_200
    // Mon 2026-11-23 00:00:00 UTC
    private let resetsAt: Double = 1_795_392_000
    // Thu 2026-11-19 14:00:00 UTC
    private let thu1400UTC: Double = 1_795_096_800

    private func calendar(gmtOffsetHours: Int) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: gmtOffsetHours * 3600)!
        return calendar
    }

    func testConstants() {
        XCTAssertEqual(WeeklyForecast.windowDuration, week)
        XCTAssertEqual(WeeklyForecast.minimumElapsed, hour)
    }

    func testComputeProjectsExhaustionBeforeReset() throws {
        let window = RateLimitWindow(usedPercentage: 25, resetsAt: resetsAt)
        let forecast = try XCTUnwrap(WeeklyForecast.compute(window: window, now: windowStart + day))
        XCTAssertEqual(forecast.projectedExhaustion, windowStart + 4 * day, accuracy: 1e-6)
        XCTAssertTrue(forecast.exhaustsBeforeReset)
    }

    func testComputeProjectsExhaustionAfterReset() throws {
        let window = RateLimitWindow(usedPercentage: 20, resetsAt: resetsAt)
        let forecast = try XCTUnwrap(WeeklyForecast.compute(window: window, now: windowStart + 2 * day))
        XCTAssertEqual(forecast.projectedExhaustion, windowStart + 10 * day, accuracy: 1e-6)
        XCTAssertFalse(forecast.exhaustsBeforeReset)
        XCTAssertEqual(forecast.projectedAtReset, 70, accuracy: 1e-6)
    }

    func testComputeAtMinimumElapsedBoundary() throws {
        let window = RateLimitWindow(usedPercentage: 10, resetsAt: resetsAt)
        let forecast = try XCTUnwrap(WeeklyForecast.compute(window: window, now: windowStart + hour))
        XCTAssertEqual(forecast.projectedExhaustion, windowStart + 10 * hour, accuracy: 1e-6)
        XCTAssertTrue(forecast.exhaustsBeforeReset)
    }

    func testComputeAtHundredPercentUsage() throws {
        let now = windowStart + 2 * day
        let atFull = try XCTUnwrap(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: 100, resetsAt: resetsAt), now: now))
        XCTAssertEqual(atFull.projectedExhaustion, now, accuracy: 1e-6)
        XCTAssertTrue(atFull.exhaustsBeforeReset)

        let overFull = try XCTUnwrap(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: 105, resetsAt: resetsAt), now: now))
        XCTAssertEqual(overFull.projectedExhaustion, now, accuracy: 1e-6)
        XCTAssertTrue(overFull.exhaustsBeforeReset)
    }

    func testComputeAtExactResetBoundaryIsNotBeforeReset() throws {
        let window = RateLimitWindow(usedPercentage: 50, resetsAt: resetsAt)
        let forecast = try XCTUnwrap(WeeklyForecast.compute(window: window, now: windowStart + week / 2))
        XCTAssertEqual(forecast.projectedExhaustion, resetsAt, accuracy: 1e-6)
        XCTAssertFalse(forecast.exhaustsBeforeReset)
    }

    func testComputeReturnsNilForInvalidUsageOrInsufficientElapsed() {
        let validNow = windowStart + 2 * day
        XCTAssertNil(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: 0, resetsAt: resetsAt), now: validNow))
        XCTAssertNil(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: -5, resetsAt: resetsAt), now: validNow))
        XCTAssertNil(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: .nan, resetsAt: resetsAt), now: validNow))
        XCTAssertNil(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: .infinity, resetsAt: resetsAt), now: validNow))
        XCTAssertNil(WeeklyForecast.compute(window: RateLimitWindow(usedPercentage: -.infinity, resetsAt: resetsAt), now: validNow))

        let window = RateLimitWindow(usedPercentage: 25, resetsAt: resetsAt)
        XCTAssertNil(WeeklyForecast.compute(window: window, now: windowStart + hour - 1))
        XCTAssertNil(WeeklyForecast.compute(window: window, now: windowStart))
        XCTAssertNil(WeeklyForecast.compute(window: window, now: windowStart - 60))
    }

    func testTextFormatsBeforeAndAfterResetInGivenCalendar() {
        let beforeReset = WeeklyForecast(projectedExhaustion: thu1400UTC, exhaustsBeforeReset: true)
        XCTAssertEqual(beforeReset.text(calendar: calendar(gmtOffsetHours: 0)), "at this pace: out Thu 14:00")
        XCTAssertEqual(beforeReset.text(calendar: calendar(gmtOffsetHours: -5)), "at this pace: out Thu 09:00")

        let afterReset = WeeklyForecast(projectedExhaustion: resetsAt + day, exhaustsBeforeReset: false, projectedAtReset: 70.4)
        XCTAssertEqual(afterReset.text(calendar: calendar(gmtOffsetHours: 0)), "at this pace: ~70% at reset")
    }

    func testPeekTrackerIgnoresNilAndAfterResetWithoutRecordingWindow() {
        var tracker = WeeklyForecastPeekTracker()
        let window = RateLimitWindow(usedPercentage: 20, resetsAt: resetsAt)
        let afterReset = WeeklyForecast(projectedExhaustion: resetsAt + day, exhaustsBeforeReset: false)

        XCTAssertFalse(tracker.shouldPeek(window: window, forecast: nil))
        XCTAssertNil(tracker.peekedWindowResetsAt)
        XCTAssertFalse(tracker.shouldPeek(window: window, forecast: afterReset))
        XCTAssertNil(tracker.peekedWindowResetsAt)
    }

    func testPeekTrackerTriggersOncePerWindowAcrossRepeatsDipsAndJitter() {
        var tracker = WeeklyForecastPeekTracker()
        let window = RateLimitWindow(usedPercentage: 60, resetsAt: resetsAt)
        let beforeReset = WeeklyForecast(projectedExhaustion: thu1400UTC, exhaustsBeforeReset: true)
        let afterReset = WeeklyForecast(projectedExhaustion: resetsAt + day, exhaustsBeforeReset: false)

        XCTAssertTrue(tracker.shouldPeek(window: window, forecast: beforeReset))
        XCTAssertEqual(tracker.peekedWindowResetsAt, resetsAt)

        XCTAssertFalse(tracker.shouldPeek(window: window, forecast: beforeReset))
        XCTAssertFalse(tracker.shouldPeek(window: window, forecast: afterReset))
        XCTAssertFalse(tracker.shouldPeek(window: window, forecast: nil))
        XCTAssertEqual(tracker.peekedWindowResetsAt, resetsAt)

        XCTAssertFalse(tracker.shouldPeek(window: window, forecast: beforeReset))
        XCTAssertFalse(tracker.shouldPeek(window: RateLimitWindow(usedPercentage: 65, resetsAt: resetsAt + 120), forecast: beforeReset))
        XCTAssertFalse(tracker.shouldPeek(window: RateLimitWindow(usedPercentage: 65, resetsAt: resetsAt - 3599), forecast: beforeReset))
        XCTAssertEqual(tracker.peekedWindowResetsAt, resetsAt)
    }

    func testPeekTrackerTriggersAgainInNextSevenDayWindow() {
        var tracker = WeeklyForecastPeekTracker(peekedWindowResetsAt: resetsAt)
        let nextResetsAt = resetsAt + week
        let nextWindow = RateLimitWindow(usedPercentage: 55, resetsAt: nextResetsAt)
        let beforeReset = WeeklyForecast(projectedExhaustion: nextResetsAt - day, exhaustsBeforeReset: true)

        XCTAssertTrue(tracker.shouldPeek(window: nextWindow, forecast: beforeReset))
        XCTAssertEqual(tracker.peekedWindowResetsAt, nextResetsAt)
        XCTAssertFalse(tracker.shouldPeek(window: nextWindow, forecast: beforeReset))
    }
}
