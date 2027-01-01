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
