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
        guard let data = line.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let type = json["type"]?.string, !type.isEmpty else { return nil }
        self.type = type
        let item = json["item"]
        threadId = json["thread_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        itemType = item?["type"]?.string
        tool = item?["tool"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        status = item?["status"]?.string
        text = itemType == "agent_message" ? item?["text"]?.string : nil
        errorMessage = json["error"]?["message"]?.string
            ?? json["error"]?.string
            ?? (type == "error" ? json["message"]?.string : nil)
        let usage = json["usage"]
        inputTokens = usage?["input_tokens"]?.number.map(Int.init)
        cachedInputTokens = usage?["cached_input_tokens"]?.number.map(Int.init)
        outputTokens = usage?["output_tokens"]?.number.map(Int.init)
    }

    public var activeTool: String? {
        guard type == "item.started" || type == "item.updated", let itemType else { return nil }
        if let status, status != "in_progress" { return nil }
        switch itemType {
        case "command_execution", "file_change", "web_search", "collab_tool_call":
            return itemType
        case "mcp_tool_call":
            return tool ?? "mcp_tool_call"
        default:
            return nil
        }
    }

    public var isFailure: Bool {
        type == "turn.failed" || type == "error"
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

    public mutating func add(_ event: CodexStreamEvent) {
        if let id = event.threadId, !id.isEmpty {
            threadId = id
        }
        if event.type == "item.completed", event.itemType == "agent_message", let text = event.text, !text.isEmpty {
            lastMessage = text
        }
        if event.isFailure {
            failed = true
            if let message = event.errorMessage, !message.isEmpty {
                errorMessage = message
            }
        }
        if event.type == "turn.completed" {
            turns += 1
            let rawInput = event.inputTokens ?? 0
            let cached = event.cachedInputTokens ?? 0
            // Codex input_tokens includes cached_input_tokens; count only non-cached input so cache reads do not inflate totals.
            inputTokens += max(0, rawInput - cached)
            cachedInputTokens += cached
            outputTokens += event.outputTokens ?? 0
        }
    }
}
