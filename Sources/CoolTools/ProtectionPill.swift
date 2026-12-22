import AppKit
import ApplicationServices
import Observation
import Security
import notify

/// Hides macOS 27.3's "System & App Protection Override" pill while only ignored apps use that access.
/// Verified apps are ignored unless unchecked in Settings: signed by Apple, from the App Store, or
/// notarized (and Cool Tools itself). Any other app brings the pill back, unless checked.
///
/// macOS has two indicators: the Live Activity pill, which it can hide per app, and a plain icon it
/// shows instead once every app in use is hidden. The first is a list in com.apple.universalaccess,
/// the second Control Center's list of allowed menu bar items. Both files are protected: the user
/// gives Cool Tools access to each in an Open panel. How it works was found by Disbar
/// (github.com/stuible/disbar) and NoLive (github.com/syscl/NoLive).
@Observable
final class ProtectionPill: NSObject {
    static let shared = ProtectionPill()

    enum Status: Equatable { case off, needsAccess, unsupported, hidden, shown([String]) }
    private(set) var status = Status.off

    /// An app that uses the access, or did since Cool Tools started watching.
    struct Client: Identifiable, Equatable {
        let id: String
        let name: String
        let path: String?
        let verified: Bool
        var ignored: Bool
    }
    private(set) var apps: [Client] = []

