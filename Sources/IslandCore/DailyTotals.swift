import Foundation

/// Claude, agy, and Codex token totals for one day, stored per session so a restart can refill them from transcripts and run records.
public struct DailyTotals: Codable, Equatable, Sendable {
    public var day: String
    private var claudeTokensBySession: [String: Int] = [:]
    private var agyTokensBySession: [String: Int] = [:]
    private var codexTokensBySession: [String: Int] = [:]

    private enum CodingKeys: String, CodingKey {
        case day, claudeTokensBySession, agyTokensBySession, codexTokensBySession
    }

    public var claudeTokens: Int {
        claudeTokensBySession.values.reduce(0, +)
    }

    public var agyTokens: Int {
        agyTokensBySession.values.reduce(0, +)
    }

    public var codexTokens: Int {
        codexTokensBySession.values.reduce(0, +)
    }

    public init(day: String) { self.day = day }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        claudeTokensBySession = try c.decodeIfPresent([String: Int].self, forKey: .claudeTokensBySession) ?? [:]
        agyTokensBySession = try c.decodeIfPresent([String: Int].self, forKey: .agyTokensBySession) ?? [:]
        codexTokensBySession = try c.decodeIfPresent([String: Int].self, forKey: .codexTokensBySession) ?? [:]
    }

    public mutating func setClaude(sessionId: String, tokens: Int, day today: String) {
        if today != day { self = DailyTotals(day: today) }
        claudeTokensBySession[sessionId] = tokens
    }

    /// Keeps the larger count: a run's tokens only grow, and run.json still says 0 while the run is in progress.
    public mutating func setAgy(sessionId: String, tokens: Int, day today: String) {
        if today != day { self = DailyTotals(day: today) }
        agyTokensBySession[sessionId] = max(agyTokensBySession[sessionId] ?? 0, tokens)
    }

    public mutating func setCodex(sessionId: String, tokens: Int, day today: String) {
        if today != day { self = DailyTotals(day: today) }
        codexTokensBySession[sessionId] = max(codexTokensBySession[sessionId] ?? 0, tokens)
    }
}
