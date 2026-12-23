# Changelog

## 1.4.0 — 2026-12-23

### New

- **Softer menu bar in full screen** (Settings → General, off by default). When the menu bar stays visible over a full-screen app, its text and icons are dimmed by the amount you choose.
- **The mixer opens from macOS 27.3's Now Playing bubble** (Settings → Audio, off by default). Click the bubble for the mixer, scroll on it to change the volume, ⌥-click it for Apple's player.
- **Current track in the volume mixer:** title, artist, position, previous / play / next, and the cover for Music. macOS follows one player at a time; every app that plays still has its own volume.

## 1.3.2 — 2026-12-22

### New

- **Hide macOS 27.3's privacy pill** (Settings → General, off by default). The “System & App Protection Override” pill, and the icon macOS puts in its place, stay hidden while only apps you ignore use that access.
  - Settings lists the apps that use it, with a checkbox to ignore each one. Verified apps (signed by Apple, from the App Store, or notarized) are checked to start with; any other app brings the pill back.
  - macOS asks you to allow access to two of its settings files. Turning the option off puts everything back.
  - The method comes from [Disbar](https://github.com/stuible/disbar). It isn't an official macOS setting, so a macOS update could break it.
- **WebP to PNG.** Convert to PNG now takes WebP images as well as HEIC.
- **⌘Z undoes a conversion.** In Finder, within 5 minutes: the originals come back from the Trash and the PNGs go to it.

### Fixed

- **Finder's right-click menu.** New File and Convert to PNG were missing in 1.3.0 and 1.3.1.
- **Convert to PNG** no longer shows twice on images. On folders, it's still in the Services menu.

## 1.3.1 — 2026-12-21

### New

- **Paste into the notch.** With the pointer on the notch, ⌘V keeps what's on the clipboard. The shelf doesn't open for it: the count goes up and the icon bounces.
- **Clipboard history on the shelf.** Pasted text and images sit under the files, one line each with Copy and Remove buttons. Double-click a line to copy it.
- **Passwords stay private.**
  - The history is encrypted on your Mac, with its key in your keychain.
  - Passwords (from a password manager, or text that looks like one) show as dots.
  - Showing or copying a password asks for Touch ID.
  - A copied password is cleared from the clipboard after 90 s.
  - The shelf never appears in screenshots or screen sharing.
- **Counters beside the notch.** Open, the shelf shows the file count on the left and the pasted count on the right. Click one and it turns into a Clear button for that side.
- **Thumbnails.** Photos, PDFs and videos on the shelf show a preview.

### Changed

- **Size.** The shelf is more compact and only as tall as what's on it, with up to five pasted lines before it scrolls. A fade and a "⌄ N" count show what's hidden below or to the right.
- **Closing.** The shelf closes sooner the farther the pointer goes, and ⎋ shrinks it back.
- **Dragging files out.** A file dragged off the shelf and dropped somewhere leaves the shelf; dropped back on it, it stays.
- **Empty shelf.** An empty shelf never opens, except to take dropped files.
- **Closed icon.** When the shelf holds only pasted things, the closed icon is a text icon.

### Fixed

- **Hover.** Hover and highlights follow the pointer from one file to the next, including while scrolling.
- **Notch edge.** The closed shape now fully covers the notch.
- **Closing quickly.** Nothing lingers outside the shape when you open and close the shelf quickly.

## 1.3.0 — 2026-12-21

### New

- **System monitor.** CPU temperature and thermal pressure, CPU, GPU, memory (swap in orange), network and free disk space, right in the menu. Click a row to open Activity Monitor or Storage settings. History charts and all sensors are in Settings → Monitor.
- **Volume mixer.** One row per app playing sound: its icon, a volume slider (up to 200 %) and play/pause. Safari and Chrome show under their own name and icon, and the button follows a paused video. A full mixer panel can have its own shortcut.
- **Copy text from the screen.** Tap ⌘, then hold it: the screen freezes and its text becomes selectable like in a PDF. Drag across lines, double-click a word, triple-click a line, ⌘A for everything, then C to copy. The text is read on the Mac by macOS's own Vision engine.
- **Notch shelf.** Drag files to the notch to keep them there for later. When closed it shows a tray and the file count, and it springs open when you hover it.
- **Finder.**
  - **Cut and paste:** ⌘X then ⌘V moves files.
  - **New File** in the right-click menu: choose the file types in Settings, or add your own templates.
  - **Convert to PNG** in the right-click menu for HEIC photos.
- **⌘Q quits Chrome, Brave, Edge, Arc and other Chromium browsers at once**, without having to hold the keys.
- **Rounded screen corners** (Settings → Corners).

### Changed

- **New menu bar icon:** two offset squares. The back one fills in while caffeinated, and the icon turns orange when the Mac is hot.
- **Reordered menu:** Caffeinate first, then the stats with temperature first.
  - Removed from the menu: the temperature next to the icon, light/dark mode, screen corners, the emoji picker, HEIC conversion and the output picker. Most of them are still in Settings.
- **AppKit menu:** the highlight no longer drifts while the menu is open, and macOS no longer adds its own icons to the items.
- **Disk sizes in decimal units,** like Finder.

### Fixed

- **Accessibility prompt:** Cool Tools no longer asks for Accessibility again right after an update.
- **Purple recording indicator:** the mixer only captures an app's audio while it plays at a volume other than 100 %.
