import AppKit
import CryptoKit
import LocalAuthentication
import QuickLookThumbnailing
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A shelf that lives in the notch, for files and for things you paste.
/// - Drag files toward the notch: it springs open to take them. Drag one out and drop it somewhere,
///   and it leaves the shelf.
/// - With the pointer on the notch (or on the open shelf), ⌘V keeps what's on the clipboard.
/// - Closed, it's the notch with a tray icon and the number of items; hover it to see the files on
///   one side and the pasted history, one line each with Copy and Delete, on the other.
///   Empty, it never opens (except to take dropped files).
/// Pasted things are kept encrypted (AES-GCM, key in the login keychain); passwords show as dots,
/// need Touch ID to be shown or copied, and are wiped from the clipboard after 90 s. The shelf
/// never appears in screenshots or screen sharing. On a Mac without a notch it sits at the top centre.
@Observable
final class Shelf {
    static let shared = Shelf()

    private(set) var items: [URL] = []
    private(set) var clips: [Clip] = []
    private(set) var isOpen = false
    fileprivate(set) var targeted = false
    /// Bumped on each paste, for a little bounce.
    fileprivate(set) var pasted = 0

    var isEmpty: Bool { items.isEmpty && clips.isEmpty }
    var count: Int { items.count + clips.count }

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var dragCountAtRest = NSPasteboard(name: .drag).changeCount
    @ObservationIgnored private var closeWork: DispatchWorkItem?
    @ObservationIgnored private var hideWork: DispatchWorkItem?
    @ObservationIgnored private var dropping = false
    /// Keeps the shelf open while Touch ID is asked.
    @ObservationIgnored fileprivate var pinned = false
    /// Set by a ⌘V: the pointer is already on the notch, but the shelf waits for it to leave and come back.
    @ObservationIgnored private var holdClosed = false
    @ObservationIgnored private var closeAt = Date.distantFuture

    static let openWidth: CGFloat = 400
    static let filesHeight: CGFloat = 74
    static let rowHeight: CGFloat = 24
    static let visibleRows = 5
    /// The tallest the open body gets: the files, then five lines of history.
    static let moreHeight: CGFloat = 0
    static let maxBody: CGFloat = filesHeight + 6 + CGFloat(visibleRows) * rowHeight + 6 + moreHeight + 8

    /// Grows with what's on it: the files box if there are files, then up to five history lines.
    var openBody: CGFloat {
        let files: CGFloat = items.isEmpty && !clips.isEmpty ? 0 : Self.filesHeight
        let rows = min(clips.count, Self.visibleRows)
        let list: CGFloat = rows == 0 ? 0 : CGFloat(rows) * Self.rowHeight + 6
            + (clips.count > Self.visibleRows ? Self.moreHeight : 0)
        return files + (files > 0 && list > 0 ? 6 : 0) + list + 8
    }
    /// How far the closed shelf's icon and count stick out on each side of the notch.
    static let earWidth: CGFloat = 34
    static let maxClips = 50

    // Springs: open with a little overshoot, close almost without (the same feel as QuartzNotch).
    static let openAnimation: Animation = .spring(duration: 0.38, bounce: 0.18, blendDuration: 0.1)
    static let closeAnimation: Animation = .spring(duration: 0.33, bounce: 0.015, blendDuration: 0.08)

