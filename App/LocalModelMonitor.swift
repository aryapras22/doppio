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
        var id: Int32 { pid }
    }

    private struct GPUReading: Sendable {
        let nanosecondsByPid: [Int32: UInt64]
        let uptime: TimeInterval
    }

    private struct Reading: Sendable {
        var rows: [Row] = []
        var ollamaNames: [String: String] = [:]
        var gpu: GPUReading?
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
        let gpu = GPUReading(nanosecondsByPid: gpuTimeByPid(), uptime: ProcessInfo.processInfo.systemUptime)
        reading.gpu = gpu
        for process in processes {
            let slots = await fetch("http://127.0.0.1:\(process.port)/slots")
            reading.rows.append(Row(
                pid: process.pid,
                name: process.ollamaBlob.map { reading.ollamaNames[$0] ?? "Ollama model" } ?? process.name,
                isBusy: slots.flatMap(LocalModelScan.isBusy),
                memoryBytes: footprint(of: process.pid),
                gpuPercent: gpuPercent(pid: process.pid, from: previous.gpu, to: gpu)
            ))
        }
        return reading
    }

    private nonisolated static func gpuPercent(pid: Int32, from previous: GPUReading?, to current: GPUReading) -> Double? {
        guard let previous, let before = previous.nanosecondsByPid[pid], let now = current.nanosecondsByPid[pid] else { return nil }
        return LocalModelScan.gpuPercent(from: before, to: now, seconds: current.uptime - previous.uptime)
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

    /// Leaves out weights that llama.cpp maps from the model file, so a model's file size is not part of this number.
    private nonisolated static func footprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_phys_footprint : nil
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
