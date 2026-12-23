# Cool Tools

<img src="Assets/icon-1024.png" width="128" align="right">

A tiny SwiftUI menu bar app that replaces my Karabiner-Elements setup and adds a few extras.

| Key | Does |
| --- | --- |
| ⌘F1 / ⌘F2 | Keyboard backlight down / up |
| F3 | App switcher: works like ⌘ of ⌘⇥ — tap to jump to the last app, hold + Tab to pick one |
| F6 (tap) | Toggle Do Not Disturb |
| F6 (hold) | Toggle Sleep Focus (or sleep / lock / caffeine — configurable) |
| fn / 🌐 (alone, in a text field) | Liquid Glass emoji picker at the caret, English + French search |
| fn / 🌐 double tap | Type the last emoji again |
| Tap ⌘ then hold | Select text on screen like in a PDF, then C |
| ⌘Q in Chrome, Brave, Edge, Arc… | Quits at once, no “hold ⌘Q to quit” |
| Caps Lock on | Caffeinated: no idle sleep, and no sleep with the lid closed |

It also does what these apps did, so they don't need to be installed:

- **Hot** — CPU temperature in the menu (the menu bar icon turns orange under thermal pressure), thermal pressure, and on
  Intel the CPU speed limit, scheduler limit and available CPUs. Settings → Monitor has a graph and
  every temperature sensor.
- **System monitor** — CPU, GPU, memory (used, pressure, swap), network and free disk in the menu;
  CPU and RAM can also go in the menu bar. Settings → Monitor graphs them.
- **Displaperture** — rounded screen corners: radius, circular or continuous shape, top and/or bottom,
  all / built-in / external displays.
- **HEIC and WebP → PNG** — in Finder, right-click the images → *Convert to PNG* (a folder: Services →
  *Convert to PNG*, or drop it on Settings → Finder). PNGs go next to the originals; ⌘Z undoes it.

- **Softer menu bar in full screen** (off by default) — dims the text and icons on the black bar.
  Settings → General.
- **macOS privacy pill** (27.3 and later, off by default) — hides the “System & App Protection Override”
  pill while only apps you ignore use that access; any other app brings it back. Settings → General lists
  them, with verified apps (Apple, App Store or notarized) ignored to start with. Method from [Disbar](https://github.com/stuible/disbar).

And a few from [Vorssaint](https://github.com/vorssaint/vorssaint-utils), rewritten from scratch:

- **Finder cut & paste** — ⌘X then ⌘V moves files (⌘V becomes Finder's own ⌥⌘V).
- **New File** — right-click in Finder → New File → text, Markdown, RTF, HTML, JSON, CSV, Python,
  shell or Swift. A Finder Sync extension (Contents/PlugIns) asks the app to create it, then renames it.
- **Volume mixer** — the menu has a row per app that plays; *Volume Mixer…* shows each app that plays
  with play/pause and its own volume, 0–200 %, through Core Audio process taps (no driver; needs System Audio Recording).
  It also shows the current track. On macOS 27.3, macOS' own Now Playing bubble can open it (Settings → Audio): click for the mixer, scroll for the volume, ⌥-click for Apple's player.
- **Notch shelf** — drag files toward the notch to park them, hover the notch to drag them back out (a file dropped somewhere leaves the shelf). Pointer on the notch + ⌘V keeps what's on the clipboard: a list beside the files, one line each with Copy and Delete, stored encrypted, passwords hidden behind Touch ID and cleared from the clipboard after 90 s.
- **Copy text from screen** — tap ⌘ then hold it: the whole screen's text becomes selectable like a PDF (drag, double-click a word, triple-click a line, ⌘A), then C. Vision OCR, on device; needs Screen
  Recording.

Everything can be rebound or turned off in Settings. Keys that aren't bound pass straight through,
so fn+F4 and the rest of the top row behave like stock macOS.

## Build

```bash
./scripts/build.sh --install
```

Builds `build/Cool Tools.app`, signs it with your Apple Development identity (so the Accessibility
permission survives rebuilds), copies it to `/Applications` and launches it.

## First run

1. **Accessibility** — grant it when asked (System Settings → Privacy & Security → Accessibility).
2. **Karabiner** — quit it or remove its F1/F2 rules; Cool Tools does the same job.
3. **Lid closed** — Settings → Caffeine → *Set Up…* installs a sudoers rule that allows only
   `pmset -a disablesleep 0|1`.

## How the system bits work

- **Do Not Disturb** posts macOS' own “Turn Do Not Disturb On/Off” keyboard shortcut (assigning
  ⌃⌥⇧⌘F19 if it has none) — apps can't call the Focus service directly.
- **Sleep Focus** is toggled through Control Center's Focus list via Accessibility (Control Center
  flashes open for a moment). The mode is matched by macOS' own localized name for it.
- **🌐 key**: while the picker is on, macOS' “Press 🌐 key to” is set to *Do Nothing*; the previous
  choice comes back when the picker is turned off or the app quits.

## Releasing

```bash
scripts/release.sh 1.0.0         # Developer ID signed + notarized, published to GitHub
scripts/release.sh 1.0.0 --dev   # Apple Development signed, not notarized
```

The default mode needs a Developer ID Application certificate and a `cooltools-notary`
notarytool profile; the script's header explains the one-time setup.

## Regenerating data

```bash
python3 -I scripts/gen_emoji.py       # Resources/emoji.json from Unicode + CLDR (en, fr)
swift scripts/make_icon.swift         # Resources/AppIcon.icns from Assets/icon-source.jpg
```

`"/Applications/Cool Tools.app/Contents/MacOS/CoolTools" --selftest` prints what the emoji index,
caffeine and temperature helpers see on this Mac; add HEIC paths after it to convert them.
