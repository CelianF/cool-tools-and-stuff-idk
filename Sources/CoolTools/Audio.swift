import AppKit
import AudioToolbox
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
    @ObservationIgnored private var timer: Timer?

    private init() {
        volumes = UserDefaults.standard.dictionary(forKey: "appVolumes") as? [String: Float] ?? [:]
    }

    func start() {
        refresh()
        CA.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.refresh() }
        // "Is playing" has no system-wide notification: poll it gently.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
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
        var grouped: [String: (processes: [AudioObjectID], playing: Bool)] = [:]
        for process in CA.array(system, kAudioHardwarePropertyProcessObjectList) {
            let pid: pid_t = CA.get(process, kAudioProcessPropertyPID, default: 0)
            guard pid != getpid(), let running = NSRunningApplication(processIdentifier: pid) else { continue }
            // Helper processes (WebKit, Chrome renderers…) belong to the app that owns them.
            let owner = Self.owningApp(of: running)
            guard let bundleID = owner.bundleIdentifier else { continue }
            let playing: UInt32 = CA.get(process, kAudioProcessPropertyIsRunningOutput, default: 0)
            grouped[bundleID, default: ([], false)].processes.append(process)
            if playing != 0 { grouped[bundleID]!.playing = true }
        }
        let list = grouped.compactMap { id, value -> AudioApp? in
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return nil }
            return AudioApp(bundleID: id, name: app.localizedName ?? id, processes: value.processes, playing: value.playing)
        }
        .filter { app in
            if app.playing { lastPlayed[app.bundleID] = .now }
            return app.playing || Date.now.timeIntervalSince(lastPlayed[app.bundleID] ?? .distantPast) < 15 * 60
        }
        .sorted { ($0.playing ? 0 : 1, $0.name) < ($1.playing ? 0 : 1, $1.name) }
        if list != apps { apps = list }
        for app in list where routes[app.bundleID]?.processes != app.processes { apply(app) }
        // Drop routes of apps that quit.
        for (id, route) in routes where !list.contains(where: { $0.bundleID == id }) {
            route.stop()
            routes[id] = nil
        }
    }

    private func apply(_ app: AudioApp) {
        let gain = volume(of: app)
        if gain == 1 {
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
        // The playing flag comes from Core Audio: read it again once the app has reacted.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refresh() }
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
