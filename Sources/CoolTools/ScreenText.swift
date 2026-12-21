import AppKit
import ScreenCaptureKit
import Vision

/// Select and copy text from anything on screen, like selecting text in a PDF.
/// Tap ⌘, then press and hold it: the screen freezes and all
/// of its text is read. Over text the pointer becomes an I-beam; drag to select across lines,
/// double-click for a word, triple-click for a line. C (⌘C with ⌘ still down) or ↩ copies; ⎋ or a
/// click away from any text closes. Recognition runs on the Mac (Vision, French and English) and
/// needs the Screen Recording permission.
enum ScreenText {
    private static var overlays: [NSPanel] = []
    private static var starting = false

    static var isActive: Bool { starting || !overlays.isEmpty }

    static func start(fromHold hold: Bool = false) {
        guard !isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            // The ⌘ gesture can happen by accident: ask once, not every time.
            if hold, UserDefaults.standard.bool(forKey: "screenTextAskedPermission") { return }
            UserDefaults.standard.set(true, forKey: "screenTextAskedPermission")
            CGRequestScreenCaptureAccess()
            HUD.show(symbol: "rectangle.dashed.badge.record", title: "Allow Screen Recording for Cool Tools")
            return
        }
        starting = true
        Task { @MainActor in
            defer { starting = false }
            // Shoot every screen before the overlay exists, so it never appears in the picture.
            var shots: [(NSScreen, CGImage)] = []
            for screen in NSScreen.screens {
                if let image = try? await SCScreenshotManager.captureImage(in: cgRect(screen.frame)) { shots.append((screen, image)) }
            }
            guard !shots.isEmpty else {
                HUD.show(symbol: "exclamationmark.triangle.fill", title: "Couldn't capture the screen")
                return
            }
            for (screen, image) in shots { show(image, on: screen) }
            let front = overlays.first { $0.frame.contains(NSEvent.mouseLocation) } ?? overlays.first
            front?.makeKey()
            front?.makeFirstResponder(front?.contentView)
        }
    }

    static func close() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        NSCursor.arrow.set()
    }

    fileprivate static func copy(_ text: String) {
        close()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HUD.show(symbol: "doc.on.clipboard.fill", title: "Copied \(text.count) characters")
    }

    private static func show(_ image: CGImage, on screen: NSScreen) {
        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.setFrame(screen.frame, display: false)
        let view = TextSelectView(frame: NSRect(origin: .zero, size: screen.frame.size), image: image)
        panel.contentView = view
        panel.orderFrontRegardless()
        overlays.append(panel)
        view.recognize()
    }

    private static func cgRect(_ frame: NSRect) -> CGRect {
        let primary = NSScreen.screens.first?.frame.height ?? frame.height
        return CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
    }
}

// MARK: - Recognized text

/// One recognized line, with a box per character (view coordinates, y up) for hit-testing and
/// highlighting. Lines are kept in reading order; `start` is the line's offset in the whole text.
struct TextLine {
    let text: [Character]
    let boxes: [NSRect]
    let frame: NSRect
    var start = 0
}