    private init() {
        items = (UserDefaults.standard.stringArray(forKey: "shelfItems") ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        clips = ClipVault.load()
    }

    func update() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard AppSettings.shared.shelfEnabled else {
            isOpen = false
            panel?.orderOut(nil)
            return
        }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] in self?.track($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] in self?.track($0); return $0 }) {
            monitors.append(local)
        }
        // The files scroll sideways only: an up/down swipe over them would scroll them too
        // (macOS turns it into a sideways scroll), so it's dropped there.
        if let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            guard let self, self.isOpen, !self.items.isEmpty, self.filesRect.contains(NSEvent.mouseLocation),
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
            return nil
        }) {
            monitors.append(scroll)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.panel?.setFrame(self?.panelFrame ?? .zero, display: true)
        }
        showClosedIfNeeded()
    }

    // MARK: Files

    func add(_ urls: [URL]) {
        items.append(contentsOf: urls.filter { $0.isFileURL && !items.contains($0) })
        saveItems()
    }

    func remove(_ url: URL) {
        withAnimation(.snappy) { items.removeAll { $0 == url } }
        saveItems()
        closeIfEmpty()
    }

    enum Kind { case files, clips }

    func clear() {
        items = []
        clips = []
        saveItems()
        ClipVault.save(clips)
        close()
    }

    func clear(_ kind: Kind) {
        withAnimation(.snappy) {
            switch kind {
            case .files: items = []
            case .clips: clips = []
            }
        }
        if kind == .files { saveItems() } else { ClipVault.save(clips) }
        closeIfEmpty()
    }

    private func saveItems() { UserDefaults.standard.set(items.map(\.path), forKey: "shelfItems") }

    /// Files moved or deleted since they were shelved go away.
    private func pruneMissing() {
        let present = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if present != items { items = present; saveItems() }
    }

    // MARK: Clipboard

    /// Keeps what's on the clipboard: files go with the files, text and images into the history.
    @discardableResult
    func pasteClipboard() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            withAnimation(.snappy) { add(urls) }
        } else if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let concealed = pb.types?.contains(.concealed) == true
            insert(Clip(kind: .text, text: text, secret: concealed || Clip.looksLikePassword(text)))
        } else if let png = Self.pngData(from: pb), png.count < 25_000_000 {
            insert(Clip(kind: .image, image: png))
        } else {
            NSSound.beep()
            return false
        }
        // No opening: the closed shelf's count ticks up (and shows up if it was empty).
        pasted += 1
        if !isOpen { holdClosed = true }
        showClosedIfNeeded()
        return true
    }

    private func insert(_ clip: Clip) {
        withAnimation(.snappy) {
            // The same thing pasted again moves to the front instead of appearing twice.
            clips.removeAll { $0.kind == clip.kind && $0.text == clip.text && $0.image == clip.image }
            clips.insert(clip, at: 0)
            if clips.count > Self.maxClips { clips.removeLast(clips.count - Self.maxClips) }
        }
        ClipVault.save(clips)
    }

    func delete(_ clip: Clip) {
        withAnimation(.snappy) { clips.removeAll { $0.id == clip.id } }
        ClipVault.save(clips)
        closeIfEmpty()
    }

    func toggleSecret(_ clip: Clip) {
        guard let i = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        clips[i].secret.toggle()
        ClipVault.save(clips)
    }

    func copy(_ clip: Clip, done: @escaping () -> Void = {}) {
        let write = {
            let pb = NSPasteboard.general
            pb.clearContents()
            switch clip.kind {
            case .text:
                pb.setString(clip.text ?? "", forType: .string)
            case .image:
                if let data = clip.image { pb.setData(data, forType: .png) }
            }
            if clip.secret {
                // Clipboard managers skip these (nspasteboard.org); and the password doesn't linger.
                pb.setData(Data(), forType: .concealed)
                pb.setData(Data(), forType: .transient)
                let count = pb.changeCount
                DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                    if pb.changeCount == count { pb.clearContents() }
                }
            }
            done()
        }
        clip.secret ? SecretGate.unlock("copy a password from the shelf", then: write) : write()
    }

    func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    private static func pngData(from pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pb), let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// ⌘V with the pointer on the notch or the open shelf. Called from the key tap (main run loop).
    func handlePaste(_ key: UInt16, _ mods: KeyCombo.Modifiers, isRepeat: Bool) -> Bool {
        guard AppSettings.shared.shelfEnabled, mods == .command, pointerOnShelf,
              KeyNames.character(for: key) == "v" else { return false }
        if !isRepeat { DispatchQueue.main.async { self.pasteClipboard() } }
        return true
    }

    private var pointerOnShelf: Bool {
        let location = NSEvent.mouseLocation
        return notch.insetBy(dx: -Self.earWidth - 6, dy: -4).contains(location)
            || (isOpen && openRect.insetBy(dx: -8, dy: -8).contains(location))
    }

    // MARK: Geometry

    /// The screen with the notch, else the main one.
    private var screen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first }

    /// The notch (or a menu-bar-height strip at the top centre), in screen coordinates.
    var notch: NSRect {
        guard let screen else { return .zero }
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = f.width - left.width - right.width
            return NSRect(x: f.minX + left.width, y: f.maxY - screen.safeAreaInsets.top, width: width, height: screen.safeAreaInsets.top)
        }
        let height = max(f.maxY - screen.visibleFrame.maxY, 24)
        return NSRect(x: f.midX - 90, y: f.maxY - height, width: 180, height: height)
    }

    /// The panel is always the open size; the black shape inside animates between the two.
    private var panelFrame: NSRect {
        let n = notch
        let height = n.height + Self.maxBody + 12 // room for the spring's overshoot
        return NSRect(x: n.midX - (Self.openWidth + 40) / 2, y: n.maxY - height, width: Self.openWidth + 40, height: height)
    }

    private var openRect: NSRect {
        let n = notch
        let height = n.height + openBody
        return NSRect(x: n.midX - Self.openWidth / 2, y: n.maxY - height, width: Self.openWidth, height: height)
    }

    /// The files box (the top of the open shelf), in screen coordinates.
    private var filesRect: NSRect {
        let r = openRect
        return NSRect(x: r.minX, y: notch.minY - Self.filesHeight, width: r.width, height: Self.filesHeight)
    }

    private var closedRect: NSRect { notch.insetBy(dx: isEmpty ? 0 : -Self.earWidth, dy: 0) }

    // MARK: Opening and closing

    /// Posted on every pointer event and when the shelf closes: file cards check whether the
    /// pointer is still on them (AppKit misses exits when cards move or the shelf shrinks).
    static let pointerChanged = Notification.Name("ShelfPointerChanged")

    private func track(_ event: NSEvent) {
        defer { NotificationCenter.default.post(name: Self.pointerChanged, object: nil) }
        let location = NSEvent.mouseLocation
        let drag = NSPasteboard(name: .drag)
        switch event.type {
        case .leftMouseUp:
            dragCountAtRest = drag.changeCount
            if dropping {
                dropping = false
                scheduleClose(after: isEmpty ? 0.1 : 0.8)
            }
        case .leftMouseDragged:
            let draggingFiles = drag.changeCount != dragCountAtRest
                && drag.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            guard draggingFiles else { break }
            if notch.insetBy(dx: -140, dy: -90).contains(location) || (isOpen && openRect.insetBy(dx: -24, dy: -24).contains(location)) {
                dropping = true
                open()
            } else if dropping || isOpen {
                dropping = false
                scheduleClose(after: 0.15)
            }
        default:
            let onNotch = closedRect.insetBy(dx: -4, dy: -2).contains(location)
            if !onNotch { holdClosed = false }
            if !isEmpty, onNotch, !holdClosed {
                open()
            } else if isOpen, !openRect.insetBy(dx: -8, dy: -8).contains(location) {
                // Pointer gone: the farther it went, the sooner the shelf goes. Just past the edge
                // it waits 0.7 s; 160 pt away or more, it closes at once.
                let distance = Self.distance(from: location, to: openRect)
                if distance >= 160 {
                    closeWork?.cancel()
                    close()
                } else {
                    let delay = 0.7 * (1 - distance / 160)
                    if closeWork?.isCancelled ?? true || Date.now.addingTimeInterval(delay) < closeAt {
                        closeAt = .now.addingTimeInterval(delay)
                        scheduleClose(after: delay)
                    }
                }
            } else {
                closeWork?.cancel()
                closeWork = nil
            }
        }
    }

    private static func distance(from p: NSPoint, to r: NSRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// ⎋ while the shelf is open shrinks it back (it then waits for the pointer to leave and return).
    func handleEscape(_ key: UInt16, _ mods: KeyCombo.Modifiers) -> Bool {
        guard isOpen, key == 53, mods.isEmpty else { return false }
        DispatchQueue.main.async {
            self.holdClosed = true
            self.targeted = false
            self.closeWork?.cancel()
            self.close()
        }
        return true
    }

    /// Whether a screen point is on the shelf (open, or the notch).
    fileprivate func covers(_ point: NSPoint) -> Bool {
        notch.insetBy(dx: -Self.earWidth - 6, dy: -4).contains(point) || openRect.insetBy(dx: -8, dy: -8).contains(point)
    }

    /// A drag that started on the shelf is over.
    fileprivate func dragEnded() {
        dragCountAtRest = NSPasteboard(name: .drag).changeCount
        dropping = false
    }

    private func open() {
        closeWork?.cancel()
        hideWork?.cancel()
        let p = ensurePanel()
        p.ignoresMouseEvents = false
        if !p.isVisible { p.orderFrontRegardless() }
        guard !isOpen else { return }
        pruneMissing()
        withAnimation(Self.openAnimation) { isOpen = true }
    }

    private func scheduleClose(after delay: TimeInterval) {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.closeWork = nil
            self?.close()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func closeIfEmpty() {
        if isEmpty, !pointerOnShelf { close() }
    }

    private func close() {
        guard !targeted, !pinned else { return }
        if isOpen { withAnimation(Self.closeAnimation) { isOpen = false } }
        NotificationCenter.default.post(name: Self.pointerChanged, object: nil)
        // Closed, the panel lets every click through to the menu bar under it.
        panel?.ignoresMouseEvents = true
        showClosedIfNeeded()
    }

    /// With things on it the closed shelf stays visible (icon + count); empty, it goes away once the
    /// closing animation is over.
    private func showClosedIfNeeded() {
        hideWork?.cancel()
        if !isEmpty, AppSettings.shared.shelfEnabled {
            let p = ensurePanel()
            p.ignoresMouseEvents = !isOpen
            if !p.isVisible { p.orderFrontRegardless() }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen else { return }
            self.panel?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: panelFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        // Never in screenshots, recordings or screen sharing: it may show what you pasted.
        p.sharingType = .none
        // Above the menu bar, so the shelf grows out of the notch.
        // Above MenuBarDimmer (+3), which must not darken the open shelf.
        p.level = NSWindow.Level(Int(CGWindowLevelForKey(.mainMenuWindow)) + 4)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ShelfView(notch: notch.size))
        p.setFrame(panelFrame, display: false)
        panel = p
        return p
    }

    fileprivate func setTargeted(_ value: Bool) {
        targeted = value
        if value { closeWork?.cancel() }
    }
}

extension NSPasteboard.PasteboardType {
    /// nspasteboard.org markers: set by password managers, honoured by clipboard managers.
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
}

// MARK: - Clips

struct Clip: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case text, image }
    var id = UUID()
    var date = Date()
    let kind: Kind
    var text: String?
    var image: Data?
    var secret = false

    /// One word, 8–128 characters, at least three of: lowercase, uppercase, digits, symbols.
    static func looksLikePassword(_ s: String) -> Bool {
        guard (8...128).contains(s.count), !s.contains(where: \.isWhitespace), !s.contains("://") else { return false }
        let kinds = [s.contains(where: \.isLowercase), s.contains(where: \.isUppercase),
                     s.contains(where: \.isNumber), s.contains { !$0.isLetter && !$0.isNumber }]
        return kinds.filter { $0 }.count >= 3
    }
}

