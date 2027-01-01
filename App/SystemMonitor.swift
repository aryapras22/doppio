import Darwin
import Foundation
import IOKit
import IslandCore
import Network

/// Separate from IslandModel so that its updates redraw only the tiles and the menu bar numbers.
@MainActor
final class SystemMonitor: ObservableObject {
    static let historyLength = 20

    struct Reading: Equatable, Sendable {
        var cpu: [CPULoad] = []
        var cpuCelsius: Double?
        var gpuPercent: Int?
        var memory: MemoryUsage?
        var memoryPressure = MemoryPressure.normal
        var swapBytes: UInt64 = 0
        /// Nil while offline.
        var connection: Connection?
        var network: [NetworkRate] = []
    }

    struct Connection: Equatable, Sendable {
        let interface: String
        let index: Int
        let isWiFi: Bool
        let address: String?
    }

    enum MemoryPressure: Int32, Sendable {
        case normal = 1, warning = 2, critical = 4
    }

    @Published private(set) var reading = Reading()
    private let thermometer = CPUThermometer()
    private let pathMonitor = NWPathMonitor()
    private var lastTicks: CPUTicks?
    private var lastGPUTimes: (byPid: [pid_t: UInt64], uptime: TimeInterval)?
    private var lastNetwork: (counters: NetworkCounters, uptime: TimeInterval)?
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.update() }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.connectionChanged(path) }
        }
        pathMonitor.start(queue: .main)
        Task { await update() }
    }

    private func update() async {
        let celsius = await thermometer.celsius()
        var next = reading
        next.cpuCelsius = celsius
        let gpuTimes = (byPid: GPUTime.byPid(), uptime: ProcessInfo.processInfo.systemUptime)
        next.gpuPercent = lastGPUTimes.map { Self.gpuPercent(from: $0.byPid, to: gpuTimes.byPid, seconds: gpuTimes.uptime - $0.uptime) }
        lastGPUTimes = gpuTimes
        next.memory = Self.memory()
        next.memoryPressure = Self.sysctlValue("kern.memorystatus_vm_pressure_level", Int32(0)).flatMap(MemoryPressure.init) ?? .normal
        next.swapBytes = Self.sysctlValue("vm.swapusage", xsw_usage())?.xsu_used ?? 0
        if let ticks = Self.cpuTicks() {
            if let lastTicks, let load = CPULoad(from: lastTicks, to: ticks) {
                next.cpu = (next.cpu + [load]).suffix(Self.historyLength)
            }
            lastTicks = ticks
        }
        if let connection = next.connection, let counters = Self.networkCounters(interfaceIndex: connection.index) {
            let uptime = ProcessInfo.processInfo.systemUptime
            if let lastNetwork, let rate = NetworkRate(from: lastNetwork.counters, to: counters, seconds: uptime - lastNetwork.uptime) {
                next.network = (next.network + [rate]).suffix(Self.historyLength)
            }
            lastNetwork = (counters, uptime)
        }
        reading = next
    }

    /// Follows the Wi-Fi or Ethernet port in use. VPN traffic passes through that port as well, so counting the VPN too would double it.
    private func connectionChanged(_ path: NWPath) {
        let port = path.availableInterfaces.first { $0.type == .wifi || $0.type == .wiredEthernet }
        let connection = port.map {
            Connection(interface: $0.name, index: $0.index, isWiFi: $0.type == .wifi, address: Self.localAddress(interface: $0.name))
        }
        guard connection != reading.connection else { return }
        if connection?.index != reading.connection?.index {
            lastNetwork = nil
            reading.network = []
        }
        reading.connection = connection
    }

    /// Not NET_RT_IFLIST2 or getifaddrs: those give apps only the low 32 bits of each counter.
    private static func networkCounters(interfaceIndex: Int) -> NetworkCounters? {
        var name = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(interfaceIndex), IFDATA_GENERAL]
        var info = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0 else { return nil }
        return NetworkCounters(received: info.ifmd_data.ifi_ibytes, sent: info.ifmd_data.ifi_obytes)
    }

    private static func localAddress(interface: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, let address = entry.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET), String(cString: entry.ifa_name) == interface else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            return status == 0 ? String(cString: host) : nil
        }
        return nil
    }

    private static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        guard hostStatistics(&info, { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, $1) }) else { return nil }
        // Order fixed by CPU_STATE_USER, CPU_STATE_SYSTEM, CPU_STATE_IDLE, CPU_STATE_NICE.
        return CPUTicks(user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
    }

    /// Adds up the processes because the driver's own "Device Utilization %" reads far too high: 82% under a measured load of 42%.
    private static func gpuPercent(from before: [pid_t: UInt64], to now: [pid_t: UInt64], seconds: Double) -> Int {
        let shares = now.compactMap { pid, time in
            before[pid].flatMap { LocalModelScan.busyPercent(from: $0, to: time, seconds: seconds) }
        }
        return Int(min(100, shares.reduce(0, +)).rounded())
    }

    private static func memory() -> MemoryUsage? {
        var info = vm_statistics64()
        guard hostStatistics(&info, { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, $1) }) else { return nil }
        return MemoryUsage(
            internalPages: UInt64(info.internal_page_count),
            purgeablePages: UInt64(info.purgeable_count),
            wiredPages: UInt64(info.wire_count),
            compressedPages: UInt64(info.compressor_page_count),
            pageSize: UInt64(getpagesize()),
            totalBytes: ProcessInfo.processInfo.physicalMemory
        )
    }

    private static func hostStatistics<T>(_ info: inout T, _ read: (host_info_t, UnsafeMutablePointer<mach_msg_type_number_t>) -> kern_return_t) -> Bool {
        let words = MemoryLayout<T>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        return withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) { read($0, &count) }
        } == KERN_SUCCESS
    }

    private static func sysctlValue<T: BitwiseCopyable>(_ name: String, _ initial: T) -> T? {
        var value = initial
        var size = MemoryLayout<T>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }
}

