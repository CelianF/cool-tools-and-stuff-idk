import Darwin
import Foundation
import IOKit
import Observation

/// CPU, GPU, memory, swap, network and disk, sampled on the same timer as the temperatures.
/// Everything comes from public kernel counters (Mach host statistics, sysctl, getifaddrs) except the
/// GPU load, which the GPU driver publishes in the IORegistry ("PerformanceStatistics").
@Observable
final class SystemStats {
    static let shared = SystemStats()

    struct Sample: Identifiable {
        let date: Date
        let cpu: Double
        let gpu: Double?
        let memory: Double
        var id: Date { date }
    }

    /// 0…1 over the last interval.
    private(set) var cpu: Double = 0
    private(set) var gpu: Double?
    private(set) var memoryUsed: UInt64 = 0
    let memoryTotal = ProcessInfo.processInfo.physicalMemory
    /// 0…1: how hard macOS is working to find memory (100 − kern.memorystatus_level).
    private(set) var memoryPressure: Double?
    private(set) var swapUsed: UInt64 = 0
    /// Bytes per second.
    private(set) var networkDown: Double = 0
    private(set) var networkUp: Double = 0
    private(set) var diskFree: Int64?
    private(set) var diskTotal: Int64?
    private(set) var history: [Sample] = []

    @ObservationIgnored private var lastTicks: [UInt32]?
    @ObservationIgnored private var lastNet: (down: UInt64, up: UInt64, date: Date)?
    @ObservationIgnored private var lastDiskCheck = Date.distantPast

    var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }

    private init() {}

    func sample() {
        readCPU()
        gpu = Self.readGPU()
        readMemory()
        readNetwork()
        // The disk barely moves: once a minute is plenty.
        if Date.now.timeIntervalSince(lastDiskCheck) > 60 { readDisk() }
        history.append(Sample(date: .now, cpu: cpu, gpu: gpu, memory: memoryFraction))
        if history.count > 600 { history.removeFirst(history.count - 600) }
    }

    // MARK: Readers

    private func readCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        // user, system, idle, nice
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        defer { lastTicks = ticks }
        guard let last = lastTicks else { return }
        let d = zip(ticks, last).map { Double($0 &- $1) }
        let total = d.reduce(0, +)
        if total > 0 { cpu = (d[0] + d[1] + d[3]) / total }
    }

    private static func readGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any],
                  let stats = dict["PerformanceStatistics"] as? [String: Any],
                  let value = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber else { continue }
            best = max(best ?? 0, value.doubleValue / 100)
        }
        return best
    }

    private func readMemory() {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            // Activity Monitor's "Memory Used": app memory + wired + compressed.
            let page = UInt64(vm_kernel_page_size)
            let app = UInt64(vm.internal_page_count) - min(UInt64(vm.internal_page_count), UInt64(vm.purgeable_count))
            memoryUsed = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page
        }
        if let level: Int32 = Self.sysctl("kern.memorystatus_level") { memoryPressure = Double(100 - level) / 100 }
        if let swap: xsw_usage = Self.sysctl("vm.swapusage") { swapUsed = swap.xsu_used }
    }

    private func readNetwork() {
        var down: UInt64 = 0, up: UInt64 = 0
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let a = p.pointee
            guard let addr = a.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  a.ifa_flags & UInt32(IFF_LOOPBACK) == 0, a.ifa_flags & UInt32(IFF_UP) != 0,
                  let data = a.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
            down += UInt64(data.ifi_ibytes)
            up += UInt64(data.ifi_obytes)
        }
        let now = Date.now
        defer { lastNet = (down, up, now) }
        guard let last = lastNet else { return }
        let dt = now.timeIntervalSince(last.date)
        guard dt > 0 else { return }
        // Counters are 32-bit per interface and wrap: a drop just means "no data this time".
        networkDown = down >= last.down ? Double(down - last.down) / dt : 0
        networkUp = up >= last.up ? Double(up - last.up) / dt : 0
    }

    private func readDisk() {
        lastDiskCheck = .now
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        diskFree = values?.volumeAvailableCapacityForImportantUsage
        diskTotal = values?.volumeTotalCapacity.map(Int64.init)
    }

    private static func sysctl<T>(_ name: String) -> T? {
        let value = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { value.deallocate() }
        var size = MemoryLayout<T>.size
        guard sysctlbyname(name, value, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
        return value.load(as: T.self)
    }

    // MARK: Formatting

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int((value * 100).rounded())) %"
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    /// Disks are sold and shown by Finder in decimal units (1 GB = 10⁹ bytes), unlike memory.
    static func diskBytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func rate(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .decimal) + "/s"
    }
}
