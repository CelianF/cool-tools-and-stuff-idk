import Cocoa
import FinderSync

// The extension's entry point is NSExtensionMain (set in Package.swift); this file only holds the class.

/// Adds "New File" and "Convert to PNG" to Finder's right-click menu. The extension is sandboxed, so
/// it can't write into the folder itself: it asks Cool Tools to, through a distributed notification
/// whose object is a small JSON request.
@objc(CoolToolsFinderSync)
final class CoolToolsFinderSync: FIFinderSync {
    private static let notification = Notification.Name("com.celianf.cooltools.finder")
    /// Used until Cool Tools has written the list chosen in its Settings.
    private static let fallback: [[String: String]] = [
        ("Text", "txt"), ("Markdown", "md"), ("Rich Text", "rtf"), ("HTML", "html"), ("JSON", "json"),
        ("CSV", "csv"), ("Python", "py"), ("Shell Script", "sh"), ("Swift", "swift"),
    ].map { ["id": $0.1, "title": "\($0.0) (.\($0.1))"] }

    /// The menu entries as last built, so a click's tag can be matched to its template.
    private var entries: [[String: String]] = []

    private static var chosenEntries: [[String: String]] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "CoolToolsAppGroup") as? String,
              let list = UserDefaults(suiteName: group)?.array(forKey: "newFileMenu") as? [[String: String]] else { return fallback }
        return list
    }

    /// Finder only asks for a menu inside the folders declared here: without this, nothing shows up.
    override init() {
        super.init()
        watchAllVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(watchAllVolumes), name: name, object: nil)
        }
    }

    @objc private func watchAllVolumes() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        FIFinderSyncController.default().directoryURLs = Set(volumes + [URL(fileURLWithPath: "/")])
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForContainer || menuKind == .contextualMenuForItems else { return nil }
        let menu = NSMenu(title: "")
        let newFile = NSMenuItem(title: "New File", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "New File")
        entries = Self.chosenEntries
        if entries.isEmpty {
            let none = NSMenuItem(title: "No file types chosen in Cool Tools", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for (i, entry) in entries.enumerated() {
            let item = NSMenuItem(title: entry["title"] ?? "File", action: #selector(createFile(_:)), keyEquivalent: "")
            item.tag = i
            item.target = self
            sub.addItem(item)
        }
        newFile.submenu = sub
        menu.addItem(newFile)

        if menuKind == .contextualMenuForItems, !imageSelection().isEmpty {
            let convert = NSMenuItem(title: "Convert to PNG", action: #selector(convertToPNG(_:)), keyEquivalent: "")
            convert.target = self
            menu.addItem(convert)
        }
        return menu
    }

    @objc private func createFile(_ sender: NSMenuItem) {
        guard entries.indices.contains(sender.tag), let id = entries[sender.tag]["id"], let dir = targetFolder() else { return }
        send(["action": "newFile", "dir": dir.path, "id": id])
    }

    @objc private func convertToPNG(_ sender: NSMenuItem) {
        send(["action": "convertPNG", "paths": imageSelection().map(\.path)])
    }

    /// The folder the menu was opened on; a right-clicked folder counts as "inside it".
    private func targetFolder() -> URL? {
        let controller = FIFinderSyncController.default()
        if let items = controller.selectedItemURLs(), items.count == 1, items[0].hasDirectoryPath { return items[0] }
        return controller.targetedURL()
    }

    private func imageSelection() -> [URL] {
        (FIFinderSyncController.default().selectedItemURLs() ?? []).filter {
            ["heic", "heif", "webp"].contains($0.pathExtension.lowercased())
        }
    }

    private func send(_ request: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: request), let json = String(data: data, encoding: .utf8) else { return }
        DistributedNotificationCenter.default().postNotificationName(Self.notification, object: json, userInfo: nil, deliverImmediately: true)
    }
}
