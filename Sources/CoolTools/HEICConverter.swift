import AppKit
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers

/// HEIC/HEIF/WebP → PNG, written next to each original. Reachable from the Settings tab's drop zone
/// and Finder: the extension's "Convert to PNG" on images, the service of the same name on folders.
enum HEICConverter {
    static let inputTypes: [UTType] = [.heic, .heif, .webP]

    struct Result {
        var converted: [URL] = []
        var failed: [URL] = []
        /// Originals moved to the Trash, and where they are in it.
        var trashed: [(original: URL, inTrash: URL)] = []
    }

    static func chooseAndConvert() {
        let panel = NSOpenPanel()
        panel.title = "Convert to PNG"
        panel.prompt = "Convert"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = inputTypes + [.folder]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        convertAndReport(panel.urls)
    }

    /// Converts in the background, then shows the result in the HUD and reveals the PNGs in Finder.
    static func convertAndReport(_ urls: [URL]) {
        let trash = AppSettings.shared.heicTrashOriginals
        let reveal = AppSettings.shared.heicRevealInFinder
        HUD.show(symbol: "photo.on.rectangle.angled", title: "Converting…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = convert(urls, trashOriginals: trash)
            DispatchQueue.main.async {
                ConversionUndo.remember(result)
                let n = result.converted.count
                if n == 0 && result.failed.isEmpty {
                    HUD.show(symbol: "questionmark.circle", title: "No HEIC or WebP images found")
                } else if result.failed.isEmpty {
                    HUD.show(symbol: "checkmark.circle.fill", title: "Converted \(n) image\(n == 1 ? "" : "s") to PNG")
                } else {
                    HUD.show(symbol: "exclamationmark.triangle.fill", title: "\(n) converted, \(result.failed.count) failed")
                }
                if reveal, !result.converted.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(result.converted) }
            }
        }
    }

    /// Files are converted as given; folders are searched (recursively) for HEIC/HEIF/WebP files.
    static func convert(_ urls: [URL], trashOriginals: Bool) -> Result {
        var result = Result()
        for url in expand(urls) {
            if let out = convertOne(url) {
                result.converted.append(out)
                if trashOriginals {
                    var inTrash: NSURL?
                    try? FileManager.default.trashItem(at: url, resultingItemURL: &inTrash)
                    if let inTrash { result.trashed.append((url, inTrash as URL)) }
                }
            } else {
                result.failed.append(url)
            }
        }
        return result
    }

    static func isConvertible(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return inputTypes.contains { type.conforms(to: $0) }
    }

    private static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
            guard isDir.boolValue else { return isConvertible(url) ? [url] : [] }
            let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            return (items?.allObjects as? [URL] ?? []).filter(isConvertible)
        }
    }

    /// Returns the PNG's URL. The EXIF orientation is applied to the pixels (PNG viewers ignore it),
    /// the colour profile and the full resolution are kept.
    private static func convertOne(_ url: URL) -> URL? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = uniqueURL(for: url.deletingPathExtension().appendingPathExtension("png"))
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        // Keep the metadata (date, GPS, camera) but not the orientation, which is already applied.
        var meta = props
        meta[kCGImagePropertyOrientation] = 1
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        CGImageDestinationAddImage(dest, image, meta as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { try? FileManager.default.removeItem(at: out); return nil }
        return out
    }

    private static func uniqueURL(for url: URL) -> URL {
        var candidate = url
        var n = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).png")
            n += 1
        }
        return candidate
    }
}

/// ⌘Z in Finder right after a conversion. Finder's own undo doesn't know about files another app wrote,
/// so Cool Tools takes that ⌘Z: the originals leave the Trash and the PNGs go to it.
/// Anything newer that Finder can undo itself (paste, delete, rename…) gives ⌘Z back to Finder.
enum ConversionUndo {
    private static var last: (result: HEICConverter.Result, date: Date)?
    private static let lifetime: TimeInterval = 300

    static func remember(_ result: HEICConverter.Result) {
        if !result.converted.isEmpty { last = (result, Date()) }
    }

    static func forget() { last = nil }

    /// Called from the key tap for every key press; true when the ⌘Z is ours.
    static func handle(_ key: UInt16, _ mods: KeyCombo.Modifiers, isRepeat: Bool) -> Bool {
        guard let pending = last, !isRepeat, FinderCutPaste.finderIsFront() else { return false }
        let character = KeyNames.character(for: key)
        guard mods == .command, character == "z" else {
            let isReturn = key == UInt16(kVK_Return) && mods.isEmpty
            let isDelete = key == UInt16(kVK_Delete) && mods.contains(.command)
            let isEdit = mods.contains(.command) && ["v", "d", "n"].contains(character)
            if isReturn || isDelete || isEdit { last = nil }
            return false
        }
        guard Date().timeIntervalSince(pending.date) < lifetime else { last = nil; return false }
        guard !FinderCutPaste.textFieldFocused() else { return false }
        last = nil
        DispatchQueue.global(qos: .userInitiated).async { undo(pending.result) }
        return true
    }

    /// A PNG is only removed once its original is back.
    private static func undo(_ result: HEICConverter.Result) {
        let files = FileManager.default
        var failed = 0
        for item in result.trashed {
            do { try files.moveItem(at: item.inTrash, to: item.original) } catch { failed += 1 }
        }
        if failed == 0 {
            for png in result.converted where files.fileExists(atPath: png.path) {
                do { try files.trashItem(at: png, resultingItemURL: nil) } catch { failed += 1 }
            }
        }
        DispatchQueue.main.async {
            if failed == 0 {
                HUD.show(symbol: "arrow.uturn.backward", title: "Conversion undone")
            } else {
                HUD.show(symbol: "exclamationmark.triangle.fill", title: "Can't undo the conversion")
            }
        }
    }
}

/// The Finder service declared in Info.plist (NSServices → convertToPNG).
final class ServiceProvider: NSObject {
    @objc func convertToPNG(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        HEICConverter.convertAndReport(urls)
    }
}
