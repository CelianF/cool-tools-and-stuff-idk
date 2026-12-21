import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A file shelf that lives in the notch. Drag files toward the notch and it springs open to take
/// them; closed, it's just the notch with a tray icon and the number of files on its sides. Hover it
/// to open it again and drag the files anywhere. On a Mac without a notch it sits at the top centre.
@Observable
final class Shelf {
    static let shared = Shelf()

    private(set) var items: [URL] = []
    private(set) var isOpen = false
    fileprivate(set) var targeted = false

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var dragCountAtRest = NSPasteboard(name: .drag).changeCount
    @ObservationIgnored private var closeWork: DispatchWorkItem?
    @ObservationIgnored private var hideWork: DispatchWorkItem?
    @ObservationIgnored private var dropping = false

    static let openWidth: CGFloat = 460
    static let openBody: CGFloat = 112
    /// How far the closed shelf's icon and count stick out on each side of the notch.
    static let earWidth: CGFloat = 34

    // Springs: open with a little overshoot, close almost without (the same feel as QuartzNotch).
    static let openAnimation: Animation = .spring(duration: 0.38, bounce: 0.18, blendDuration: 0.1)
    static let closeAnimation: Animation = .spring(duration: 0.33, bounce: 0.015, blendDuration: 0.08)

    private init() {
        items = (UserDefaults.standard.stringArray(forKey: "shelfItems") ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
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
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.panel?.setFrame(self?.panelFrame ?? .zero, display: true)
        }
        showClosedIfNeeded()
    }

    // MARK: Items

    func add(_ urls: [URL]) {
        items.append(contentsOf: urls.filter { $0.isFileURL && !items.contains($0) })
        save()
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        save()
        if items.isEmpty { close() }
    }

    func clear() {
        items = []
        save()
        close()
    }

    private func save() { UserDefaults.standard.set(items.map(\.path), forKey: "shelfItems") }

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
        let height = n.height + Self.openBody + 12 // room for the spring's overshoot
        return NSRect(x: n.midX - (Self.openWidth + 40) / 2, y: n.maxY - height, width: Self.openWidth + 40, height: height)
    }

    private var openRect: NSRect {
        let n = notch
        let height = n.height + Self.openBody
        return NSRect(x: n.midX - Self.openWidth / 2, y: n.maxY - height, width: Self.openWidth, height: height)
    }

    private var closedRect: NSRect { notch.insetBy(dx: items.isEmpty ? 0 : -Self.earWidth, dy: 0) }

    // MARK: Opening and closing

    private func track(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        let drag = NSPasteboard(name: .drag)
        switch event.type {
        case .leftMouseUp:
            dragCountAtRest = drag.changeCount
            if dropping {
                dropping = false
                scheduleClose(after: items.isEmpty ? 0.1 : 0.8)
            }
        case .leftMouseDragged:
            let draggingFiles = drag.changeCount != dragCountAtRest
                && drag.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            guard draggingFiles else { break }
            if notch.insetBy(dx: -140, dy: -90).contains(location) || (isOpen && openRect.insetBy(dx: -24, dy: -24).contains(location)) {
                dropping = true
                open()
            } else if dropping {
                dropping = false
                scheduleClose(after: 0.15)
            }
        default:
            if !items.isEmpty, closedRect.insetBy(dx: -4, dy: -2).contains(location) {
                open()
            } else if isOpen, !openRect.insetBy(dx: -18, dy: -18).contains(location) {
                scheduleClose(after: 0.3)
            } else {
                closeWork?.cancel()
            }
        }
    }

    private func open() {
        closeWork?.cancel()
        hideWork?.cancel()
        let p = ensurePanel()
        p.ignoresMouseEvents = false
        if !p.isVisible { p.orderFrontRegardless() }
        guard !isOpen else { return }
        withAnimation(Self.openAnimation) { isOpen = true }
    }

    private func scheduleClose(after delay: TimeInterval) {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close() }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func close() {
        guard !targeted else { return }
        if isOpen { withAnimation(Self.closeAnimation) { isOpen = false } }
        // Closed, the panel lets every click through to the menu bar under it.
        panel?.ignoresMouseEvents = true
        showClosedIfNeeded()
    }

    /// With files on it the closed shelf stays visible (icon + count); empty, it goes away once the
    /// closing animation is over.
    private func showClosedIfNeeded() {
        hideWork?.cancel()
        if !items.isEmpty, AppSettings.shared.shelfEnabled {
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
        // Above the menu bar, so the shelf grows out of the notch.
        p.level = NSWindow.Level(Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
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

    private var size: CGSize {
        if shelf.isOpen { return CGSize(width: Shelf.openWidth, height: notch.height + Shelf.openBody) }
        return CGSize(width: notch.width + (shelf.items.isEmpty ? 0 : Shelf.earWidth * 2), height: notch.height)
    }

    var body: some View {
        ZStack(alignment: .top) {
            NotchOutline(top: shelf.isOpen ? 14 : 6, bottom: shelf.isOpen ? 26 : 10)
                .fill(.black)
                .frame(width: size.width + (shelf.isOpen ? 28 : 12), height: size.height)
            if shelf.isOpen {
                openContent
                    .frame(width: Shelf.openWidth - 16, height: Shelf.openBody)
                    .padding(.top, notch.height)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top))
                                                .animation(Shelf.openAnimation.delay(0.05)),
                                            removal: .opacity.animation(.easeOut(duration: 0.12))))
            } else if !shelf.items.isEmpty {
                closedContent
                    .frame(width: size.width, height: notch.height)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle()) // the whole panel takes drops while open
        .dropDestination(for: URL.self) { urls, _ in
            shelf.add(urls)
            return true
        } isTargeted: { shelf.setTargeted($0) }
        .environment(\.colorScheme, .dark)
    }

    /// Closed: a tray on the left of the notch, the file count on the right.
    private var closedContent: some View {
        HStack(spacing: 0) {
            Image(systemName: "tray.full.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: Shelf.earWidth)
            Spacer(minLength: 0)
            Text("\(shelf.items.count)")
                .font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
                .frame(width: Shelf.earWidth)
        }
        .foregroundStyle(.white.opacity(0.9))
        .animation(.snappy, value: shelf.items.count)
    }

    @ViewBuilder private var openContent: some View {
        if shelf.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 24))
                    .symbolEffect(.bounce, value: shelf.targeted)
                Text("Drop files on the shelf").font(.callout.weight(.medium))
            }
            .foregroundStyle(.white.opacity(shelf.targeted ? 1 : 0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.items, id: \.self) { url in
                            ShelfItem(url: url).transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 12)
                    .animation(.snappy, value: shelf.items)
                }
                VStack {
                    Text("\(shelf.items.count)").font(.caption.weight(.bold)).monospacedDigit()
                    Button { shelf.clear() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .help("Clear the shelf")
                }
                .foregroundStyle(.white.opacity(0.6))
                .padding(.trailing, 12)
            }
            .overlay {
                if shelf.targeted {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                        .padding(6)
                }
            }
        }
    }
}

private struct ShelfItem: View {
    let url: URL
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: 44, height: 44)
            Text(url.lastPathComponent)
                .font(.system(size: 10)).lineLimit(2).multilineTextAlignment(.center)
                .frame(width: 70)
                .foregroundStyle(.white)
        }
        .padding(4)
        .background(hovering ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 10))
        .scaleEffect(hovering ? 1.04 : 1)
        .animation(.snappy(duration: 0.18), value: hovering)
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { Shelf.shared.remove(url) } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.white, .gray)
                }
                .buttonStyle(.plain)
            }
        }
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help(url.path)
    }
}

