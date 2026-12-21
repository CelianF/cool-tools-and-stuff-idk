import AppKit
import SwiftUI

@main
struct CoolToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Bindable private var settings = AppSettings.shared
    private var caffeine = Caffeine.shared
    private var thermal = Thermal.shared
    private var stats = SystemStats.shared

    /// What the menu bar shows after the face, e.g. "52°  CPU 12%  RAM 61%".
    private var menuBarText: String? {
        var parts: [String] = []
        if settings.thermalInMenuBar { parts.append(thermal.format(thermal.cpuTemperature)) }
        if settings.menuBarCPU { parts.append("CPU \(Int((stats.cpu * 100).rounded()))%") }
        if settings.menuBarMemory { parts.append("RAM \(Int((stats.memoryFraction * 100).rounded()))%") }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
    }

    var body: some Scene {
        MenuBarExtra(isInserted: $settings.showMenuBarIcon) {
            MenuContent()
        } label: {
            Image(nsImage: MenuBarIcon.image(awake: caffeine.isActive,
                                             text: menuBarText,
                                             hot: thermal.isThrottling))
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
        EmojiStore.shared.load()
        if AppSettings.shared.emojiPickerEnabled { GlobeKey.claim() }
        DoNotDisturb.ensureHotkey()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard AppSettings.shared.emojiPickerEnabled,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            TextFocus.wakeAccessibility(of: app)
        }
        if let front = NSWorkspace.shared.frontmostApplication { TextFocus.wakeAccessibility(of: front) }
        _ = Caffeine.shared
        Thermal.shared.start()
        ScreenCorners.update()
        _ = AudioOutputs.shared
        VolumeMixer.shared.start()
        Shelf.shared.update()
        FinderNewFile.listen()
        FinderExtension.enableIfNeeded()
        NSApp.servicesProvider = ServiceProvider()
        NSUpdateDynamicServices()
        // Right after the app is replaced (a rebuild, an update), macOS can report "not trusted" for a
        // moment even though the permission is there. Start quietly (the tap retries until trusted)
        // and only ask, and open Settings, if it's still missing a few seconds later.
        KeyEngine.shared.start(prompt: false)
        if !UserDefaults.standard.bool(forKey: "launchedBefore") {
            UserDefaults.standard.set(true, forKey: "launchedBefore")
            SettingsWindow.show()
        }
        if !AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard !AXIsProcessTrusted() else { return }
                KeyEngine.shared.start(prompt: true)
                SettingsWindow.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        Caffeine.shared.shutdown()
        VolumeMixer.shared.shutdown()
        GlobeKey.release()
    }
}

private struct MenuContent: View {
    @Bindable private var caffeine = Caffeine.shared
    private let thermal = Thermal.shared
    private let stats = SystemStats.shared
    private let outputs = AudioOutputs.shared

    private var memoryTitle: String {
        "Memory \(SystemStats.bytes(stats.memoryUsed)) of \(SystemStats.bytes(stats.memoryTotal)) · Pressure \(SystemStats.percent(stats.memoryPressure))"
    }

