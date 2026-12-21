import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A file shelf that lives in the notch. Drag files toward the notch and it opens to take them;
/// hover the notch later to get them back and drag them anywhere. On a Mac without a notch it sits
/// at the top centre of the main screen.
@Observable
final class Shelf {
    static let shared = Shelf()

    private(set) var items: [URL] = []
    /// True while a file drag is near: the shelf shows its drop target.
    fileprivate(set) var dropping = false
    fileprivate(set) var targeted = false

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var dragCountAtRest = NSPasteboard(name: .drag).changeCount
    @ObservationIgnored private var collapseWork: DispatchWorkItem?

    static let width: CGFloat = 440
    static let bodyHeight: CGFloat = 118

    private init() {
        items = (UserDefaults.standard.stringArray(forKey: "shelfItems") ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func update() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard AppSettings.shared.shelfEnabled else { collapse(); return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] in self?.track($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] in self?.track($0); return $0 }) {
            monitors.append(local)
        }
    }

    // MARK: Items

    func add(_ urls: [URL]) {
        let new = urls.filter { $0.isFileURL && !items.contains($0) }
        items.append(contentsOf: new)
        save()
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        save()
    }

    func clear() {
        items = []
        save()
        collapse()
    }

    private func save() { UserDefaults.standard.set(items.map(\.path), forKey: "shelfItems") }

    // MARK: Geometry

    /// The screen with the notch, else the main one.
    private var screen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first }

    /// The notch itself (or a menu-bar-height strip at the top centre).
    var notch: NSRect {
        guard let screen else { return .zero }
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = f.width - left.width - right.width
            return NSRect(x: f.minX + left.width, y: f.maxY - screen.safeAreaInsets.top, width: width, height: screen.safeAreaInsets.top)
        }
        let height = max(f.maxY - screen.visibleFrame.maxY, 24)
        return NSRect(x: f.midX - 100, y: f.maxY - height, width: 200, height: height)
    }

    private var panelFrame: NSRect {
        let n = notch
        let height = n.height + Self.bodyHeight
        return NSRect(x: n.midX - Self.width / 2, y: n.maxY - height, width: Self.width, height: height)
    }

    // MARK: Showing

    private func track(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        let drag = NSPasteboard(name: .drag)
        switch event.type {
        case .leftMouseUp:
            dragCountAtRest = drag.changeCount
            if dropping { dropping = false; scheduleCollapse(after: items.isEmpty ? 0 : 0.6) }
        case .leftMouseDragged:
            let draggingFiles = drag.changeCount != dragCountAtRest && drag.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            guard draggingFiles else { break }
            if notch.insetBy(dx: -120, dy: -80).contains(location) || (panel?.isVisible == true && panelFrame.insetBy(dx: -20, dy: -20).contains(location)) {
                dropping = true
                expand()
            } else if dropping {
                dropping = false
                scheduleCollapse(after: 0.2)
            }
        default:
            if !items.isEmpty, notch.insetBy(dx: -6, dy: -2).contains(location) {
                expand()
            } else if panel?.isVisible == true, !panelFrame.insetBy(dx: -16, dy: -16).contains(location) {
                scheduleCollapse(after: 0.35)
            } else {
                collapseWork?.cancel()
            }
        }
    }

    private func expand() {
        collapseWork?.cancel()
        let p = panel ?? makePanel()
        panel = p
        p.setFrame(panelFrame, display: true)
        if !p.isVisible { p.orderFrontRegardless() }
    }

    private func scheduleCollapse(after delay: TimeInterval) {
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.collapse() }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func collapse() {
        guard !targeted else { return }
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: panelFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        // Above the menu bar, so the shelf grows out of the notch.
        p.level = NSWindow.Level(Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ShelfView(notchHeight: notch.height))
        return p
    }

    fileprivate func setTargeted(_ value: Bool) {
        targeted = value
        if value { collapseWork?.cancel() }
    }
}

private struct ShelfView: View {
    let notchHeight: CGFloat
    private let shelf = Shelf.shared

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24, style: .continuous)
                .fill(.black)
        )
        .overlay(alignment: .bottom) {
            if shelf.targeted {
                UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            shelf.add(urls)
            return true
        } isTargeted: { shelf.setTargeted($0) }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        if shelf.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 26))
                Text("Drop files on the shelf").font(.callout.weight(.medium))
            }
            .foregroundStyle(.white.opacity(shelf.targeted ? 1 : 0.7))
        } else {
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(shelf.items, id: \.self) { ShelfItem(url: $0) }
                    }
                    .padding(.horizontal, 14)
                }
                Button { shelf.clear() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Clear the shelf")
                .padding(.trailing, 12)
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
                .resizable().frame(width: 48, height: 48)
            Text(url.lastPathComponent)
                .font(.system(size: 10)).lineLimit(2).multilineTextAlignment(.center)
                .frame(width: 72)
                .foregroundStyle(.white)
        }
        .padding(4)
        .background(hovering ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 10))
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