/// Reads the CPU core sensors from the SMC, the chip that manages heat and power. Apple documents neither the calls nor the
/// key names, so a Mac without matching keys shows no temperature.
actor CPUThermometer {
    private enum Command: UInt8 {
        case readValue = 5, keyAtIndex = 8, keyInfo = 9
    }

    /// Byte positions in the 80 byte struct that the SMC driver reads and writes.
    private enum Offset {
        static let key = 0, valueSize = 28, valueType = 32, result = 40, command = 42, index = 44, value = 48
        static let structSize = 80
    }

    private var connection: io_connect_t = 0
    private lazy var coreKeys: [UInt32] = findCoreKeys()

    /// The average over the cores. Sleeping cores report values out of range, so those are skipped.
    func celsius() -> Double? {
        let values = coreKeys.compactMap(temperature).filter { (10...120).contains($0) }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Core sensors start with Tp (fast cores) or Te (efficiency cores); the rest of the name differs between chips.
    private func findCoreKeys() -> [UInt32] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS,
              let count = call(.readValue, key: Self.code("#KEY"), valueSize: 4) else { return [] }
        let keyCount = count[Offset.value..<Offset.value + 4].reduce(0) { $0 << 8 | UInt32($1) }
        return (0..<keyCount).compactMap { index in
            guard let key = call(.keyAtIndex, index: index).map({ Self.word($0, at: Offset.key) }),
                  [Self.code("Tp"), Self.code("Te")].contains(key >> 16),
                  let info = call(.keyInfo, key: key),
                  Self.word(info, at: Offset.valueType) == Self.code("flt ") else { return nil }
            return key
        }
    }

    private func temperature(_ key: UInt32) -> Double? {
        call(.readValue, key: key, valueSize: 4).map { Double(Float(bitPattern: Self.word($0, at: Offset.value))) }
    }

    private func call(_ command: Command, key: UInt32 = 0, valueSize: UInt32 = 0, index: UInt32 = 0) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: Offset.structSize)
        input.withUnsafeMutableBytes {
            $0.storeBytes(of: key, toByteOffset: Offset.key, as: UInt32.self)
            $0.storeBytes(of: valueSize, toByteOffset: Offset.valueSize, as: UInt32.self)
            $0.storeBytes(of: command.rawValue, toByteOffset: Offset.command, as: UInt8.self)
            $0.storeBytes(of: index, toByteOffset: Offset.index, as: UInt32.self)
        }
        var output = [UInt8](repeating: 0, count: Offset.structSize)
        var outputSize = Offset.structSize
        let handleEvent: UInt32 = 2
        guard IOConnectCallStructMethod(connection, handleEvent, input, input.count, &output, &outputSize) == KERN_SUCCESS,
              output[Offset.result] == 0 else { return nil }
        return output
    }

    private static func word(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    private static func code(_ name: String) -> UInt32 {
        name.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
}