    // Every row is a button (plain text rows made the highlight skip around): each opens the
    // matching Activity Monitor tab, Storage settings or the Monitor tab.
    var body: some View {
        Toggle("Caffeinate", isOn: $caffeine.manual)
        if caffeine.isActive { Text(caffeine.manual ? "Awake (manual)" : "Awake (Caps Lock)") }
        Divider()
        Button("Temperature \(thermal.format(thermal.cpuTemperature)) · Thermal pressure \(thermal.pressureTitle)") {
            DispatchQueue.main.async { SettingsWindow.show(tab: .monitor) }
        }
        Button("CPU \(SystemStats.percent(stats.cpu)) · GPU \(SystemStats.percent(stats.gpu))") { ActivityMonitor.open(.cpu) }
        // Swapping means memory is short: the memory rows get an orange dot (menus ignore text colour).
        Button { ActivityMonitor.open(.memory) } label: {
            if stats.swapUsed > 0 {
                Label { Text(memoryTitle) } icon: { Image(nsImage: MenuDot.orange) }
            } else {
                Text(memoryTitle)
            }
        }
        if stats.swapUsed > 0 {
            Button { ActivityMonitor.open(.memory) } label: {
                Label { Text("Swap \(SystemStats.bytes(stats.swapUsed))") } icon: { Image(nsImage: MenuDot.orange) }
            }
        }
        Button("Network ↓ \(SystemStats.rate(stats.networkDown)) ↑ \(SystemStats.rate(stats.networkUp))") { ActivityMonitor.open(.network) }
        if let free = stats.diskFree {
            Button("Disk \(SystemStats.diskBytes(free)) free") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
            }
        }
        if let limit = thermal.speedLimit {
            Button("CPU speed limit \(limit) % · \(thermal.availableCPUs ?? 0) CPUs") { DispatchQueue.main.async { SettingsWindow.show(tab: .monitor) } }
        }
        Divider()
        Picker(selection: Binding(get: { outputs.defaultID }, set: { id in
            if let d = outputs.devices.first(where: { $0.id == id }) { outputs.select(d) }
        })) {
            ForEach(outputs.devices) { Text($0.name).tag($0.id) }
        } label: {
            Text("Output: \(outputs.current?.name ?? "—")")
        }
        Button("Volume Mixer…") { DispatchQueue.main.async { MixerPanel.show() } }
        Divider()
        Button("Settings…") { DispatchQueue.main.async { SettingsWindow.show(tab: nil) } }.keyboardShortcut(",")
        Button("Quit Cool Tools") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum SettingsTab: Hashable { case general, shortcuts, emoji, caffeine, monitor, corners, finder, audio, shelf }

@Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var tab: SettingsTab = .general
}

/// Opens Activity Monitor on a given tab (its own "SelectedTab" preference, read at launch).
enum ActivityMonitor {
    enum Pane: Int { case cpu = 0, memory = 1, energy = 2, disk = 3, network = 4 }

