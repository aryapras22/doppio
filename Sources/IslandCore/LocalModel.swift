import Foundation

public struct LocalModelProcess: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var port: Int
    /// Ollama runs each loaded model as its own llama-server on a hash-named file, so the real name has to come from its API.
    public var ollamaBlob: String?

    public init(pid: Int32, name: String, port: Int, ollamaBlob: String? = nil) {
        self.pid = pid
        self.name = name
        self.port = port
        self.ollamaBlob = ollamaBlob
    }
}

public enum LocalModelScan {
    private static let llamaServerDefaultPort = 8080

    public static func processes(psOutput: String) -> [LocalModelProcess] {
        // Runs every 5 seconds over 160 KB of text: splitting it as bytes takes a tenth of the work of splitting Characters.
        psOutput.utf8.split(separator: UInt8(ascii: "\n")).compactMap { line in
            let start = line.split(separator: UInt8(ascii: " "), maxSplits: 2)
            guard start.count >= 2, let pid = Int32(Substring(start[0])) else { return nil }
            let executable = Substring(start[1])
            guard executable == "llama-server" || executable.hasSuffix("/llama-server") else { return nil }
            let tokens = Substring(line).split(separator: " ")
            let args = tokens.dropFirst(2)
            let path = value(of: ["-m", "--model"], in: args)
            let fileName = path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            return LocalModelProcess(
                pid: pid,
                name: value(of: ["-a", "--alias"], in: args) ?? fileName ?? "llama-server",
                port: value(of: ["--port"], in: args).flatMap { Int($0) } ?? llamaServerDefaultPort,
                ollamaBlob: path.flatMap { $0.contains("/blobs/sha256-") ? $0 : nil }
            )
        }
    }

    /// Nil when the server gives no slot list, for example while the model is still loading.
    public static func isBusy(slots: Data) -> Bool? {
        struct Slot: Decodable { let is_processing: Bool }
        return (try? JSONDecoder().decode([Slot].self, from: slots))?.contains { $0.is_processing }
    }

    public static func ollamaLoadedNames(ps: Data) -> [String] {
        struct Response: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]
        }
        return (try? JSONDecoder().decode(Response.self, from: ps))?.models.map(\.name) ?? []
    }

    public static func ollamaBlob(show: Data) -> String? {
        struct Response: Decodable { let modelfile: String }
        return (try? JSONDecoder().decode(Response.self, from: show))?.modelfile
            .split(separator: "\n").first { $0.hasPrefix("FROM ") }
            .map { String($0.dropFirst("FROM ".count)) }
    }

    /// Use of one processor, from a counter of busy nanoseconds. The GPU counter drops when a process closes a GPU client, so a negative change counts as no use.
    public static func busyPercent(from previous: UInt64, to current: UInt64, seconds: Double) -> Double {
        guard current > previous, seconds > 0 else { return 0 }
        return Double(current - previous) / 1e9 / seconds * 100
    }

    /// `ps` drops the quotes around arguments, so a value with spaces runs until the next flag.
    private static func value(of flags: Set<String>, in args: ArraySlice<Substring>) -> String? {
        guard let flag = args.firstIndex(where: { flags.contains(String($0)) }) else { return nil }
        let words = args[(flag + 1)...].prefix { !$0.hasPrefix("-") }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}
