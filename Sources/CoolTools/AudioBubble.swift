import AppKit
import ApplicationServices
import os

/// macOS' own Now Playing bubble in the menu bar, used as the mixer's button: a click opens the mixer
/// under it, scrolling on it changes the volume. ⌥-click still opens Apple's player.
/// The bubble can't be added to. MenuBarAgent draws it, but Accessibility says where it is, and a
/// small event tap takes the clicks that land on it.
final class AudioBubble {
    static let shared = AudioBubble()
    private static let identifier = "live-activity-pill-com.apple.MediaRemoteUIService"

    /// One frame per display, in top-left screen coordinates, as in CGEvent. Read from the tap's thread.
    private let frames = OSAllocatedUnfairLock(initialState: [CGRect]())
    private var timer: Timer?
    private var tap: CFMachPort?
    private let queue = DispatchQueue(label: "cooltools.audiobubble", qos: .utility)
    private var searching = false
    private var swallowUp = false  // tap thread only

    func update() {
        timer?.invalidate()
        timer = nil
        guard AppSettings.shared.audioBubble else { return set([]) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.look() }
        look()
    }

    // MARK: Where it is

    private func look() {
        // No bubble without sound: nothing to ask MenuBarAgent.
        guard !VolumeMixer.shared.apps.isEmpty, AXIsProcessTrusted() else { return set([]) }
        guard !searching, let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else { return }
        searching = true
        queue.async {
            let found = Self.find(in: agent.processIdentifier)
            DispatchQueue.main.async {
                self.searching = false
                if AppSettings.shared.audioBubble { self.set(found) }
            }
        }
    }

    private func set(_ found: [CGRect]) {
        frames.withLock { $0 = found }
        if tap == nil, !found.isEmpty { installTap() }
        // Off without a bubble, so no click or scroll goes through here for nothing.
        if let tap, CGEvent.tapIsEnabled(tap: tap) == found.isEmpty { CGEvent.tapEnable(tap: tap, enable: !found.isEmpty) }
    }

    private static func find(in pid: pid_t) -> [CGRect] {
        func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(e, key as CFString, &v)
            return v
        }
        let agent = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(agent, 1)
        return (get(agent, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { window in
            // A direct child of the menu bar's window, last in the list.
            for item in (get(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
            where get(item, kAXIdentifierAttribute) as? String == identifier {
                guard let value = get(item, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
                var frame = CGRect.zero
                AXValueGetValue(value as! AXValue, .cgRect, &frame)
                return frame.isEmpty ? nil : frame
            }
            return nil
        }
    }

    // MARK: Clicks and scrolling

    /// On its own thread: it sees every click and scroll while a bubble is there, and mustn't wait for the UI.
    private func installTap() {
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.scrollWheel.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask(mask),
                                          callback: { _, type, event, _ in AudioBubble.shared.handle(type, event) }, userInfo: nil) else { return }
        self.tap = tap
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.name = "Audio bubble"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DispatchQueue.main.async { self.look() }  // turns it back on if there's still a bubble
            return pass
        }
        if type == .leftMouseUp {
            defer { swallowUp = false }
            return swallowUp ? nil : pass
        }
        let point = event.location
        guard let frame = frames.withLock({ $0.first { $0.contains(point) } }), Self.menuBarIsUp(at: point) else { return pass }
        if type == .leftMouseDown {
            guard !event.flags.contains(.maskAlternate) else { return pass }
            swallowUp = true
            DispatchQueue.main.async { MixerPanel.toggle(under: frame) }
            return nil
        }
        guard type == .scrollWheel, let scroll = NSEvent(cgEvent: event) else { return pass }
        // Fingers (or wheel) up is louder, whatever "natural scrolling" says; no coasting after the gesture.
        let up = scroll.scrollingDeltaY * (scroll.isDirectionInvertedFromDevice ? -1 : 1)
        if up != 0, scroll.momentumPhase.isEmpty {
            let step = Float(up) * (scroll.hasPreciseScrollingDeltas ? 0.004 : 0.03)
            DispatchQueue.main.async { Self.changeVolume(by: step) }
        }
        return nil
    }

    /// Over a full-screen app the bubble keeps its frame while the menu bar is away.
    private static func menuBarIsUp(at point: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains {
            guard $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)), $0[kCGWindowOwnerName as String] as? String == "Window Server",
                  let b = $0[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: b) else { return false }
            return bounds.contains(point)
        }
    }

    private static func changeVolume(by step: Float) {
        let outputs = AudioOutputs.shared
        outputs.readVolume()
        outputs.setVolume(min(max(outputs.volume + step, 0), 1))
        HUD.show(symbol: outputs.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", title: "Volume", level: Double(outputs.volume))
    }
}