/// The pasted history, sealed with AES-GCM in Application Support (readable by you only). The key
/// is a random 256-bit key in the login keychain, usable only while the Mac is unlocked, never synced.
enum ClipVault {
    private static let file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cool Tools", isDirectory: true).appendingPathComponent("Clipboard.vault")
    private static let service = "com.celianf.cooltools.shelf"

    static func load() -> [Clip] {
        guard FileManager.default.fileExists(atPath: file.path), let data = try? Data(contentsOf: file), let key,
              let box = try? AES.GCM.SealedBox(combined: data), let plain = try? AES.GCM.open(box, using: key) else { return [] }
        return (try? JSONDecoder().decode([Clip].self, from: plain)) ?? []
    }

    static func save(_ clips: [Clip]) {
        guard !clips.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let key, let plain = try? JSONEncoder().encode(clips),
              let sealed = try? AES.GCM.seal(plain, using: key).combined else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? sealed.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Read once; created the first time. If the keychain refuses (denied), nothing is saved to disk.
    private static let key: SymmetricKey? = {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: "vault-key"]
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard status == errSecItemNotFound else { return nil }
        let key = SymmetricKey(size: .bits256)
        var add = base
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrLabel as String] = "Cool Tools shelf"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? key : nil
    }()
}

/// Touch ID (or the Mac's password) before a password is shown or copied; good for 5 minutes.
enum SecretGate {
    private static var until = Date.distantPast