    @ObservationIgnored private let queue = DispatchQueue(label: "com.celianf.cooltools.protectionpill", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var tapToken: Int32 = NOTIFY_TOKEN_INVALID
    @ObservationIgnored private var observing: UserDefaults?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    // Only touched on `queue`.
    @ObservationIgnored private var active = false
    @ObservationIgnored private var lastClients = Set<String>()
    @ObservationIgnored private var verified: [String: (modified: Date?, ok: Bool)] = [:]
    @ObservationIgnored private var failedFlips = 0
    @ObservationIgnored private var nextFlip = Date.distantPast
    @ObservationIgnored private var restartedAgent = false

    private static let universalAccess = "com.apple.universalaccess"
    private static let hiddenKey = "APIUsageLiveActivityHiddenClients"
    private static let stateKey = "DisplayInUseState"
    private static let hiddenChanged = "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"

    // MARK: On and off

    func startIfEnabled() {
        guard AppSettings.shared.hideProtectionPill else { return }
        ProtectionPillAccess.restore()
        start()
    }

    /// From the Settings switch. Returns false if the user didn't give access to the two files.
    func enable() -> Bool {
        guard ProtectionPillAccess.request() else { return false }
        start()
        return true
    }

    private func start() {
        guard timer == nil else { check(); return }
        queue.async { self.active = true }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.check() }
        timer?.tolerance = 3
        // A new event tap and a new client in macOS's list are what bring the pill up.
        notify_register_dispatch("com.apple.coregraphics.eventTapAdded", &tapToken, .main) { [weak self] _ in self?.check() }
        observing = UserDefaults(suiteName: Self.universalAccess)
        observing?.addObserver(self, forKeyPath: Self.stateKey, options: [], context: nil)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.check() }
        }
        check()
    }

    /// Puts back everything Cool Tools changed.
    func disable() {
        timer?.invalidate()
        timer = nil
        if tapToken != NOTIFY_TOKEN_INVALID { notify_cancel(tapToken); tapToken = NOTIFY_TOKEN_INVALID }
        observing?.removeObserver(self, forKeyPath: Self.stateKey)
        observing = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        queue.async {
            self.active = false
            self.lastClients = []
            _ = self.setHidden(false, Self.hiddenByUs)
            MenuBarAllowlist.restore()
            self.publish(.off)
        }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        // macOS refreshes the timestamps in this value every few seconds: only a new app matters.
        queue.async {
            if Set(Self.clients().keys) != self.lastClients { self.pass() }
        }
    }

    private func check() { queue.async { self.pass() } }

    private func publish(_ new: Status) {
        DispatchQueue.main.async { if self.status != new { self.status = new } }
    }

    // MARK: The list in Settings

    /// Several copies of an app can share an identifier: all of them count.
    private struct Found {
        var name: String
        var paths: Set<String> = []
    }

    /// What the user checked or unchecked, by app identifier. A checked app that isn't verified is
    /// only ignored at the same place on disk: another app could claim its identifier.
    private static var choices: [String: [String: String]] {
        get { UserDefaults.standard.dictionary(forKey: "protectionPillChoices") as? [String: [String: String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "protectionPillChoices") }
    }

    /// Apps seen so far (name and path), so the list doesn't empty itself when they quit.
    private static var seen: [String: [String: String]] {
        get { UserDefaults.standard.dictionary(forKey: "protectionPillSeen") as? [String: [String: String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "protectionPillSeen") }
    }

    func setIgnored(_ ignored: Bool, _ app: Client) {
        if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i].ignored = ignored }
        queue.async {
            Self.choices[app.id] = ["ignored": ignored ? "yes" : "no", "path": app.path ?? ""]
            self.pass()
        }
    }

    private func listed(_ clients: [String: Found]) -> [Client] {
        let before = Self.seen
        var seen = before.filter { FileManager.default.fileExists(atPath: $0.value["path"] ?? "") }
        for (id, found) in clients { seen[id] = ["name": found.name, "path": found.paths.sorted().first ?? ""] }
        if seen != before { Self.seen = seen }
        let choices = Self.choices
        return seen.map { id, info in
            let paths = clients[id]?.paths ?? [info["path"] ?? ""]
            let verified = paths.allSatisfy { isVerified(id, path: $0.isEmpty ? nil : $0) }
            var ignored = verified
            if let choice = choices[id] {
                ignored = choice["ignored"] == "yes" && (verified || paths == [choice["path"] ?? ""])
            }
            let path = info["path"].flatMap { $0.isEmpty ? nil : $0 }
            return Client(id: id, name: info["name"] ?? id, path: path, verified: verified, ignored: ignored)
        }
        .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    // MARK: One pass

    private func pass() {
        guard active else { return }
        let clients = Self.clients()
        lastClients = Set(clients.keys)
        let list = listed(clients)
        DispatchQueue.main.async { if self.apps != list { self.apps = list } }
        let ignored = list.filter(\.ignored).map(\.id)
        let others = list.filter { !$0.ignored }.map(\.id)
        // Only what Cool Tools hid, or the user unchecked here, is shown again: a switch turned off
        // in System Settings stays off.
        let ours = Set(Self.hiddenByUs).union(Self.choices.keys)
        let saved = setHidden(true, ignored) && setHidden(false, others.filter(ours.contains))
        guard saved else { publish(.needsAccess); return }
        switch MenuBarAllowlist.hide() {
        case .noAccess: publish(.needsAccess); return
        case .unknownFormat: publish(.unsupported); return
        case .done: break
        }
        let visible = list.filter { !$0.ignored && clients[$0.id] != nil }.map(\.name)
        publish(visible.isEmpty ? .hidden : .shown(visible))
        removeIconIfVisible()
    }

    /// The apps macOS lists as using the access, plus owners of an active event tap: macOS can take
    /// ten seconds to list those.
    private static func clients() -> [String: Found] {
        var found: [String: Found] = [:]
        CFPreferencesAppSynchronize(universalAccess as CFString)
        if let data = CFPreferencesCopyAppValue(stateKey as CFString, universalAccess as CFString) as? Data,
           let state = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            for entry in state["clients"] as? [[String: Any]] ?? [] {
                guard let client = entry["client"] as? [String: Any], var id = client["identityKey"] as? String else { continue }
                for prefix in ["bundle:", "path:"] where id.hasPrefix(prefix) { id = String(id.dropFirst(prefix.count)) }
                found[id, default: Found(name: client["displayName"] as? String ?? id)].paths.insert(client["bundlePath"] as? String ?? "")
            }
        }
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: 128)
        var count: UInt32 = 0
        if CGGetEventTapList(UInt32(taps.count), &taps, &count) == .success {
            for tap in taps.prefix(Int(count)) where tap.enabled && tap.options == .defaultTap {
                guard let app = NSRunningApplication(processIdentifier: tap.tappingProcess), let id = app.bundleIdentifier,
                      !id.hasPrefix("com.apple."), found[id] == nil else { continue }
                found[id] = Found(name: app.localizedName ?? id, paths: [app.bundleURL?.path ?? ""])
            }
        }
        return found
    }

    // MARK: Verified apps

    private static let requirement: SecRequirement? = {
        let text = """
        anchor apple \
        or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists) \
        or (anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and notarized)
        """
        var requirement: SecRequirement?
        SecRequirementCreateWithString(text as CFString, [], &requirement)
        return requirement
    }()

    /// Anything that can't be checked counts as not verified, so the pill shows.
    private func isVerified(_ id: String, path: String?) -> Bool {
        let own = Bundle.main.bundlePath
        guard let path = path ?? (id.hasPrefix("/") ? id : NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL?.path)
        else { return false }
        if path == own { return true }
        let executable = Bundle(path: path)?.executablePath ?? path
        let modified = (try? FileManager.default.attributesOfItem(atPath: executable))?[.modificationDate] as? Date
        if let known = verified[path], known.modified == modified { return known.ok }
        var code: SecStaticCode?
        guard let requirement = Self.requirement,
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let ok = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
        verified[path] = (modified, ok)
        return ok
    }

    // MARK: The pill

    private static var hiddenByUs: [String] {
        get { UserDefaults.standard.stringArray(forKey: "protectionPillHidden") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "protectionPillHidden") }
    }

    /// The saved list, read by a separate process: after a refused write, this one's own preferences
    /// cache keeps showing the value that wasn't saved. Nil when it can't be read (never write then).
    private static func savedHidden() -> [String]? {
        let text = Shell.output("/usr/bin/defaults", ["export", universalAccess, "-"])
        guard let domain = (try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)) as? [String: Any] else { return nil }
        guard let value = domain[hiddenKey] else { return [] }
        return value as? [String]
    }

    /// True when the list on disk ends up as asked.
    private func setHidden(_ hidden: Bool, _ ids: [String]) -> Bool {
        guard !ids.isEmpty else { return true }
        guard let before = Self.savedHidden() else { return false }
        let pending = ids.filter { before.contains($0) != hidden }
        if !pending.isEmpty {
            let list = hidden ? before + pending : before.filter { !pending.contains($0) }
            Shell.run("/usr/bin/defaults", ["write", Self.universalAccess, Self.hiddenKey, "-array"] + list)
            guard let after = Self.savedHidden(), pending.allSatisfy({ after.contains($0) == hidden }) else { return false }
            notify_post(Self.hiddenChanged)
        }
        if hidden {
            Self.hiddenByUs = Array(Set(Self.hiddenByUs).union(pending)).sorted()
        } else {
            Self.hiddenByUs = Self.hiddenByUs.filter { !ids.contains($0) }
        }
        return true
    }

    // MARK: The icon macOS shows instead

    /// MenuBarAgent drops the icon when it sees it go from allowed to not allowed while running. If
    /// that goes unnoticed twice, it's restarted once; later tries are spaced out.
    private func removeIconIfVisible() {
        guard Date() >= nextFlip, Self.iconIsVisible() else { return }
        MenuBarAllowlist.setAllowed(true)
        Thread.sleep(forTimeInterval: 1.5)
        MenuBarAllowlist.setAllowed(false)
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.3)
            if !Self.iconIsVisible() { failedFlips = 0; return }
        }
        failedFlips += 1
        if failedFlips >= 2, !restartedAgent {
            restartedAgent = true
            Shell.run("/usr/bin/killall", ["MenuBarAgent"])
        } else if failedFlips > 2 {
            nextFlip = Date().addingTimeInterval(min(120 * pow(2, Double(failedFlips - 3)), 1800))
        }
    }

    private static func iconIsVisible() -> Bool {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarAllowlist.agent).first else { return false }
        let app = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let bar = attribute(app, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let items = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        return items.contains { item in
            guard let p = attribute(item, kAXPositionAttribute), let s = attribute(item, kAXSizeAttribute),
                  CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return false }
            var origin = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(p as! AXValue, .cgPoint, &origin)
            AXValueGetValue(s as! AXValue, .cgSize, &size)
            guard size.width > 4, size.height > 4 else { return false }
            // The item can still be listed once it's gone from the bar: ask what is drawn there.
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(origin.x + size.width / 2), Float(origin.y + size.height / 2), &hit) == .success,
                  let hit else { return false }
            var pid: pid_t = 0
            return AXUIElementGetPid(hit, &pid) == .success && pid == agent.processIdentifier
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }
}

