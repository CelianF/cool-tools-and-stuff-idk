# Changelog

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
