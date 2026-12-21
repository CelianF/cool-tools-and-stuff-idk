import AppKit
import SwiftUI

enum CornerDisplays: String, CaseIterable, Identifiable {
    case all, builtIn, external
    var id: String { rawValue }
    var title: String { switch self { case .all: "All displays"; case .builtIn: "Built-in only"; case .external: "External only" } }
}

/// What Displaperture did: black, click-through corner masks that round the corners of every display.
/// Each corner is its own tiny window (never one invisible window over the whole screen), so nothing
/// else on screen is covered or slowed down.
enum ScreenCorners {
    private static var windows: [NSWindow] = []
    private static var observing = false

    static func update() {
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   object: nil, queue: .main) { _ in update() }
        }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let s = AppSettings.shared
        guard s.cornersEnabled, s.cornerRadius > 0 else { return }
        for screen in NSScreen.screens where matches(screen, s.cornerDisplays) {
            for corner in Corner.allCases where corner.isTop ? s.cornersTop : s.cornersBottom {
                windows.append(window(for: corner, on: screen, settings: s))
            }
        }
    }

    private static func matches(_ screen: NSScreen, _ choice: CornerDisplays) -> Bool {
        guard choice != .all else { return true }
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        return (CGDisplayIsBuiltin(id) != 0) == (choice == .builtIn)
    }

    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isTop: Bool { self == .topLeft || self == .topRight }
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    }

    private static func window(for corner: Corner, on screen: NSScreen, settings: AppSettings) -> NSWindow {
        let radius = settings.cornerRadius
        // A continuous (squircle) corner starts curving about 1.53× the radius away from the edge.
        let size = ceil(radius * (settings.cornerContinuous ? 1.53 : 1))
        let f = screen.frame
        let origin = NSPoint(x: corner.isLeft ? f.minX : f.maxX - size, y: corner.isTop ? f.maxY - size : f.minY)
        let w = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        // Above the menu bar, the Dock and full-screen apps, like the display's own bezel.
        w.level = NSWindow.Level(Int(CGWindowLevelForKey(.overlayWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.sharingType = settings.cornersHiddenInScreenshots ? .none : .readOnly
        w.contentView = NSHostingView(rootView: CornerMask(corner: corner, radius: radius, continuous: settings.cornerContinuous))
        w.orderFrontRegardless()
        return w
    }
}

/// Black everywhere outside a rounded rectangle whose corner sits in this window's corner.
private struct CornerMask: View {
    let corner: ScreenCorners.Corner
    let radius: Double
    let continuous: Bool

    var body: some View {
        Canvas { context, size in
            // A rounded rect four times the window's size, anchored at the screen corner: only its
            // corner falls inside the window, and the even-odd fill blacks out what lies outside it.
            let big = CGSize(width: size.width * 4, height: size.height * 4)
            let x = corner.isLeft ? 0 : size.width - big.width
            let y = corner.isTop ? 0 : size.height - big.height
            var path = Path(CGRect(origin: .zero, size: size))
            path.addPath(RoundedRectangle(cornerRadius: radius, style: continuous ? .continuous : .circular)
                .path(in: CGRect(origin: CGPoint(x: x, y: y), size: big)))
            context.fill(path, with: .color(.black), style: FillStyle(eoFill: true))
        }
        .ignoresSafeArea()
    }
}
