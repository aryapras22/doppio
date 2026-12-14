import Foundation

public struct CodexStreamEvent: Equatable, Sendable {
    public var type: String
    public var threadId: String?
    public var itemType: String?
    public var tool: String?
    public var status: String?
    public var text: String?
    public var errorMessage: String?
    public var inputTokens: Int?
    public var cachedInputTokens: Int?
    public var outputTokens: Int?

    public init?(line: String) {
        return nil
    }

    public var activeTool: String? {
        nil
    }

    public var isFailure: Bool {
        false
    }
}

public struct CodexRunTally: Equatable, Sendable {
    public var threadId: String?
    public var inputTokens = 0
    public var cachedInputTokens = 0
    public var outputTokens = 0
    public var turns = 0
    public var lastMessage: String?
    public var failed = false
    public var errorMessage: String?

    public init() {}

    public mutating func add(_ event: CodexStreamEvent) {}
}
