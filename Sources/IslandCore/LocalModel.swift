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
        psOutput.split(separator: "\n").compactMap { line in
            guard line.contains("llama-server") else { return nil }
            let tokens = line.split(separator: " ")
            guard tokens.count >= 2, let pid = Int32(tokens[0]),
                  (String(tokens[1]) as NSString).lastPathComponent == "llama-server" else { return nil }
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

    /// `ps` drops the quotes around arguments, so a value with spaces runs until the next flag.
    private static func value(of flags: Set<String>, in args: ArraySlice<Substring>) -> String? {
        guard let flag = args.firstIndex(where: { flags.contains(String($0)) }) else { return nil }
        let words = args[(flag + 1)...].prefix { !$0.hasPrefix("-") }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}
