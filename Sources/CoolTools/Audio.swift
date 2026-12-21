import AppKit
import AudioToolbox
import IOKit.pwr_mgt
import CoreAudio
import Observation

// MARK: - Core Audio helpers

enum CA {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T {
        var address = address(selector, scope)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? result : value
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var address = address(selector, scope)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func array(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                      _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: UInt32 = kAudioObjectPropertyElementMain) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
        }
    }

    static func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ block: @escaping () -> Void) {
        var address = address(selector)
        AudioObjectAddPropertyListenerBlock(object, &address, .main) { _, _ in block() }
    }
}

// MARK: - Output devices

struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
}

/// The output selector: lists every device that can play sound and switches the system's default
/// output (and its alert sound output with it). Also exposes the default device's volume.
@Observable
final class AudioOutputs {
    static let shared = AudioOutputs()

    private(set) var devices: [OutputDevice] = []
    private(set) var defaultID: AudioObjectID = 0
    private(set) var volume: Float = 0
    private(set) var muted = false

    private init() {
        refresh()
        let system = AudioObjectID(kAudioObjectSystemObject)
        CA.listen(system, kAudioHardwarePropertyDevices) { [weak self] in self?.refresh() }
        CA.listen(system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.refresh()
            VolumeMixer.shared.outputChanged()
        }
    }

    var current: OutputDevice? { devices.first { $0.id == defaultID } }

    func refresh() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        devices = CA.array(system, kAudioHardwarePropertyDevices).compactMap { id in
            // Only devices with output streams, and not our own private mixer aggregates.
            guard !CA.array(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
                  let uid = CA.string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix(VolumeMixer.aggregatePrefix),
                  let name = CA.string(id, kAudioObjectPropertyName) else { return nil }
            let hidden: UInt32 = CA.get(id, kAudioDevicePropertyIsHidden, default: 0)
            return hidden == 0 ? OutputDevice(id: id, uid: uid, name: name) : nil
        }
        defaultID = CA.get(system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0))
        readVolume()
    }

    func select(_ device: OutputDevice) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        CA.set(system, kAudioHardwarePropertyDefaultOutputDevice, device.id)
        CA.set(system, kAudioHardwarePropertyDefaultSystemOutputDevice, device.id)
        HUD.show(symbol: "speaker.wave.2.fill", title: device.name)
    }

    /// For the "Next audio output" shortcut.
    func selectNext() {
        guard !devices.isEmpty else { return }
        let index = devices.firstIndex { $0.id == defaultID } ?? -1
        select(devices[(index + 1) % devices.count])
    }

    func readVolume() {
        volume = CA.get(defaultID, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, default: Float(0))
        let m: UInt32 = CA.get(defaultID, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, default: 0)
        muted = m != 0
    }

    func setVolume(_ value: Float) {
        volume = value
        CA.set(defaultID, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, value, kAudioObjectPropertyScopeOutput)
        if muted, value > 0 { setMuted(false) }
    }

    func setMuted(_ value: Bool) {
        muted = value
        CA.set(defaultID, kAudioDevicePropertyMute, UInt32(value ? 1 : 0), kAudioObjectPropertyScopeOutput)
    }
}

// MARK: - Per-app volume

/// Per-app volume without an audio driver. An app left at 100 % is not touched at all. For any other
/// level, a Core Audio process tap captures (and silences) that app's sound, and a private aggregate
/// device plays it back on the current output with the gain applied, 0…200 %.
/// Needs the "System Audio Recording" permission, which macOS asks for the first time a tap is made.
@Observable
final class VolumeMixer {
    static let shared = VolumeMixer()
    static let aggregatePrefix = "com.celianf.cooltools.mixer."

    struct AudioApp: Identifiable, Hashable {
        let bundleID: String
        let name: String
        let processes: [AudioObjectID]
        let playing: Bool
        var id: String { bundleID }
        var icon: NSImage? {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }

    /// Apps with an audio connection, playing ones first.
    private(set) var apps: [AudioApp] = []
    /// Set when macOS refused a tap (usually: no System Audio Recording permission).
    private(set) var permissionProblem = false
    /// bundle ID → 0…2. Missing means 100 %.
    private(set) var volumes: [String: Float]

    @ObservationIgnored private var routes: [String: Route] = [:]
    /// When each app last played: a paused app stays in the list for a while so it can be resumed.
    @ObservationIgnored private var lastPlayed: [String: Date] = [:]
    @ObservationIgnored private var override: [String: (playing: Bool, date: Date)] = [:]
    @ObservationIgnored private let cpu = CPUWatch()
    @ObservationIgnored private var timer: Timer?

    private init() {
        volumes = UserDefaults.standard.dictionary(forKey: "appVolumes") as? [String: Float] ?? [:]
    }

