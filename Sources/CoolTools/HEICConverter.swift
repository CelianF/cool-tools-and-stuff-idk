import AppKit
import ImageIO
import UniformTypeIdentifiers

/// HEIC/HEIF → PNG, written next to each original. Reachable from the menu bar, the Settings tab's
/// drop zone and Finder (right-click → Quick Actions / Services → "Convert to PNG").
enum HEICConverter {
    static let inputTypes: [UTType] = [.heic, .heif]

    struct Result {
        var converted: [URL] = []
        var failed: [URL] = []
    }

    static func chooseAndConvert() {
        let panel = NSOpenPanel()
        panel.title = "Convert HEIC to PNG"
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
                let n = result.converted.count
                if n == 0 && result.failed.isEmpty {
                    HUD.show(symbol: "questionmark.circle", title: "No HEIC images found")
                } else if result.failed.isEmpty {
                    HUD.show(symbol: "checkmark.circle.fill", title: "Converted \(n) image\(n == 1 ? "" : "s") to PNG")
                } else {
                    HUD.show(symbol: "exclamationmark.triangle.fill", title: "\(n) converted, \(result.failed.count) failed")
                }
                if reveal, !result.converted.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(result.converted) }
            }
        }
    }

    /// Files are converted as given; folders are searched (recursively) for HEIC/HEIF files.
    static func convert(_ urls: [URL], trashOriginals: Bool) -> Result {
        var result = Result()
        for url in expand(urls) {
            if let out = convertOne(url) {
                result.converted.append(out)
                if trashOriginals { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            } else {
                result.failed.append(url)
            }
        }
        return result
    }

    static func isHEIC(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return inputTypes.contains { type.conforms(to: $0) }
    }

    private static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
            guard isDir.boolValue else { return isHEIC(url) ? [url] : [] }
            let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            return (items?.allObjects as? [URL] ?? []).filter(isHEIC)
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

/// The Finder service declared in Info.plist (NSServices → convertToPNG).
final class ServiceProvider: NSObject {
    @objc func convertToPNG(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        HEICConverter.convertAndReport(urls)
    }
}