enum Reader {
    /// Vision loads its text models on first use, which can take many seconds right after login.
    /// Called at launch so the first ⌘ gesture is instant.
    static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            let size = NSSize(width: 200, height: 40)
            let image = NSImage(size: size, flipped: false) { r in
                NSColor.white.setFill(); r.fill()
                ("Cool Tools" as NSString).draw(at: NSPoint(x: 10, y: 8), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
                return true
            }
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            _ = lines(in: cg, size: size)
        }
    }

    /// Reads the whole image and returns its lines in reading order, laid out for a view of `size`.
    static func lines(in image: CGImage, size: NSSize) -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["fr-FR", "en-US"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        var lines: [TextLine] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return line(candidate, frame: rect(observation.boundingBox, size), size: size)
        }
        // Reading order: top to bottom by row (lines that overlap vertically share a row), then left to right.
        lines.sort { a, b in
            let overlap = min(a.frame.maxY, b.frame.maxY) - max(a.frame.minY, b.frame.minY)
            if overlap > min(a.frame.height, b.frame.height) * 0.5 { return a.frame.minX < b.frame.minX }
            return a.frame.midY > b.frame.midY
        }
        var offset = 0
        for i in lines.indices {
            lines[i].start = offset
            offset += lines[i].text.count + 1 // + the line break
        }
        return lines
    }

    /// Character boxes: Vision gives exact boxes per word; characters share their word's box evenly.
    private static func line(_ candidate: VNRecognizedText, frame: NSRect, size: NSSize) -> TextLine? {
        let string = candidate.string
        guard !string.isEmpty else { return nil }
        var boxes = [NSRect](repeating: .zero, count: string.count)
        var index = 0
        var position = string.startIndex
        while position < string.endIndex {
            // A run of non-spaces (a word) or a single space.
            let isSpace = string[position].isWhitespace
            var end = string.index(after: position)
            if !isSpace { while end < string.endIndex, !string[end].isWhitespace { end = string.index(after: end) } }
            let count = string.distance(from: position, to: end)
            var wordBox = frame
            if let box = try? candidate.boundingBox(for: position..<end)?.boundingBox, box.width > 0 {
                let r = rect(box, size)
                wordBox = NSRect(x: r.minX, y: frame.minY, width: r.width, height: frame.height)
            }
            let width = wordBox.width / CGFloat(count)
            for k in 0..<count {
                boxes[index + k] = NSRect(x: wordBox.minX + width * CGFloat(k), y: frame.minY, width: width, height: frame.height)
            }
            index += count
            position = end
        }
        // Spaces get the gap between their neighbours.
        let chars = Array(string)
        for i in boxes.indices where chars[i].isWhitespace {
            let left = i > 0 ? boxes[i - 1].maxX : frame.minX
            let right = i + 1 < boxes.count ? boxes[i + 1].minX : frame.maxX
            boxes[i] = NSRect(x: left, y: frame.minY, width: max(right - left, 2), height: frame.height)
        }
        return TextLine(text: Array(string), boxes: boxes, frame: frame)
    }

    /// Vision's normalized rect (origin bottom-left) → view coordinates (also bottom-left).
    static func rect(_ r: CGRect, _ size: NSSize) -> NSRect {
        NSRect(x: r.minX * size.width, y: r.minY * size.height, width: r.width * size.width, height: r.height * size.height)
    }
}

// MARK: - Overlay

private final class TextSelectView: NSView {
    private let image: CGImage
    private var lines: [TextLine] = []
    private var reading = true
    /// Selected character range in the whole text (line breaks count as one character).
    private var selection: Range<Int>?
    private var anchor: Int?
    private var dragged = false

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { false }

    func recognize() {
        let image = self.image, size = bounds.size
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lines = Reader.lines(in: image, size: size)
            DispatchQueue.main.async {
                guard let self else { return }
                self.lines = lines
                self.reading = false
                self.window?.invalidateCursorRects(for: self)
                self.needsDisplay = true
            }
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.draw(image, in: bounds)
        // A light veil says "frozen", and keeps the screen readable.
        NSColor.black.withAlphaComponent(0.08).setFill()
        bounds.fill()
        if let selection {
            NSColor.selectedTextBackgroundColor.withAlphaComponent(0.55).setFill()
            for line in lines {
                let lo = max(selection.lowerBound - line.start, 0), hi = min(selection.upperBound - line.start, line.text.count)
                guard lo < hi else { continue }
                let r = line.boxes[lo].union(line.boxes[hi - 1]).insetBy(dx: 0, dy: -2)
                NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
            }
        }
        let hint: String
        if reading { hint = "Reading the screen…" }
        else if lines.isEmpty { hint = "No text on screen · ⎋ to close" }
        else if let selection, !selection.isEmpty { hint = "C to copy · \(selectedText.count) characters" }
        else { hint = "Select text like in a PDF · ⎋ to close" }
        drawHint(hint)
    }