    func start() {
        refresh()
        CA.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.refresh() }
        // "Is playing" has no system-wide notification: poll it gently.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func volume(of app: AudioApp) -> Float { volumes[app.bundleID] ?? 1 }

    func setVolume(_ value: Float, for app: AudioApp) {
        let v = abs(value - 1) < 0.02 ? 1 : value // snap to 100 %, which removes the tap
        volumes[app.bundleID] = v == 1 ? nil : v
        UserDefaults.standard.set(volumes, forKey: "appVolumes")
        apply(app)
    }

    func resetAll() {
        volumes = [:]
        UserDefaults.standard.set(volumes, forKey: "appVolumes")
        routes.values.forEach { $0.stop() }
        routes = [:]
    }

    /// The default output changed: every route plays to the old device, so rebuild them.
    func outputChanged() {
        routes.values.forEach { $0.stop() }
        routes = [:]
        apps.forEach(apply)
    }

    func shutdown() {
        routes.values.forEach { $0.stop() }
        routes = [:]
    }

    private func refresh() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var grouped: [String: (processes: [AudioObjectID], running: Bool, busyHelper: Bool?)] = [:]
        var seenPIDs = Set<pid_t>()
        for process in CA.array(system, kAudioHardwarePropertyProcessObjectList) {
            let pid: pid_t = CA.get(process, kAudioProcessPropertyPID, default: 0)
            guard pid != getpid(), let bundleID = Self.owner(of: pid) else { continue }
            let running: UInt32 = CA.get(process, kAudioProcessPropertyIsRunningOutput, default: 0)
            grouped[bundleID, default: ([], false, nil)].processes.append(process)
            guard running != 0 else { continue }
            grouped[bundleID]!.running = true
            // A helper process (Safari's WebKit GPU process, a Chrome helper) that plays to a
            // paused page keeps its output open but stops working: its CPU use tells them apart.
            if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier != bundleID {
                seenPIDs.insert(pid)
                let busy = cpu.isBusy(pid)
                grouped[bundleID]!.busyHelper = (grouped[bundleID]!.busyHelper ?? false) || busy
            }
        }
        cpu.forget(except: seenPIDs)
        let asserting = Self.appsHoldingSleepAssertions()
        let list = grouped.compactMap { id, value -> AudioApp? in
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return nil }
            return AudioApp(bundleID: id, name: app.localizedName ?? id, processes: value.processes,
                            playing: isPlaying(id, running: value.running, busyHelper: value.busyHelper,
                                               asserting: asserting.contains(id)))
        }
        .filter { app in
            if app.playing { lastPlayed[app.bundleID] = .now }
            return app.playing || Date.now.timeIntervalSince(lastPlayed[app.bundleID] ?? .distantPast) < 15 * 60
        }
        .sorted { ($0.playing ? 0 : 1, $0.name) < ($1.playing ? 0 : 1, $1.name) }
        if list != apps { apps = list }
        for app in list { apply(app) }
        // Drop routes of apps that quit.
        for (id, route) in routes where !list.contains(where: { $0.bundleID == id }) {
            route.stop()
            routes[id] = nil
        }
    }

    /// Browsers (WebKit, Chromium) keep their audio output open while a video is paused, so "running
    /// output" alone says nothing. For them, the helper that plays must also be using the CPU (or the
    /// app must hold a "playing" sleep assertion). Other apps go by running output.
    /// A click on play/pause wins for a few seconds.
    private func isPlaying(_ id: String, running: Bool, busyHelper: Bool?, asserting: Bool) -> Bool {
        if let o = override[id], Date.now.timeIntervalSince(o.date) < 4 { return o.playing }
        guard running else { return false }
        if let busyHelper { return busyHelper || asserting }
        return true
    }

    /// Bundle IDs of apps (helpers folded into their app) holding an idle-sleep assertion.
    private static func appsHoldingSleepAssertions() -> Set<String> {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess,
              let byPID = dict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var ids = Set<String>()
        for (pid, assertions) in byPID where pid.int32Value != getpid() {
            let types = assertions.compactMap { $0["AssertType"] as? String }
            guard types.contains(where: { $0.contains("PreventUserIdle") || $0.contains("NoIdleSleep") || $0.contains("NoDisplaySleep") }),
                  let id = owner(of: pid.int32Value) else { continue }
            ids.insert(id)
        }
        return ids
    }

    /// The app a process plays for: the process macOS holds responsible for it (Safari for its
    /// WebKit GPU process, Chrome for its helpers), else the .app bundle its executable sits in.
    private static func owner(of pid: pid_t) -> String? {
        if let responsible = responsiblePID?(pid), responsible > 0, responsible != pid,
           let app = NSRunningApplication(processIdentifier: responsible), let id = app.bundleIdentifier,
           app.activationPolicy == .regular {
            return id
        }
        guard let running = NSRunningApplication(processIdentifier: pid) else { return nil }
        return owningApp(of: running).bundleIdentifier
    }

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsibleFn? = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsibleFn.self) }

    private func apply(_ app: AudioApp) {
        let gain = volume(of: app)
        // No tap unless the app plays at another volume than 100 %: an open tap lights macOS'
        // purple "recording system audio" dot and keeps the Mac from idling.
        if gain == 1 || !app.playing {
            routes.removeValue(forKey: app.bundleID)?.stop()
            return
        }
        if let route = routes[app.bundleID], route.processes == app.processes {
            route.gain = gain
            return
        }
        routes.removeValue(forKey: app.bundleID)?.stop()
        guard let output = AudioOutputs.shared.current else { return }
        if let route = Route(processes: app.processes, outputUID: output.uid, gain: gain) {
            routes[app.bundleID] = route
            permissionProblem = false
        } else {
            permissionProblem = true
        }
    }

    /// Play/pause. Music and Spotify are told directly (so the right app reacts even when another
    /// one is "now playing"); anything else gets the play/pause media key.
    func togglePlayback(of app: AudioApp) {
        let scriptable = ["com.apple.Music", "com.spotify.client", "com.apple.TV", "com.apple.podcasts"]
        if scriptable.contains(app.bundleID) {
            let script = "tell application id \"\(app.bundleID)\" to playpause"
            DispatchQueue.global().async { NSAppleScript(source: script)?.executeAndReturnError(nil) }
        } else {
            MediaKey.post(16) // NX_KEYTYPE_PLAY
        }
        override[app.bundleID] = (!app.playing, .now)
        refresh()
    }

    private static func owningApp(of app: NSRunningApplication) -> NSRunningApplication {
        guard app.activationPolicy != .regular, let url = app.bundleURL else { return app }
        // Walk up the bundle path: …/Safari.app/Contents/…/WebContent.xpc → Safari.
        var dir = url.deletingLastPathComponent()
        while dir.path != "/" {
            if dir.pathExtension == "app", let id = Bundle(url: dir)?.bundleIdentifier,
               let owner = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                return owner
            }
            dir = dir.deletingLastPathComponent()
        }
        return app
    }
}

