import AppKit

/// Dims the menu bar in full screen, where macOS draws it in white on pure black: a click-through,
/// translucent black window over the bar. The black stays black, so only the text and icons get darker.
/// The list of spaces is private API, looked up at run time; nothing is shown if it's gone.
enum MenuBarDimmer {
    private static var windows: [NSWindow] = []
    private static var observing = false

    static func update() {
        if !observing {
            observing = true
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in update() }
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in update() }
        }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let s = AppSettings.shared
        guard s.dimMenuBar, menuBarStaysInFullScreen else { return }
        let fullScreen = fullScreenDisplays()
        for screen in NSScreen.screens where fullScreen.contains(uuid(of: screen)) || fullScreen.contains("Main") {
            windows.append(window(on: screen, amount: s.dimMenuBarAmount))
        }
    }

    /// System Settings → Menu Bar → "Automatically hide and show the menu bar". When the bar hides in
    /// full screen, its place can belong to the app, which must not be dimmed.
    static var menuBarStaysInFullScreen: Bool {
        let key = "AppleMenuBarVisibleInFullscreen" as CFString
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return (CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication) as? NSNumber)?.boolValue ?? false
    }

    // MARK: Spaces

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    /// UUIDs of the displays showing a full-screen space ("Main" when displays share their spaces).
    private static func fullScreenDisplays() -> Set<String> {
        let handle = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(handle, "CGSMainConnectionID"), let s = dlsym(handle, "CGSCopyManagedDisplaySpaces") else { return [] }
        let connection = unsafeBitCast(c, to: ConnectionFn.self)()
        let list = unsafeBitCast(s, to: SpacesFn.self)(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
        return Set(list.compactMap { display in
            let space = display["Current Space"] as? [String: Any]
            return space?["type"] as? Int == 4 ? display["Display Identifier"] as? String : nil
        })
    }

    private static func uuid(of screen: NSScreen) -> String {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    // MARK: Window

    private static func window(on screen: NSScreen, amount: Double) -> NSWindow {
        // The bar is a point taller than the notch. visibleFrame would be a point too tall: the app's first line.
        let notch = screen.safeAreaInsets.top
        let height = notch > 0 ? notch + 1 : NSStatusBar.system.thickness
        let w = NSWindow(contentRect: NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .black.withAlphaComponent(amount)
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        // Above the menu bar and the little windows some apps draw over it (level +2, such as an animated
        // icon), below the notch shelf (+4) and open menus.
        w.level = NSWindow.Level(Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.orderFrontRegardless()
        return w
    }
}
