import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// ⌘X / ⌘V for files in Finder. ⌘X copies the selection (⌘C) and remembers it as a cut; the next ⌘V
/// in Finder becomes ⌥⌘V, Finder's own "Move Item Here". Any other copy in between cancels the cut.
/// Text fields (renaming, the search field) keep their normal ⌘X.
enum FinderCutPaste {
    private static var cutChangeCount: Int?

    /// Called from the key tap for every key press. Returns nil when it's not ours.
    static func handle(_ key: UInt16, _ mods: KeyCombo.Modifiers, down: Bool, isRepeat: Bool) -> Bool? {
        guard down, !isRepeat, mods == .command, AppSettings.shared.finderCutPaste,
              KeyNames.character(for: key) == "x", finderIsFront(), !textFieldFocused() else { return nil }
        guard let c = KeyNames.keyCode(for: "c") else { return nil }
        post(c, flags: .maskCommand)
        // Finder writes the pasteboard asynchronously: note its change count once it has.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            cutChangeCount = NSPasteboard.general.changeCount
            let n = NSPasteboard.general.pasteboardItems?.count ?? 0
            HUD.show(symbol: "scissors", title: n > 1 ? "Cut \(n) items" : "Cut")
        }
        return true
    }

    static func isMovePaste(_ event: CGEvent) -> Bool {
        guard let count = cutChangeCount, AppSettings.shared.finderCutPaste,
              KeyCombo.Modifiers(event.flags) == .command,
              KeyNames.character(for: UInt16(event.getIntegerValueField(.keyboardEventKeycode))) == "v",
              finderIsFront(), !textFieldFocused() else { return false }
        cutChangeCount = nil
        return count == NSPasteboard.general.changeCount
    }

    private static func finderIsFront() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    private static func textFieldFocused() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element as! AXUIElement, kAXRoleAttribute as CFString, &role)
        return [kAXTextFieldRole, kAXTextAreaRole, "AXSearchField", kAXComboBoxRole].contains(role as? String ?? "")
    }

    private static func post(_ key: UInt16, flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: KeyEngine.syntheticMarker)
            e.post(tap: .cghidEventTap)
        }
    }
}

/// "New File" from Finder's right-click menu. The Finder extension (sandboxed, so it can't write the
/// file itself) posts a distributed notification; Cool Tools creates the file, selects it and starts
/// renaming it.
enum FinderNewFile {
    static let notification = Notification.Name("com.celianf.cooltools.finder")

    struct Template {
        let name: String
        let ext: String
        let contents: String
    }

    static let templates: [Template] = [
        Template(name: "Text", ext: "txt", contents: ""),
        Template(name: "Markdown", ext: "md", contents: ""),
        Template(name: "Rich Text", ext: "rtf", contents: "{\\rtf1\\ansi\\deff0 {\\fonttbl {\\f0 Helvetica;}}\\f0\\fs24 }"),
        Template(name: "HTML", ext: "html", contents: "<!DOCTYPE html>\n<html>\n<head>\n  <meta charset=\"utf-8\">\n  <title></title>\n</head>\n<body>\n\n</body>\n</html>\n"),
        Template(name: "JSON", ext: "json", contents: "{}\n"),
        Template(name: "CSV", ext: "csv", contents: ""),
        Template(name: "Python", ext: "py", contents: ""),
        Template(name: "Shell Script", ext: "sh", contents: "#!/bin/zsh\n"),
        Template(name: "Swift", ext: "swift", contents: ""),
    ]

    static func listen() {
        DistributedNotificationCenter.default().addObserver(forName: notification, object: nil, queue: .main) { note in
            // Sandboxed senders can't attach userInfo: the request is JSON in the object string.
            guard let json = note.object as? String, let data = json.data(using: .utf8),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let action = request["action"] as? String else { return }
            switch action {
            case "newFile":
                guard let dir = request["dir"] as? String, let ext = request["ext"] as? String else { return }
                create(in: URL(fileURLWithPath: dir), ext: ext)
            case "convertPNG":
                let paths = request["paths"] as? [String] ?? []
                HEICConverter.convertAndReport(paths.map { URL(fileURLWithPath: $0) })
            default: break
            }
        }
    }

    static func create(in dir: URL, ext: String) {
        let template = templates.first { $0.ext == ext } ?? Template(name: "File", ext: ext, contents: "")
        var url = dir.appendingPathComponent("untitled.\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("untitled \(n).\(ext)")
            n += 1
        }
        do {
            try template.contents.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            HUD.show(symbol: "exclamationmark.triangle.fill", title: "Can't create a file here")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        // ↩ on a selected item starts renaming it in Finder.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: down)
                e?.setIntegerValueField(.eventSourceUserData, value: KeyEngine.syntheticMarker)
                e?.post(tap: .cghidEventTap)
            }
        }
    }
}

/// The Finder extension inside Contents/PlugIns, managed with `pluginkit`.
enum FinderExtension {
    static let id = "com.celianf.cooltools.finder"
    private static let pluginkit = "/usr/bin/pluginkit"

    /// "+" enabled, "-" turned off by the user, " " never chosen.
    private static var election: Character? {
        Shell.output(pluginkit, ["-m", "-i", id]).first
    }

    static var isEnabled: Bool { election == "+" }

    static func enable() {
        register()
        Shell.run(pluginkit, ["-e", "use", "-i", id])
    }

    /// Turns it on once, unless the user switched it off in System Settings.
    static func enableIfNeeded() {
        DispatchQueue.global(qos: .utility).async {
            register()
            if election != "-" && election != "+" { Shell.run(pluginkit, ["-e", "use", "-i", id]) }
        }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences")!)
    }

    private static func register() {
        let appex = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/CoolToolsFinder.appex")
        if FileManager.default.fileExists(atPath: appex.path) { Shell.run(pluginkit, ["-a", appex.path]) }
    }
}