    static func unlock(_ reason: String, then action: @escaping () -> Void) {
        guard AppSettings.shared.shelfSecretAuth, Date.now >= until else { return action() }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return action() }
        Shelf.shared.pinned = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                Shelf.shared.pinned = false
                guard ok else { return }
                until = .now + 300
                action()
            }
        }
    }
}

// MARK: - Shape

/// The notch outline: flared ("ear") corners where it meets the top of the screen, rounded corners
/// at the bottom. Both radii animate, so the shape stays a notch while it grows.
struct NotchOutline: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = min(top, r.width / 4), b = min(bottom, r.height / 2, (r.width - 2 * t) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        // Left ear: curve from the screen edge into the side wall.
        p.addArc(tangent1End: CGPoint(x: r.minX + t, y: r.minY), tangent2End: CGPoint(x: r.minX + t, y: r.maxY), radius: t)
        p.addArc(tangent1End: CGPoint(x: r.minX + t, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: b)
        p.addArc(tangent1End: CGPoint(x: r.maxX - t, y: r.maxY), tangent2End: CGPoint(x: r.maxX - t, y: r.minY), radius: b)
        p.addArc(tangent1End: CGPoint(x: r.maxX - t, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: t)
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Views

private struct ShelfView: View {
    let notch: CGSize
    private let shelf = Shelf.shared
    /// Which counter was clicked: its Clear pill shows.
    @State private var arming: Shelf.Kind?

    private var size: CGSize {
        if shelf.isOpen { return CGSize(width: Shelf.openWidth, height: notch.height + shelf.openBody) }
        // 1 px more on every side than the notch, so none of the real notch's edge shows around it.
        return CGSize(width: notch.width + (shelf.isEmpty ? 0 : Shelf.earWidth * 2) + 2, height: notch.height + 1)
    }

    var body: some View {
        ZStack(alignment: .top) {
            NotchOutline(top: shelf.isOpen ? 12 : 6, bottom: shelf.isOpen ? 20 : 10)
                .fill(.black)
                .frame(width: size.width + (shelf.isOpen ? 24 : 12), height: size.height)
            if shelf.isOpen {
                openContent
                    .frame(width: Shelf.openWidth - 16, height: shelf.openBody)
                    .padding(.top, notch.height)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top))
                                                .animation(Shelf.openAnimation.delay(0.05)),
                                            removal: .opacity.animation(.easeOut(duration: 0.08))))
            } else if !shelf.isEmpty {
                closedContent
                    .frame(width: size.width, height: notch.height)
                    .transition(.opacity)
            }
            if shelf.isOpen {
                header
                    .frame(height: notch.height)
                    .transition(.opacity.animation(.easeOut(duration: 0.15)))
            }
        }
        // Nothing is ever drawn outside the black: while it shrinks back, what's still fading out
        // (a row's ✕ at the edge…) is cut by the same animated outline.
        .mask(alignment: .top) {
            NotchOutline(top: shelf.isOpen ? 12 : 6, bottom: shelf.isOpen ? 20 : 10)
                .frame(width: size.width + (shelf.isOpen ? 24 : 12), height: size.height)
        }
        .onChange(of: shelf.isOpen) { arming = nil }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle()) // the whole panel takes drops while open
        .dropDestination(for: URL.self) { urls, _ in
            shelf.add(urls)
            return true
        } isTargeted: { shelf.setTargeted($0) }
        .environment(\.colorScheme, .dark)
    }

    /// Open: the files count centred in the black left of the notch, the pasted-text count right
    /// of it. Click one and it turns into a Clear pill for that side (back after a few seconds).
    private var header: some View {
        let side = (Shelf.openWidth + 24 - notch.width) / 2
        return HStack(spacing: 0) {
            counter(.files, symbol: "tray.full.fill", count: shelf.items.count).frame(width: side)
            Color.clear.frame(width: notch.width)
            counter(.clips, symbol: "text.alignleft", count: shelf.clips.count).frame(width: side)
        }
        .foregroundStyle(.white.opacity(0.85))
    }

    @ViewBuilder private func counter(_ kind: Shelf.Kind, symbol: String, count: Int) -> some View {
        if arming == kind {
            Button {
                withAnimation(.snappy) { arming = nil }
                shelf.clear(kind)
            } label: {
                Text("Clear")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.92), in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        } else {
            Button {
                withAnimation(.snappy) { arming = kind }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if arming == kind { withAnimation(.snappy) { arming = nil } }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                    Text("\(count)").font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
                }
                .padding(.horizontal, 6)
                .frame(height: 22)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(kind == .files ? "Files on the shelf · click to clear" : "Pasted text and images · click to clear")
            .opacity(count == 0 ? 0.35 : 1)
            .disabled(count == 0)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    /// Closed: a tray on the left of the notch, the item count on the right.
    private var closedContent: some View {
        HStack(spacing: 0) {
            // Only pasted things on it: the text icon, like the open shelf's counter.
            Image(systemName: shelf.items.isEmpty ? "text.alignleft" : "tray.full.fill")
                .font(.system(size: 12, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: shelf.pasted)
                .frame(width: Shelf.earWidth)
            Spacer(minLength: 0)
            Text("\(shelf.count)")
                .font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
                .frame(width: Shelf.earWidth)
        }
        .foregroundStyle(.white.opacity(0.9))
        .animation(.snappy, value: shelf.count)
    }

    /// The files box on top, the pasted history under it.
    private var openContent: some View {
        VStack(spacing: 6) {
            if !shelf.items.isEmpty || shelf.clips.isEmpty {
                filesBlock.frame(height: Shelf.filesHeight)
            }
            if !shelf.clips.isEmpty {
                ClipList()
                    .frame(height: CGFloat(min(shelf.clips.count, Shelf.visibleRows)) * Shelf.rowHeight + 6
                        + (shelf.clips.count > Shelf.visibleRows ? Shelf.moreHeight : 0))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 4)
    }

    @State private var moreRight = false

    private var filesBlock: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(shelf.items, id: \.self) { url in
                    FileCard(url: url).transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4) // room for the hover buttons
            .frame(maxHeight: .infinity)
        }
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentOffset.x + g.containerSize.width < g.contentSize.width - 2
        } action: { _, more in withAnimation(.easeOut(duration: 0.15)) { moreRight = more } }
        .overlay(alignment: .trailing) { if moreRight { MoreHint(edge: .trailing) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Block())
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            if shelf.targeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
            }
        }
    }
}

