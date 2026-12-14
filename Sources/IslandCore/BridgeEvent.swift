import Foundation

public enum Agent: String, Codable, Sendable {
    case claude
    case agy
    case codex
}

public struct BridgeEvent: Codable, Equatable, Sendable {
    public var agent: Agent
    public var name: String
    public var ts: Double
    public var pid: Int32?
    public var terminalApp: String?
    public var itermSessionId: String?
    public var tmuxPane: String?
    public var parentSessionId: String?
    public var payload: JSONValue

    public init(agent: Agent, name: String, ts: Double, pid: Int32? = nil, terminalApp: String? = nil,
                itermSessionId: String? = nil, tmuxPane: String? = nil, parentSessionId: String? = nil, payload: JSONValue) {
        self.agent = agent
        self.name = name
        self.ts = ts
        self.pid = pid
        self.terminalApp = terminalApp
        self.itermSessionId = itermSessionId
        self.tmuxPane = tmuxPane
        self.parentSessionId = parentSessionId
        self.payload = payload
    }

    public var sessionId: String? {
        switch agent {
        case .claude:
            return payload["session_id"]?.string
        case .agy:
            if let id = payload["conversationId"]?.string, !id.isEmpty { return id }
            if let id = payload["conversation_id"]?.string, !id.isEmpty { return id }
            return pid.map { "agy-pid-\($0)" }
        case .codex:
            return nil
        }
    }

    public var cwd: String? {
        switch agent {
        case .claude: payload["cwd"]?.string
        case .agy: payload["workspacePaths"]?.first?.string ?? payload["cwd"]?.string
        case .codex: nil
        }
    }
}

public enum IslandPaths {
    public static var socket: String {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Doppio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("island.sock").path
    }
}

public extension IslandPaths {
    static var totals: URL {
        URL(fileURLWithPath: socket).deletingLastPathComponent().appendingPathComponent("totals.json")
    }
}