    static func open(_ pane: Pane) {
        let id = "com.apple.ActivityMonitor"
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            CFPreferencesSetAppValue("SelectedTab" as CFString, pane.rawValue as CFNumber, id as CFString)
            CFPreferencesAppSynchronize(id as CFString)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

enum SettingsWindow {
    private static var window: NSWindow?

    static func show(tab: SettingsTab? = nil) {
        if let tab { SettingsNavigation.shared.tab = tab }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Cool Tools"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        // A menu bar app is never frontmost by itself: force it, or the window opens behind everything.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

/// `CoolTools --selftest` prints what the non-UI pieces see on this Mac, then quits.
enum SelfTest {
    static func run() {
        let store = EmojiStore.shared
        store.loadNow()
        print("emoji renderable:", store.all.count)
        for q in ["standing", "debout", "coeur", "heart", "chat", "pouce", "thumbs up", "drapeau france", "🎉", "visage rieur"] {
            print(q, "->", store.search(q).prefix(8).map(\.char).joined())
        }
        for (emoji, words) in AppSettings.shared.customWords {
            for word in words { print("custom \(emoji) \(word) ->", store.search(word).prefix(8).map(\.char).joined()) }
        }
        print("lid rule installed:", Caffeine.shared.lidRuleInstalled)
        print("lid closed:", Caffeine.isLidClosed, "display asleep:", CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        print("accessibility:", AXIsProcessTrusted())
        let thermal = Thermal.shared
        thermal.start()
        Thread.sleep(forTimeInterval: 1)
        thermal.start()
        let st = SystemStats.shared
        print("cpu:", SystemStats.percent(st.cpu), "gpu:", SystemStats.percent(st.gpu),
              "memory:", SystemStats.bytes(st.memoryUsed), "/", SystemStats.bytes(st.memoryTotal), "pressure:", SystemStats.percent(st.memoryPressure),
              "swap:", SystemStats.bytes(st.swapUsed), "net:", SystemStats.rate(st.networkDown), SystemStats.rate(st.networkUp),
              "disk free:", st.diskFree.map { SystemStats.bytes(UInt64($0)) } ?? "—")
        print("key x:", KeyNames.character(for: 7) ?? "?", "keycode for c:", KeyNames.keyCode(for: "c") ?? 999)
        print("outputs:", AudioOutputs.shared.devices.map(\.name), "current:", AudioOutputs.shared.current?.name ?? "—")
        VolumeMixer.shared.start()
        print("audio apps:", VolumeMixer.shared.apps.map { "\($0.name)\($0.playing ? " ▶︎" : "")" })
        print("finder extension:", FinderExtension.isEnabled, "group:", AppGroup.id ?? "none",
              "menu entries:", (AppGroup.defaults?.array(forKey: "newFileMenu") as? [[String: String]])?.compactMap { $0["id"] } ?? [])
        print("cpu temperature:", thermal.format(thermal.cpuTemperature), "pressure:", thermal.pressureTitle, "sensors:", thermal.sensors.count)
        if CommandLine.arguments.count > 2 {
            let urls = CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }
            let r = HEICConverter.convert(Array(urls), trashOriginals: false)
            print("heic converted:", r.converted.map(\.lastPathComponent), "failed:", r.failed.map(\.lastPathComponent))
        }
        exit(0)
    }
}

/// While the picker is on, macOS' own 🌐 action is set to "Do Nothing" so the two don't both open.
/// The user's previous choice is remembered and put back when the picker is turned off or the app quits.
enum GlobeKey {
    private static let domain = "com.apple.HIToolbox" as CFString
    private static let key = "AppleFnUsageType" as CFString
    private static let savedKey = "savedGlobeUsage"

    /// 0 = Do Nothing, 1 = Change Input Source, 2 = Show Emoji & Symbols, 3 = Start Dictation.
    static var current: Int {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(key, domain) as? Int) ?? 1
    }

    static func claim() {
        let value = current
        guard value != 0 else { return }
        UserDefaults.standard.set(value, forKey: savedKey)
        write(0)
    }

    static func release() {
        guard let saved = UserDefaults.standard.object(forKey: savedKey) as? Int else { return }
        UserDefaults.standard.removeObject(forKey: savedKey)
        write(saved)
    }

    private static func write(_ value: Int) {
        CFPreferencesSetAppValue(key, value as CFNumber, domain)
        CFPreferencesAppSynchronize(domain)
        Shell.run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
    }
}


/// The menu bar glyph: two offset rounded squares. The back one is an outline, and fills in while
/// caffeine keeps the Mac awake. Optional `text` (CPU, RAM) is drawn after it; orange under thermal pressure.
enum MenuBarIcon {
    static func image(awake: Bool, text: String? = nil, hot: Bool = false) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: hot ? NSColor.systemOrange : NSColor.black,
        ]
        let label = text.map { NSAttributedString(string: $0, attributes: attributes) }
        let textWidth = label.map { ceil($0.size().width) + 4 } ?? 0
        let image = NSImage(size: NSSize(width: 18 + textWidth, height: 18), flipped: false) { _ in
            (hot ? NSColor.systemOrange : NSColor.black).set()
            let back = NSBezierPath(roundedRect: NSRect(x: 6.5, y: 6.5, width: 9.5, height: 9.5), xRadius: 3.2, yRadius: 3.2)
            if awake { back.fill() } else { back.lineWidth = 1.5; back.stroke() }
            NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 9.5, height: 9.5), xRadius: 3.2, yRadius: 3.2).fill()
        if let label {
                let h = label.size().height
                label.draw(at: NSPoint(x: 22, y: (18 - h) / 2))
            }
            return true
        }
        // A template follows the menu bar's light/dark tint; the orange warning has to keep its colour.
        image.isTemplate = !hot
        return image
    }
}

/// A coloured dot for menu items: non-template images keep their colour in menus.
enum MenuDot {
    static let orange: NSImage = {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }()
}