/// The rounded, slightly lighter box each half sits in.
private struct Block: View {
    var body: some View { RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.06)) }
}

/// The pasted history: one line each, newest first, Copy and Delete at the end of the line.
private struct ClipList: View {
    private let shelf = Shelf.shared
    /// Lines scrolled past at the top.
    @State private var scrolled = 0
    /// Lines hidden below the visible ones.
    private var hiddenBelow: Int { max(shelf.clips.count - Shelf.visibleRows - scrolled, 0) }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(shelf.clips) { clip in
                    ClipRow(clip: clip).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.vertical, 3)
        }
        // From the line count and how far it's scrolled, not from the list's height, which is still
        // growing while the shelf opens (that made a "1" flash).
        .onScrollGeometryChange(for: Int.self) { g in
            max(Int((g.contentOffset.y / Shelf.rowHeight).rounded()), 0)
        } action: { _, scrolled in self.scrolled = scrolled }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A strong black fade over the bottom of the list, with the count of hidden lines on it.
        .overlay(alignment: .bottom) {
            if hiddenBelow > 0 {
                ZStack(alignment: .bottom) {
                    LinearGradient(stops: [.init(color: .black.opacity(0), location: 0),
                                           .init(color: .black.opacity(0.92), location: 0.45),
                                           .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.down")
                        Text("\(hiddenBelow)").monospacedDigit()
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.bottom, 1)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .defaultScrollAnchor(.top)
    }
}

/// A fade and a chevron on the edge where more is hidden; the chevron ignores the mouse.
private struct MoreHint: View {
    let edge: Edge

    var body: some View {
        let horizontal = edge == .trailing
        ZStack(alignment: horizontal ? .trailing : .bottom) {
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.9)],
                           startPoint: horizontal ? .leading : .top, endPoint: horizontal ? .trailing : .bottom)
                .frame(width: horizontal ? 36 : nil, height: horizontal ? nil : 18)
            HStack(spacing: 3) {
                Image(systemName: horizontal ? "chevron.right" : "chevron.down")
                Text("\(horizontal ? Shelf.shared.items.count : Shelf.shared.clips.count)")
                    .monospacedDigit()
            }
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(.white.opacity(0.6))
            .padding(horizontal ? .trailing : .bottom, 3)
        }
        .frame(maxWidth: horizontal ? nil : .infinity, maxHeight: horizontal ? .infinity : nil)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

private struct ClipRow: View {
    let clip: Clip
    @State private var hovering = false
    @State private var copiedByDoubleClick = 0
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 8) {
            preview
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                // The highlight stays on the text; the buttons keep their own look.
                .background(hovering ? Color.white.opacity(0.08) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
                .onHover { hovering = $0 }
                .onTapGesture(count: 2) { Shelf.shared.copy(clip) { copiedByDoubleClick += 1 } }
            CopyButton(size: 20, trigger: copiedByDoubleClick) { done in Shelf.shared.copy(clip, done: done) }
            RowButton(symbol: "xmark", help: "Remove") { Shelf.shared.delete(clip) }
        }
        .padding(.leading, 2)
        .padding(.trailing, 3)
        .frame(height: Shelf.rowHeight)
        .help("Pasted \(clip.date.formatted(date: .abbreviated, time: .shortened)) · double-click to copy · right-click for more")
        .contextMenu {
            if clip.kind == .text {
                if clip.secret { Button("Show for 10 Seconds") { reveal() } }
                Button(clip.secret ? "Not a Password" : "Treat as a Password") { Shelf.shared.toggleSecret(clip) }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        switch clip.kind {
        case .image:
            HStack(spacing: 6) {
                if let data = clip.image, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 30, height: 20).clipShape(.rect(cornerRadius: 4))
                }
                Text("Image").foregroundStyle(.white.opacity(0.6))
            }
            .font(.system(size: 12))
        case .text:
            if clip.secret, !revealed {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.system(size: 10))
                    Text("••••••••••").font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.75))
            } else {
                Text(oneLine(clip.text ?? ""))
                    .font(.system(size: 11.5, design: clip.secret ? .monospaced : .default))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func oneLine(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ⏎ ")
    }

    private func reveal() {
        SecretGate.unlock("show a password from the shelf") {
            revealed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { revealed = false }
        }
    }
}

