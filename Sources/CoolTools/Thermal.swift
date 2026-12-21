import AppKit
import Observation

/// What Hot did: CPU temperature, the system's thermal pressure and, on Intel, the CPU speed limit
/// macOS applies when it throttles. Apple Silicon temperatures come from the HID temperature
/// sensors (the same ones `powermetrics` reads), Intel throttling from `pmset -g therm`.
@Observable
final class Thermal {
    static let shared = Thermal()

    struct Sensor: Identifiable, Hashable {
        let name: String
        let celsius: Double
        var id: String { name }
    }

    struct Sample: Identifiable {
        let date: Date
        let celsius: Double
        var id: Date { date }
    }

    private(set) var cpuTemperature: Double?
    private(set) var sensors: [Sensor] = []
    private(set) var pressure: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    /// Intel only: percentages from `pmset -g therm`, and the number of CPUs the scheduler may use.
    private(set) var speedLimit: Int?
    private(set) var schedulerLimit: Int?
    private(set) var availableCPUs: Int?
    /// The last ten minutes or so of CPU temperatures, for the graph.
    private(set) var history: [Sample] = []

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let hid = HIDTemperature()
    private static let historyLength = 600

    /// Hot turned its text orange when the speed limit fell under 60 % or the pressure left nominal.
    var isThrottling: Bool {
        if let speedLimit, speedLimit < 60 { return true }
        return pressure != .nominal
    }

    var pressureTitle: String {
        switch pressure {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    private init() {
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.pressureChanged()
        }
    }

    func start() {
        sample()
        restartTimer()
    }

    func restartTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: AppSettings.shared.thermalInterval, repeats: true) { [weak self] _ in self?.sample() }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func format(_ celsius: Double?) -> String {
        guard let celsius else { return "—" }
        if AppSettings.shared.thermalFahrenheit { return "\(Int((celsius * 9 / 5 + 32).rounded()))°F" }
        return "\(Int(celsius.rounded()))°"
    }

    private func sample() {
        let readings = hid.read()
        sensors = readings.map { Sensor(name: $0.key, celsius: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        cpuTemperature = Self.cpuTemperature(from: readings)
        if let t = cpuTemperature {
            history.append(Sample(date: .now, celsius: t))
            if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
        }
        #if arch(x86_64)
        readPmset()
        #endif
        SystemStats.shared.sample()
    }

    private func pressureChanged() {
        let old = pressure
        pressure = ProcessInfo.processInfo.thermalState
        guard AppSettings.shared.thermalAlert, pressure.rawValue > old.rawValue, pressure.rawValue >= ProcessInfo.ThermalState.serious.rawValue else { return }
        HUD.show(symbol: "thermometer.high", title: "Thermal pressure: \(pressureTitle)")
    }

    /// The CPU dies report as "PMU tdie…" (M1 and later); older names are "pACC/eACC MTR Temp Sensor".
    private static func cpuTemperature(from readings: [String: Double]) -> Double? {
        for match in ["tdie", "ACC MTR"] {
            let values = readings.filter { $0.key.contains(match) }.map(\.value)
            if !values.isEmpty { return values.reduce(0, +) / Double(values.count) }
        }
        return nil
    }

    private func readPmset() {
        let out = Shell.output("/usr/bin/pmset", ["-g", "therm"])
        func value(_ key: String) -> Int? {
            guard let line = out.split(separator: "\n").first(where: { $0.contains(key) }),
                  let raw = line.split(separator: "=").last else { return nil }
            return Int(raw.trimmingCharacters(in: .whitespaces))
        }
        speedLimit = value("CPU_Speed_Limit")
        schedulerLimit = value("CPU_Scheduler_Limit")
        availableCPUs = value("CPU_Available_CPUs")
    }
}

/// Reads the temperature services of IOHIDEventSystem. The calls are exported by IOKit but have no
/// public header, so they're looked up at run time; on a Mac without them, `read()` returns nothing.
private final class HIDTemperature {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias FloatValueFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    private static let temperatureEvent: Int64 = 15 // kIOHIDEventTypeTemperature
    private static let temperatureField = Int32(15 << 16)

    private var client: UnsafeMutableRawPointer?
    private var copyServices: CopyServicesFn?
    private var copyProperty: CopyPropertyFn?
    private var copyEvent: CopyEventFn?
    private var floatValue: FloatValueFn?
    /// Service objects and their names, looked up once: the sensor set doesn't change while running.
    private var services: [(name: String, service: AnyObject)]?

    init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return }
        func load<T>(_ name: String) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: T.self) } }
        guard let create: CreateFn = load("IOHIDEventSystemClientCreate"),
              let setMatching: SetMatchingFn = load("IOHIDEventSystemClientSetMatching"),
              let client = create(kCFAllocatorDefault) else { return }
        // Usage page 0xff00, usage 5: Apple's vendor-defined temperature sensors.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        self.client = client
        copyServices = load("IOHIDEventSystemClientCopyServices")
        copyProperty = load("IOHIDServiceClientCopyProperty")
        copyEvent = load("IOHIDServiceClientCopyEvent")
        floatValue = load("IOHIDEventGetFloatValue")
    }

    func read() -> [String: Double] {
        guard let copyEvent, let floatValue else { return [:] }
        var result: [String: Double] = [:]
        for (name, service) in loadServices() {
            let pointer = UnsafeRawPointer(Unmanaged.passUnretained(service).toOpaque())
            guard let event = copyEvent(pointer, Self.temperatureEvent, 0, 0) else { continue }
            let value = floatValue(event, Self.temperatureField)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            // Calibration and disconnected sensors report nonsense (negative or 0).
            if value > 5, value < 150 { result[name] = value }
        }
        return result
    }

    private func loadServices() -> [(name: String, service: AnyObject)] {
        if let services { return services }
        guard let client, let copyServices, let copyProperty,
              let array = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
        var seen: [String: Int] = [:]
        let list = array.map { service -> (String, AnyObject) in
            let pointer = UnsafeRawPointer(Unmanaged.passUnretained(service).toOpaque())
            var name = copyProperty(pointer, "Product" as CFString)?.takeRetainedValue() as? String ?? "Sensor"
            seen[name, default: 0] += 1
            if seen[name]! > 1 { name += " #\(seen[name]!)" }
            return (name, service)
        }
        services = list
        return list
    }
}