/// One app's sound: tap → private aggregate device → current output, with a gain.
private final class Route {
    let processes: [AudioObjectID]
    /// Read on the audio thread; a torn Float read is harmless.
    var gain: Float

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    init?(processes: [AudioObjectID], outputUID: String, gain: Float) {
        self.processes = processes
        self.gain = gain

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        description.name = "Cool Tools mixer"
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return nil }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Cool Tools Mixer",
            kAudioAggregateDeviceUIDKey: VolumeMixer.aggregatePrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else {
            stop()
            return nil
        }

        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { [unowned self] _, input, _, output, _ in
            self.render(input, output)
        }
        guard status == noErr, AudioDeviceStart(aggregateID, procID) == noErr else {
            stop()
            return nil
        }
    }

    /// Copies the tap's samples (input) to the output with the gain, matching channel counts.
    private func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)
        let g = gain
        for o in outs {
            guard let dst = o.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = Int(o.mDataByteSize) / MemoryLayout<Float>.size
            guard let i = ins.first, let src = i.mData?.assumingMemoryBound(to: Float.self) else {
                dst.update(repeating: 0, count: count)
                continue
            }
            let srcCount = Int(i.mDataByteSize) / MemoryLayout<Float>.size
            let outChannels = max(1, Int(o.mNumberChannels)), inChannels = max(1, Int(i.mNumberChannels))
            let frames = min(count / outChannels, srcCount / inChannels)
            for f in 0..<frames {
                for c in 0..<outChannels {
                    let s = src[f * inChannels + min(c, inChannels - 1)] * g
                    dst[f * outChannels + c] = max(-1, min(1, s))
                }
            }
            if frames * outChannels < count { (dst + frames * outChannels).update(repeating: 0, count: count - frames * outChannels) }
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        procID = nil
    }
}

/// CPU time used by processes between two looks, to tell a playing helper from an idle one.
private final class CPUWatch {
    private var last: [pid_t: (ns: UInt64, at: UInt64)] = [:]
    private let timebase: mach_timebase_info_data_t = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t }()

    /// True when the process used more than 0.5 % of a core since the previous call (true the
    /// first time, until there's something to compare with).
    func isBusy(_ pid: pid_t) -> Bool {
        var info = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard ok == 0 else { return true }
        // rusage times are in Mach ticks on Apple silicon.
        let ns = (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        defer { last[pid] = (ns, now) }
        guard let prev = last[pid], now > prev.at else { return true }
        return Double(ns &- prev.ns) / Double(now - prev.at) > 0.005
    }

    func forget(except pids: Set<pid_t>) { last = last.filter { pids.contains($0.key) } }
}
