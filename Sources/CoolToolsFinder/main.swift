import Cocoa
import FinderSync

// The extension's entry point is NSExtensionMain (set in Package.swift); this file only holds the class.

/// Adds "New File" and "Convert to PNG" to Finder's right-click menu. The extension is sandboxed, so
/// it can't write into the folder itself: it asks Cool Tools to, through a distributed notification
/// whose object is a small JSON request.
@objc(CoolToolsFinderSync)
final class CoolToolsFinderSync: FIFinderSync {
    private static let notification = Notification.Name("com.celianf.cooltools.finder")
    private static let templates: [(name: String, ext: String)] = [
        ("Text", "txt"), ("Markdown", "md"), ("Rich Text", "rtf"), ("HTML", "html"), ("JSON", "json"),
        ("CSV", "csv"), ("Python", "py"), ("Shell Script", "sh"), ("Swift", "swift"),
    ]

    override init() {
        super.init()
        var dirs: Set<URL> = [URL(fileURLWithPath: "/")]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        dirs.formUnion(volumes)
        FIFinderSyncController.default().directoryURLs = dirs
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForContainer || menuKind == .contextualMenuForItems else { return nil }
        let menu = NSMenu(title: "")
        let newFile = NSMenuItem(title: "New File", action: nil, keyEquivalent: "")
        newFile.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
        let sub = NSMenu(title: "New File")
        for (i, template) in Self.templates.enumerated() {
            let item = NSMenuItem(title: "\(template.name) (.\(template.ext))", action: #selector(createFile(_:)), keyEquivalent: "")
            item.tag = i
            item.target = self
            sub.addItem(item)
        }
        newFile.submenu = sub
        menu.addItem(newFile)

        if menuKind == .contextualMenuForItems, !heicSelection().isEmpty {
            let convert = NSMenuItem(title: "Convert to PNG", action: #selector(convertToPNG(_:)), keyEquivalent: "")
            convert.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
            convert.target = self
            menu.addItem(convert)
        }
        return menu
    }

    @objc private func createFile(_ sender: NSMenuItem) {
        guard Self.templates.indices.contains(sender.tag), let dir = targetFolder() else { return }
        send(["action": "newFile", "dir": dir.path, "ext": Self.templates[sender.tag].ext])
    }

    @objc private func convertToPNG(_ sender: NSMenuItem) {
        send(["action": "convertPNG", "paths": heicSelection().map(\.path)])
    }

    /// The folder the menu was opened on; a right-clicked folder counts as "inside it".
    private func targetFolder() -> URL? {
        let controller = FIFinderSyncController.default()
        if let items = controller.selectedItemURLs(), items.count == 1, items[0].hasDirectoryPath { return items[0] }
        return controller.targetedURL()
    }

    private func heicSelection() -> [URL] {
        (FIFinderSyncController.default().selectedItemURLs() ?? []).filter {
            ["heic", "heif"].contains($0.pathExtension.lowercased())
        }
    }

    private func send(_ request: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: request), let json = String(data: data, encoding: .utf8) else { return }
        DistributedNotificationCenter.default().postNotificationName(Self.notification, object: json, userInfo: nil, deliverImmediately: true)
    }
}