/// Control Center's "Allow in the Menu Bar" entry for the agent that owns the icon, and the agent's
/// own visibility preference. The original values are saved before the first change.
private enum MenuBarAllowlist {
    enum Outcome { case done, noAccess, unknownFormat }

    static let agent = "com.apple.accessibility.AXVisualSupportAgent"
    private static let visibleKey = "NSStatusItem VisibleCC Item-0"
    private static let trackedKey = "trackedApplications"
    private static let backupKey = "protectionPillBackup"
    private static let hosts = [("current", kCFPreferencesCurrentHost), ("any", kCFPreferencesAnyHost)]
    private static var domain: String {
        ProtectionPillAccess.controlCenter.appendingPathComponent("group.com.apple.controlcenter").path
    }

    static func hide() -> Outcome {
        guard let entries = read() else {
            return ProtectionPillAccess.canReadControlCenter ? .unknownFormat : .noAccess
        }
        let index = index(in: entries)
        if UserDefaults.standard.dictionary(forKey: backupKey) == nil {
            var backup: [String: Any] = ["entry": index.map { [entries[$0], entries[$0 + 1]] } ?? []]
            for (name, host) in hosts {
                if let value = CFPreferencesCopyValue(visibleKey as CFString, agent as CFString, kCFPreferencesCurrentUser, host) as? Bool { backup[name] = value }
            }
            UserDefaults.standard.set(backup, forKey: backupKey)
        }
        for (_, host) in hosts where CFPreferencesCopyValue(visibleKey as CFString, agent as CFString, kCFPreferencesCurrentUser, host) as? Bool != false {
            write(false as CFBoolean, visibleKey, agent, host)
        }
        if let index, (entries[index + 1] as? [String: Any])?["isAllowed"] as? Bool == false { return .done }
        return setAllowed(false) ? .done : .noAccess
    }

