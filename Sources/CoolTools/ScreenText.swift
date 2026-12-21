import AppKit
import ScreenCaptureKit
import Vision

/// Copy text from anything on screen. Hold ⌘ alone for a moment (or press the shortcut, ⌘⇧2 by
/// default): the screen freezes under a dim overlay. Drag over the text, then press C (with ⌘ still
/// down that's ⌘C) or ↩ to copy it. ⎋ cancels; letting go of ⌘ before selecting anything too.
/// Recognition runs on the Mac (Vision, French and English). Needs the Screen Recording permission.
enum ScreenText {
    private static var overlays: [NSPanel] = []
    private static var shots: [CGDirectDisplayID: CGImage] = [:]
    private static var starting = false
    private static var fromHold = false
    fileprivate static var hasSelection = false

    static var isActive: Bool { starting || !overlays.isEmpty }

    static func start(fromHold hold: Bool = false) {
        guard !isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            // Held ⌘ happens all the time: ask once, not on every hold.
            if hold, UserDefaults.standard.bool(forKey: "screenTextAskedPermission") { return }
            UserDefaults.standard.set(true, forKey: "screenTextAskedPermission")
            CGRequestScreenCaptureAccess()
            HUD.show(symbol: "rectangle.dashed.badge.record", title: "Allow Screen Recording for Cool Tools")
            return
        }
        starting = true
        fromHold = hold
        hasSelection = false
        Task { @MainActor in
            defer { starting = false }
            // Shoot every screen first, so the overlay itself is never in the picture.
            shots = [:]
            for screen in NSScreen.screens {
                if let image = try? await SCScreenshotManager.captureImage(in: cgRect(screen.frame)) { shots[screen.displayID] = image }
            }
            guard !shots.isEmpty else {
                HUD.show(symbol: "exclamationmark.triangle.fill", title: "Couldn't capture the screen")
                return
            }
            // ⌘ let go while the screen was being captured: it was just a long ⌘ press.
            if fromHold, !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) {
                shots = [:]
                return
            }
            show()
        }
    }

    /// ⌘ released: an overlay opened by holding it goes away if nothing was selected yet.
    static func commandReleased() {
        guard fromHold, !overlays.isEmpty, !hasSelection else { return }
        close()
    }

    static func close() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        shots = [:]
        hasSelection = false
        fromHold = false
        NSCursor.arrow.set()
    }

    private static func show() {
        for screen in NSScreen.screens {
            let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.setFrame(screen.frame, display: false)
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.screen = screen
            panel.contentView = view
            panel.orderFrontRegardless()
            overlays.append(panel)
        }
        // Key focus goes to the overlay under the pointer.
        let front = overlays.first { $0.frame.contains(NSEvent.mouseLocation) } ?? overlays.first
        front?.makeKey()
        front?.makeFirstResponder(front?.contentView)
        NSCursor.crosshair.set()
    }

    /// The selection, in screen coordinates, cropped from the frozen shot and read with Vision.
    fileprivate static func recognize(_ rect: NSRect, on screen: NSScreen, completion: @escaping (String) -> Void) {
        guard let image = shots[screen.displayID] else { return completion("") }
        let scale = CGFloat(image.width) / screen.frame.width
        let crop = CGRect(x: (rect.minX - screen.frame.minX) * scale, y: (screen.frame.maxY - rect.maxY) * scale,
                          width: rect.width * scale, height: rect.height * scale).integral
        guard let cropped = image.cropping(to: crop) else { return completion("") }
        let request = VNRecognizeTextRequest { request, _ in
            let lines = (request.results as? [VNRecognizedTextObservation] ?? []).compactMap { $0.topCandidates(1).first?.string }
            DispatchQueue.main.async { completion(lines.joined(separator: "\n")) }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["fr-FR", "en-US"]
        request.automaticallyDetectsLanguage = true
        DispatchQueue.global(qos: .userInitiated).async {
            try? VNImageRequestHandler(cgImage: cropped).perform([request])
        }
    }

    fileprivate static func copy(_ text: String) {
        close()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HUD.show(symbol: "doc.on.clipboard.fill", title: "Copied \(text.count) characters")
    }

    private static func cgRect(_ frame: NSRect) -> CGRect {
        let primary = NSScreen.screens.first?.frame.height ?? frame.height
        return CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
}

private final class SelectionView: NSView {
    var screen: NSScreen?
    private var start: NSPoint?
    private var selection: NSRect?
    private var text: String?
    private var reading = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        guard let selection else {
            hint("Drag over the text, then press C · ⎋ to cancel", at: NSPoint(x: bounds.midX, y: bounds.maxY - 90))
            return
        }
        NSColor.clear.setFill()
        selection.fill(using: .copy)
        NSColor.controlAccentColor.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: -1, dy: -1))
        border.lineWidth = 2
        border.stroke()
        let label: String
        if reading { label = "Reading…" }
        else if let text { label = text.isEmpty ? "No text found — drag again" : "C to copy · \(text.count) characters" }
        else { label = "" }
        if !label.isEmpty { hint(label, at: NSPoint(x: selection.midX, y: max(selection.minY - 30, 20))) }
    }

    private func hint(_ string: String, at point: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: string, attributes: attrs)
        let size = s.size()
        let box = NSRect(x: point.x - size.width / 2 - 12, y: point.y - 6, width: size.width + 24, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        s.draw(at: NSPoint(x: box.minX + 12, y: box.minY + 6))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        start = convert(event.locationInWindow, from: nil)
        ScreenText.hasSelection = true
        selection = nil
        text = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        guard let selection, selection.width > 4, selection.height > 4, let screen, let window else {
            self.selection = nil
            needsDisplay = true
            return
        }
        reading = true
        needsDisplay = true
        let onScreen = window.convertToScreen(selection)
        ScreenText.recognize(onScreen, on: screen) { [weak self] result in
            guard let self, self.selection == selection else { return }
            self.reading = false
            self.text = result
            self.needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        switch (event.keyCode, event.charactersIgnoringModifiers?.lowercased()) {
        case (53, _): ScreenText.close()                                    // ⎋
        case (36, _), (76, _), (_, "c"): if let text, !text.isEmpty { ScreenText.copy(text) } // ↩, ⌤, C / ⌘C
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.charactersIgnoringModifiers?.lowercased() == "c", let text, !text.isEmpty {
            ScreenText.copy(text)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
}

/// Holding ⌘ by itself for a moment opens the screen-text overlay. Anything else while it's down
/// (another key, another modifier, a click, a scroll) cancels, so ⌘C, ⌘-click or ⌘⇥ are untouched.
/// Called from the key tap, which runs on the main run loop.
enum CommandHold {
    private static let delay: TimeInterval = 0.6
    private static var work: DispatchWorkItem?
    private static var mouseMonitor: Any?

    static func flagsChanged(_ flags: CGEventFlags) {
        let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
        if flags.intersection(modifiers) == .maskCommand {
            arm()
        } else {
            cancel()
            if !flags.contains(.maskCommand) { ScreenText.commandReleased() }
        }
    }

    static func cancel() {
        work?.cancel()
        work = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
    }

    private static func arm() {
        guard AppSettings.shared.screenTextHoldCommand, work == nil, !ScreenText.isActive else { return }
        let w = DispatchWorkItem {
            cancel()
            ScreenText.start(fromHold: true)
        }
        work = w
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { _ in
            cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
}
