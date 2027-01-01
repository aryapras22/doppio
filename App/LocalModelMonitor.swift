import Darwin
import Foundation
import IOKit
import IslandCore

/// Separate from IslandModel because DoppioApp observes that one, and every poll would redraw the menu bar icon.
@MainActor
final class LocalModelMonitor: ObservableObject {
    struct Row: Identifiable, Equatable, Sendable {
        let pid: Int32
        let name: String
        let isBusy: Bool?
        let memoryBytes: UInt64?
        let gpuPercent: Double?
        /// Of all cores together, the same scale as the CPU tile.
        let cpuPercent: Double?
        var id: Int32 { pid }
    }

    /// Busy nanoseconds since each process started.
    private struct BusyTimes: Sendable {
        let gpu: [Int32: UInt64]
        let cpu: [Int32: UInt64]
        let uptime: TimeInterval
    }

    private struct Reading: Sendable {
        var rows: [Row] = []
        var ollamaNames: [String: String] = [:]
        var busyTimes: BusyTimes?
    }

    @Published private(set) var rows: [Row] = []
    private var last = Reading()
    private var isUpdating = false

    func update(psOutput: String) {
        guard !isUpdating else { return }
        isUpdating = true
        let previous = last
        Task { [weak self] in
            let reading = await Task.detached(priority: .utility) {
                await Self.read(psOutput: psOutput, previous: previous)
            }.value
            guard let self else { return }
            self.isUpdating = false
            self.last = reading
            if reading.rows != self.rows { self.rows = reading.rows }
        }
    }

    private nonisolated static func read(psOutput: String, previous: Reading) async -> Reading {
        let processes = LocalModelScan.processes(psOutput: psOutput)
        guard !processes.isEmpty else { return Reading() }

        var reading = Reading(ollamaNames: previous.ollamaNames)
        if processes.contains(where: { $0.ollamaBlob.map { reading.ollamaNames[$0] == nil } ?? false }) {
            reading.ollamaNames = await fetchOllamaNames()
        }
        let usage = Dictionary(uniqueKeysWithValues: processes.compactMap { process in resourceUsage(of: process.pid).map { (process.pid, $0) } })
        let now = BusyTimes(gpu: gpuTimeByPid(), cpu: usage.mapValues(cpuNanoseconds), uptime: ProcessInfo.processInfo.systemUptime)
        reading.busyTimes = now
        for process in processes {
            let slots = await fetch("http://127.0.0.1:\(process.port)/slots")
            reading.rows.append(Row(
                pid: process.pid,
                name: process.ollamaBlob.map { reading.ollamaNames[$0] ?? "Ollama model" } ?? process.name,
                isBusy: slots.flatMap(LocalModelScan.isBusy),
                memoryBytes: usage[process.pid].map { $0.ri_phys_footprint + loadedWeights(of: process.pid) },
                gpuPercent: busyPercent(pid: process.pid, \.gpu, from: previous.busyTimes, to: now),
                cpuPercent: busyPercent(pid: process.pid, \.cpu, from: previous.busyTimes, to: now)
                    .map { $0 / Double(ProcessInfo.processInfo.activeProcessorCount) }
            ))
        }
        return reading
    }

    private nonisolated static func busyPercent(
        pid: Int32, _ processor: KeyPath<BusyTimes, [Int32: UInt64]>, from previous: BusyTimes?, to current: BusyTimes
    ) -> Double? {
        guard let previous, let before = previous[keyPath: processor][pid], let now = current[keyPath: processor][pid] else { return nil }
        return LocalModelScan.busyPercent(from: before, to: now, seconds: current.uptime - previous.uptime)
    }

    // MARK: servers

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    private nonisolated static func fetch(_ address: String, body: Data? = nil) async -> Data? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
        }
        return try? await session.data(for: request).0
    }

    private nonisolated static func fetchOllamaNames() async -> [String: String] {
        let ollama = "http://127.0.0.1:11434"
        guard let loaded = await fetch("\(ollama)/api/ps") else { return [:] }
        var names: [String: String] = [:]
        for name in LocalModelScan.ollamaLoadedNames(ps: loaded) {
            guard let body = try? JSONEncoder().encode(["model": name]),
                  let show = await fetch("\(ollama)/api/show", body: body),
                  let blob = LocalModelScan.ollamaBlob(show: show) else { continue }
            names[blob] = name
        }
        return names
    }

    // MARK: per-process counters

    /// Its footprint leaves out weights that llama.cpp maps from the model file; `loadedWeights` counts those.
    private nonisolated static func resourceUsage(of pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info : nil
    }

    /// The kernel reports CPU time in clock ticks, which are not nanoseconds on Apple chips.
    private nonisolated static func cpuNanoseconds(_ usage: rusage_info_v4) -> UInt64 {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return (usage.ri_user_time + usage.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    private nonisolated static func loadedWeights(of pid: pid_t) -> UInt64 {
        mappedFiles(of: pid)
            .filter { $0.hasSuffix(".gguf") || $0.contains("/blobs/sha256-") }
            .reduce(0) { $0 + bytesInRAM(ofFile: $1) }
    }

    private nonisolated static func mappedFiles(of pid: pid_t) -> Set<String> {
        // PROC_PIDREGIONPATHINFO2 from XNU, missing in the SDK header. The public flavor also visits every unmapped region, at 90 times the cost.
        let onlyMappedFiles: Int32 = 22
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var paths: Set<String> = []
        var region = proc_regionwithpathinfo()
        var address: UInt64 = 0
        while proc_pidinfo(pid, onlyMappedFiles, address, &region, size) == size {
            paths.insert(withUnsafeBytes(of: region.prp_vip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
            address = region.prp_prinfo.pri_address + region.prp_prinfo.pri_size
        }
        return paths
    }

    /// Checks one page in every 4 MB: within 2 MB of a full count on a 5.5 GB model, for about 1% of the work.
    private nonisolated static func bytesInRAM(ofFile path: String) -> UInt64 {
        let step = 4 << 20
        let file = open(path, O_RDONLY)
        guard file >= 0 else { return 0 }
        defer { close(file) }
        let length = Int(lseek(file, 0, SEEK_END))
        guard length > 0, let map = mmap(nil, length, PROT_READ, MAP_SHARED, file, 0), map != MAP_FAILED else { return 0 }
        defer { munmap(map, length) }
        let samples = stride(from: 0, to: length, by: step)
        let loaded = samples.filter { offset in
            var page: CChar = 0
            return mincore(map + offset, 1, &page) == 0 && Int32(page) & MINCORE_INCORE != 0
        }
        return UInt64(length) * UInt64(loaded.count) / UInt64(samples.underestimatedCount)
    }

    /// Apple does not document these registry keys, so a missing one only hides the GPU value.
    private nonisolated static func gpuTimeByPid() -> [pid_t: UInt64] {
        var times: [pid_t: UInt64] = [:]
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == 0 else { return times }
        defer { IOObjectRelease(accelerators) }
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == 0 else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                // The creator reads "pid 17448, llama-server".
                guard let creator = property("IOUserClientCreator", of: client) as? String,
                      let pid = pid_t(creator.dropFirst("pid ".count).prefix { $0.isNumber }),
                      let usage = property("AppUsage", of: client) as? [[String: Any]] else { continue }
                times[pid, default: 0] += usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }.reduce(0, +)
            }
        }
        return times
    }

    private nonisolated static func property(_ key: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }
}