    @discardableResult
    static func setAllowed(_ allowed: Bool) -> Bool {
        guard var entries = read() else { return false }
        if let index = index(in: entries) {
            guard var value = entries[index + 1] as? [String: Any] else { return false }
            value["isAllowed"] = allowed
            entries[index + 1] = value
        } else {
            let key: [String: Any] = ["bundle": ["_0": agent]]
            entries.insert(contentsOf: [key, ["isAllowed": allowed, "location": key, "menuItemLocations": [key]] as [String: Any]], at: 0)
        }
        return save(entries)
    }

    static func restore() {
        guard let backup = UserDefaults.standard.dictionary(forKey: backupKey), var entries = read() else { return }
        let original = backup["entry"] as? [Any] ?? []
        if let index = index(in: entries) { entries.removeSubrange(index..<(index + 2)) }
        entries.insert(contentsOf: original, at: 0)
        guard save(entries) else { return }
        for (name, host) in hosts { write((backup[name] as? Bool).map { $0 as CFBoolean }, visibleKey, agent, host) }
        UserDefaults.standard.removeObject(forKey: backupKey)
    }

    /// A flat list of key, value, key, value. Nil when unreadable or in a format this doesn't know.
    private static func read() -> [Any]? {
        guard ProtectionPillAccess.canReadControlCenter else { return nil }
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let value = CFPreferencesCopyValue(trackedKey as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            // No list yet is fine, but only if the rest of the file could be read.
            let keys = CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
            return keys?.isEmpty == false ? [] : nil
        }
        guard let data = value as? Data,
              let entries = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any],
              entries.count.isMultiple(of: 2) else { return nil }
        return entries
    }

    private static func index(in entries: [Any]) -> Int? {
        stride(from: 0, to: entries.count, by: 2).first {
            ((entries[$0] as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String == agent
        }
    }

    private static func save(_ entries: [Any]) -> Bool {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0) else { return false }
        return write(data as CFData, trackedKey, domain, kCFPreferencesAnyHost)
    }

    @discardableResult
    private static func write(_ value: CFPropertyList?, _ key: String, _ domain: String, _ host: CFString) -> Bool {
        CFPreferencesSetValue(key as CFString, value, domain as CFString, kCFPreferencesCurrentUser, host)
        return CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, host)
    }
}