    private func drawHint(_ string: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: string, attributes: attrs)
        let size = s.size()
        let box = NSRect(x: bounds.midX - size.width / 2 - 14, y: 40, width: size.width + 28, height: size.height + 14)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        s.draw(at: NSPoint(x: box.minX + 14, y: box.minY + 7))
    }

    // MARK: Hit-testing

    /// The text position under a point: the nearest line vertically, then the nearest character
    /// boundary in it. Points left of a line go to its start, right of it to its end.
    private func position(at p: NSPoint) -> Int? {
        guard !lines.isEmpty else { return nil }
        func distance(_ line: TextLine) -> CGFloat {
            let dy = p.y < line.frame.minY ? line.frame.minY - p.y : p.y > line.frame.maxY ? p.y - line.frame.maxY : 0
            let dx = p.x < line.frame.minX ? line.frame.minX - p.x : p.x > line.frame.maxX ? p.x - line.frame.maxX : 0
            return dy * 4 + dx // rows matter more than columns
        }
        guard let line = lines.min(by: { distance($0) < distance($1) }) else { return nil }
        let index = line.boxes.firstIndex { p.x < $0.midX } ?? line.text.count
        return line.start + index
    }

    private func line(at p: NSPoint) -> TextLine? {
        lines.first { $0.frame.insetBy(dx: -4, dy: -3).contains(p) }
    }

    private var fullText: [Character] {
        lines.flatMap { $0.text + ["\n"] }
    }

    private var selectedText: String {
        guard let selection else { return "" }
        let all = fullText
        let r = selection.clamped(to: 0..<all.count)
        return String(all[r]).trimmingCharacters(in: .newlines)
    }

    // MARK: Mouse

    override func resetCursorRects() {
        for line in lines { addCursorRect(line.frame.insetBy(dx: -4, dy: -3), cursor: .iBeam) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        dragged = false
        guard !reading, let pos = position(at: p) else { return }
        switch event.clickCount {
        case 2: selectWord(at: pos)
        case 3: if let line = line(at: p) ?? lines.first(where: { pos >= $0.start && pos <= $0.start + $0.text.count }) {
                    selection = line.start..<(line.start + line.text.count)
                }
        default:
            anchor = pos
            selection = pos..<pos
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor, let pos = position(at: convert(event.locationInWindow, from: nil)) else { return }
        dragged = true
        selection = min(anchor, pos)..<max(anchor, pos)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { anchor = nil }
        // A plain click away from any text closes, like clicking outside a selection mode.
        if event.clickCount == 1, !dragged, line(at: convert(event.locationInWindow, from: nil)) == nil, !reading {
            ScreenText.close()
        }
    }

    private func selectWord(at pos: Int) {
        guard let line = lines.first(where: { pos >= $0.start && pos <= $0.start + $0.text.count }) else { return }
        var lo = min(pos - line.start, line.text.count - 1), hi = lo
        guard lo >= 0, !line.text[lo].isWhitespace else { return }
        while lo > 0, !line.text[lo - 1].isWhitespace { lo -= 1 }
        while hi < line.text.count, !line.text[hi].isWhitespace { hi += 1 }
        selection = (line.start + lo)..<(line.start + hi)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers?.lowercased()
        switch event.keyCode {
        case 53: ScreenText.close()                                          // ⎋
        case 36, 76: copySelection()                                         // ↩ ⌤
        default:
            if chars == "c" { copySelection() }
            else if chars == "a", event.modifierFlags.contains(.command) { selection = 0..<fullText.count; needsDisplay = true }
            else { super.keyDown(with: event) }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": copySelection(); return true
        case "a": selection = 0..<fullText.count; needsDisplay = true; return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    private func copySelection() {
        let text = selectedText
        guard !text.isEmpty else { return }
        ScreenText.copy(text)
    }
}

// MARK: - Trigger

/// Tap ⌘, then press and hold it: opens the overlay. A ⌘ tap is a short press with nothing else;
/// the second press must follow within 0.35 s and be held 0.25 s. Any other key, modifier, click or
/// scroll resets it, so ⌘C, ⌘-click or ⌘⇥ never trigger anything. Called from the key tap (main run loop).
enum CommandHold {
    private static let tapMax: TimeInterval = 0.3
    private static let gap: TimeInterval = 0.35
    private static let hold: TimeInterval = 0.25

    private static var downAt: Date?
    private static var tappedAt: Date?
    private static var work: DispatchWorkItem?
    private static var mouseMonitor: Any?

    static func flagsChanged(_ flags: CGEventFlags) {
        guard AppSettings.shared.screenTextHoldCommand else { return }
        installMouseMonitor()
        let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
        let current = flags.intersection(modifiers)
        if current == .maskCommand {
            // ⌘ went down alone.
            if let tappedAt, Date.now.timeIntervalSince(tappedAt) < gap {
                self.tappedAt = nil
                armHold()
            } else {
                downAt = .now
            }
        } else if current.isEmpty {
            // ⌘ released: was it a tap?
            work?.cancel()
            work = nil
            if let downAt, Date.now.timeIntervalSince(downAt) < tapMax { tappedAt = .now } else { tappedAt = nil }
            downAt = nil
        } else {
            reset()
        }
    }

    /// Any key press while ⌘ is involved.
    static func cancel() { if downAt != nil || tappedAt != nil || work != nil { reset() } }

    private static func reset() {
        downAt = nil
        tappedAt = nil
        work?.cancel()
        work = nil
    }

    private static func armHold() {
        guard !ScreenText.isActive else { return }
        let w = DispatchWorkItem {
            work = nil
            ScreenText.start(fromHold: true)
        }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: w)
    }

    private static func installMouseMonitor() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { _ in
            cancel()
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
}
