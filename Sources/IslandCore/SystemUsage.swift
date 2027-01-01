import Foundation

public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// Shares of all cores together, from 0 to 1.
public struct CPULoad: Equatable, Sendable {
    public var user: Double
    public var system: Double
    public var total: Double { user + system }

    public init(user: Double, system: Double) {
        self.user = user
        self.system = system
    }

    /// Nil when no tick passed between the reads. The kernel counters are 32 bit and wrap around, so the differences wrap too.
    public init?(from before: CPUTicks, to after: CPUTicks) {
        let user = Double(after.user &- before.user) + Double(after.nice &- before.nice)
        let system = Double(after.system &- before.system)
        let all = user + system + Double(after.idle &- before.idle)
        guard all > 0 else { return nil }
        self.init(user: user / all, system: system / all)
    }
}

/// Counts memory the way Activity Monitor does: file caches are left out because macOS can drop them at once.
public struct MemoryUsage: Equatable, Sendable {
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    public var totalBytes: UInt64
    public var usedBytes: UInt64 { appBytes + wiredBytes + compressedBytes }
    public var usedShare: Double { Double(usedBytes) / Double(totalBytes) }

    public init(internalPages: UInt64, purgeablePages: UInt64, wiredPages: UInt64, compressedPages: UInt64, pageSize: UInt64, totalBytes: UInt64) {
        appBytes = (internalPages - min(purgeablePages, internalPages)) * pageSize
        wiredBytes = wiredPages * pageSize
        compressedBytes = compressedPages * pageSize
        self.totalBytes = totalBytes
    }
}

/// Bytes that one network interface has moved since it came up.
public struct NetworkCounters: Equatable, Sendable {
    public var received: UInt64
    public var sent: UInt64

    public init(received: UInt64, sent: UInt64) {
        self.received = received
        self.sent = sent
    }
}

public struct NetworkRate: Equatable, Sendable {
    public var downBitsPerSecond: Double
    public var upBitsPerSecond: Double

    /// Nil when no time passed, or when the interface was reset and its counters started over.
    public init?(from before: NetworkCounters, to after: NetworkCounters, seconds: Double) {
        guard seconds > 0, after.received >= before.received, after.sent >= before.sent else { return nil }
        downBitsPerSecond = Double(after.received - before.received) * 8 / seconds
        upBitsPerSecond = Double(after.sent - before.sent) * 8 / seconds
    }

    public static func text(bitsPerSecond: Double) -> String {
        let kilobits = bitsPerSecond / 1000
        if kilobits < 999.5 { return String(format: "%.0f Kb/s", kilobits) }
        if kilobits < 999_950 { return String(format: "%.1f Mb/s", kilobits / 1000) }
        return String(format: "%.1f Gb/s", kilobits / 1_000_000)
    }

    /// At most four characters, for the menu bar: 64K, 1.2M, 100M, 2.5G.
    public static func shortText(bitsPerSecond: Double) -> String {
        let kilobits = bitsPerSecond / 1000
        if kilobits < 999.5 { return String(format: "%.0fK", kilobits) }
        if kilobits < 9950 { return String(format: "%.1fM", kilobits / 1000) }
        if kilobits < 999_500 { return String(format: "%.0fM", kilobits / 1000) }
        return String(format: "%.1fG", kilobits / 1_000_000)
    }
}