private struct RowButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                .frame(width: 20, height: 20)
                .background(.white.opacity(hovering ? 0.28 : 0.14), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// A file: its icon and name; on hover, Copy (left) and Remove (right).
private struct FileCard: View {
    let url: URL
    /// From the AppKit drag view: SwiftUI's own hover gets stuck once that view has the pointer.
    @State private var hovering = false

    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: url.path))
                .resizable().aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .task(id: url) { thumbnail = await Self.thumbnail(of: url) }
            Text(url.lastPathComponent)
                .font(.system(size: 9.5)).lineLimit(1).truncationMode(.middle)
                .frame(width: 58)
                .foregroundStyle(.white)
        }
        .padding(.vertical, 4)
        .frame(width: 64, height: 62)
        .background(hovering ? Color.white.opacity(0.1) : .clear, in: .rect(cornerRadius: 12))
        // Drag it out from anywhere on the card; dropped somewhere, it leaves the shelf. Double-click
        // opens it. That AppKit view gets the mouse, so it also says when the pointer is on the card.
        .overlay(FileDragSource(url: url) { hovering = $0 })
        .overlay(alignment: .topLeading) {
            if hovering {
                CopyButton(size: 20, card: true) { done in Shelf.shared.copy(url); done() }
                    .offset(x: -3, y: -3)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovering { CardButton(symbol: "xmark", help: "Remove from the shelf") { Shelf.shared.remove(url) }.offset(x: 3, y: -3) }
        }
        .animation(.snappy(duration: 0.18), value: hovering)
        .help(url.path)
    }

    /// Quick Look's thumbnail (photos, PDFs, videos…), or nil to keep the Finder icon.
    private static func thumbnail(of url: URL) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 34, height: 34),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

