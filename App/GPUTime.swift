import Foundation
import IOKit

enum GPUTime {
    /// Busy nanoseconds of each process that uses the GPU. Apple does not document these registry keys, so a missing one only hides the GPU value.
    static func byPid() -> [pid_t: UInt64] {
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

    private static func property(_ key: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }
}
