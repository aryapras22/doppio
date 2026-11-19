import Foundation

public struct AgyProcess: Equatable, Sendable {
    public var pid: Int32
    public var cwd: String?

    public init(pid: Int32, cwd: String?) {
        self.pid = pid
        self.cwd = cwd
    }
}

public enum AgyProcessScan {
    public static func interactivePids(psOutput: String) -> [Int32] {
        psOutput.split(whereSeparator: \.isNewline).compactMap { line in
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 2, let pid = Int32(tokens[0]) else { return nil }
            guard (String(tokens[1]) as NSString).lastPathComponent == "agy" else { return nil }
            let args = tokens.dropFirst(2)
            if let first = args.first, !first.hasPrefix("-") { return nil }
            let hasPromptFlag = args.contains { arg in
                let flag = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? arg[...]
                return flag == "-p" || flag == "--print" || flag == "--prompt"
            }
            return hasPromptFlag ? nil : pid
        }
    }
}