/// Access to the two protected files, given by the user in an Open panel rather than with Full Disk Access.
enum ProtectionPillAccess {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let controlCenter = home.appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
    private static let universalAccess = home.appendingPathComponent("Library/Preferences/com.apple.universalaccess.plist")

    /// Really reads the file: `isReadableFile` only looks at its permissions and says yes even when
    /// macOS's privacy protection refuses the read.
    static var canReadControlCenter: Bool {
        guard let file = try? FileHandle(forReadingFrom: controlCenter.appendingPathComponent("group.com.apple.controlcenter.plist")) else { return false }
        defer { try? file.close() }
        return ((try? file.read(upToCount: 8)) ?? nil)?.isEmpty == false
    }

    private static var canWriteUniversalAccess: Bool {
        let probe = ["com.apple.universalaccess", "CoolToolsAccessCheck"]
        guard Shell.run("/usr/bin/defaults", ["write"] + probe + ["-bool", "true"]) == 0 else { return false }
        Shell.run("/usr/bin/defaults", ["delete"] + probe)
        return true
    }

    static func request() -> Bool {
        restore()
        if !canWriteUniversalAccess {
            guard ask(universalAccess, folder: false, "Select “com.apple.universalaccess.plist”, then click Allow. macOS keeps the list of apps whose pill is hidden there.") else { return false }
        }
        if !canReadControlCenter {
            guard ask(controlCenter, folder: true, "Click Allow to choose this “Preferences” folder. macOS keeps the list of allowed menu bar icons there.") else { return false }
        }
        return true
    }

    private static func ask(_ target: URL, folder: Bool, _ message: String) -> Bool {
        let only = OnlyTarget(path: target.standardizedFileURL.path)
        let panel = NSOpenPanel()
        panel.delegate = only
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.showsHiddenFiles = true
        panel.prompt = "Allow"
        panel.message = message
        panel.directoryURL = target
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, url.standardizedFileURL.path == only.path else { return false }
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey(target))
        }
        _ = url.startAccessingSecurityScopedResource()
        return true
    }

    /// Reapplies the access given earlier.
    static func restore() {
        for target in [universalAccess, controlCenter] {
            guard let data = UserDefaults.standard.data(forKey: bookmarkKey(target)) else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) else { continue }
            _ = url.startAccessingSecurityScopedResource()
        }
    }

    private static func bookmarkKey(_ url: URL) -> String { "protectionPillAccess." + url.lastPathComponent }

    /// Only the file asked for can be picked.
    private final class OnlyTarget: NSObject, NSOpenSavePanelDelegate {
        let path: String
        init(path: String) { self.path = path }
        func panel(_ sender: Any, shouldEnable url: URL) -> Bool { url.standardizedFileURL.path == path }
    }
}