private struct CardButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color(white: hovering ? 0.45 : 0.3), in: .circle)
                .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1.5))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

// MARK: - Dragging files out

/// An AppKit drag source, because SwiftUI's onDrag can't tell whether the drop happened: here a
/// file dropped anywhere outside the shelf leaves it.
private struct FileDragSource: NSViewRepresentable {
    let url: URL
    let hover: (Bool) -> Void
    func makeNSView(context: Context) -> FileDragView { FileDragView(url: url, hover: hover) }
    func updateNSView(_ view: FileDragView, context: Context) { view.url = url; view.hover = hover }
}

private final class FileDragView: NSView, NSDraggingSource {
    var url: URL
    var hover: (Bool) -> Void
    private var down: NSEvent?
    private var area: NSTrackingArea?

    init(url: URL, hover: @escaping (Bool) -> Void) {
        self.url = url
        self.hover = hover
        super.init(frame: .zero)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        // A little larger than the card, so its buttons (which stick out by 3 pt) count as on it.
        let a = NSTrackingArea(rect: bounds.insetBy(dx: -3, dy: -3), options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(a)
        area = a
    }

    private var inside = false
    private var scrollMonitor: Any?
    private var observer: NSObjectProtocol?

    override func mouseEntered(with event: NSEvent) { set(true) }

    override func mouseExited(with event: NSEvent) { set(false) }

    private func set(_ value: Bool) {
        guard value != inside else { return }
        inside = value
        hover(value)
    }

    /// When the list scrolls under a still pointer AppKit sends no enter/exit: look again after
    /// each scroll event, once the cards have moved.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard window != nil else { set(false); return }
        observer = NotificationCenter.default.addObserver(forName: Shelf.pointerChanged, object: nil, queue: .main) { [weak self] _ in
            self?.recheck()
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            DispatchQueue.main.async { self?.recheck() }
            return event
        }
    }

    private func recheck() {
        guard let window, Shelf.shared.isOpen else { return set(false) }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        set(bounds.insetBy(dx: -3, dy: -3).contains(p))
    }

    /// Swipes and the wheel go through this view to the file list under it: for a scroll event it
    /// isn't there at all (SwiftUI's ScrollView isn't an AppKit ancestor it could forward to).
    override func hitTest(_ point: NSPoint) -> NSView? {
        if NSApp.currentEvent?.type == .scrollWheel { return nil }
        return super.hitTest(point)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { NSWorkspace.shared.open(url); down = nil; return }
        down = event
    }

    override func mouseUp(with event: NSEvent) { down = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let down else { return }
        self.down = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let p = convert(down.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34), contents: icon)
        beginDraggingSession(with: [item], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .generic, .link] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        Shelf.shared.dragEnded()
        // Dropped back on the shelf itself: it stays.
        if operation != [], !Shelf.shared.covers(screenPoint) { Shelf.shared.remove(url) }
    }
}

/// Copy: the icon turns into a check for a moment once it's on the clipboard (no bubble).
private struct CopyButton: View {
    let size: CGFloat
    var card = false
    /// Bumped by the row when it copied by itself (double-click): plays the same check.
    var trigger = 0
    let action: (_ done: @escaping () -> Void) -> Void
    @State private var hovering = false
    @State private var copied = false

    private func confirm() {
        withAnimation(.snappy) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { withAnimation(.snappy) { copied = false } }
    }

    var body: some View {
        Button {
            action { confirm() }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc.fill")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(card || hovering || copied ? 1 : 0.8))
                .frame(width: size, height: size)
                .background(card ? Color(white: hovering ? 0.45 : 0.3) : .white.opacity(hovering ? 0.28 : 0.14), in: .circle)
                .overlay { if card { Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1.5) } }
                .scaleEffect(copied ? 1.12 : 1)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onChange(of: trigger) { confirm() }
        .help("Copy")
    }
}
