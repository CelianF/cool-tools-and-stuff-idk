import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Floating Liquid Glass emoji picker. It's a non-activating panel, so the app you were typing in
/// stays frontmost and the chosen emoji is typed straight into it.
final class EmojiPicker: NSObject, NSWindowDelegate {
    static let shared = EmojiPicker()
    static let columns = 9
    static let size = NSSize(width: 412, height: 452)
    /// Opening and closing within this window counts as a double tap: retype the last emoji.
    static let doubleTapInterval: TimeInterval = 0.45

    let model = PickerModel()
    private var keyMonitor: Any?
    /// Where keys and emoji go: the app that was frontmost when the picker opened.
    private var target = EmojiTyper.Target.system
    /// Set by `choose`: the picked emoji goes here instead of being typed.
    private var onPick: ((String) -> Void)?
    private var openedAt = Date.distantPast
    private lazy var panel: KeyPanel = {
        let panel = KeyPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                             styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass view draws its own rounded shadow; the window's would be a square.
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: Self.size))
        glass.cornerRadius = 26
        let host = NSHostingView(rootView: EmojiPickerView(model: model, picker: self))
        host.sizingOptions = []
        glass.contentView = host
        panel.contentView = glass
        roundFrame(of: panel, radius: 26)
        return panel
    }()

    var isOpen: Bool { panel.isVisible }
    /// fn / 🌐 tap: open in a text field, close if open, retype the last emoji on a quick double tap.
    func globeTapped() {
        guard isOpen else { return open(requireTextField: true) }
        let quick = Date().timeIntervalSince(openedAt) < Self.doubleTapInterval
        close()
        if quick, let last = AppSettings.shared.recentEmoji.first {
            let target = target
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { EmojiTyper.type(last, to: target) }
        }
    }

    /// Opens the picker to choose an emoji for our own UI (e.g. Settings) instead of typing it.
    func choose(_ handler: @escaping (String) -> Void) {
        open()
        onPick = handler
    }

    func open(requireTextField: Bool = false) {
        onPick = nil
        let focus = TextFocus.current()
        if requireTextField, focus == nil { return }
        target = EmojiTyper.Target.current(excluding: panel)
        model.reset()
        panel.setFrameOrigin(origin(near: focus?.caret))
        panel.makeKeyAndOrderFront(nil)
        openedAt = Date()
        model.openCount += 1
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in self?.handleKey($0) ?? $0 }
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        panel.orderOut(nil)
        // Over one of our own windows (Settings), hand the keyboard back to it.
        if case .window(let window) = target { window.makeKey() }
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    func insert(_ text: String, keepOpen: Bool = false) {
        if let onPick {
            close()
            return onPick(text)
        }
        AppSettings.shared.noteRecent(text)
        if !keepOpen { close() }
        let target = target
        DispatchQueue.main.asyncAfter(deadline: .now() + (keepOpen ? 0 : 0.05)) { EmojiTyper.type(text, to: target) }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let shift = event.modifierFlags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_Escape:
            if model.query.isEmpty { close() } else { model.query = "" }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let item = model.selectedItem { insert(item.text, keepOpen: shift) }
        case kVK_LeftArrow: model.move(dx: -1, dy: 0)
        case kVK_RightArrow: model.move(dx: 1, dy: 0)
        case kVK_UpArrow: model.move(dx: 0, dy: -1)
        case kVK_DownArrow: model.move(dx: 0, dy: 1)
        // Nothing typed yet: delete belongs to the app underneath, so editing carries on as usual.
        case kVK_Delete, kVK_ForwardDelete:
            guard model.query.isEmpty else { return event }
            EmojiTyper.forward(event, to: target)
        default: return event
        }
        return nil
    }

    /// Just below the caret (above it if there's no room), otherwise next to the mouse.
    private func origin(near caret: NSRect?) -> NSPoint {
        let size = Self.size
        let anchor = caret ?? NSRect(origin: NSEvent.mouseLocation, size: .zero)
        let screen = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(anchor.origin) } ?? NSScreen.main!
        let frame = screen.visibleFrame
        var point = NSPoint(x: anchor.minX - 24, y: anchor.minY - size.height - 6)
        if point.y < frame.minY { point.y = anchor.maxY + 6 }
        point.x = min(max(point.x, frame.minX + 8), frame.maxX - size.width - 8)
        point.y = min(max(point.y, frame.minY + 8), frame.maxY - size.height - 8)
        return point
    }
}

/// The focused text input of the frontmost app, found through Accessibility.
struct TextFocus {
    let caret: NSRect?

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    static func current() -> TextFocus? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        // Asking our own process through Accessibility from the main thread just times out.
        if front.processIdentifier == getpid() {
            guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else { return nil }
            return TextFocus(caret: text.firstRect(forCharacterRange: text.selectedRange(), actualRange: nil))
        }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let el: AXUIElement = copy(app, kAXFocusedUIElementAttribute) ?? copy(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
              isTextInput(el) else { return nil }
        return TextFocus(caret: caretRect(el))
    }

    private static func isTextInput(_ el: AXUIElement) -> Bool {
        if let role: String = copy(el, kAXRoleAttribute), textRoles.contains(role) { return true }
        if let subrole: String = copy(el, kAXSubroleAttribute), subrole == "AXSearchField" { return true }
        // Web content (contenteditable, rich editors) reports an editable ancestor instead of a text role.
        if (copy(el, "AXEditableAncestor") as AnyObject?) != nil { return true }
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(el, kAXSelectedTextRangeAttribute as CFString, &settable)
        return settable.boolValue
    }

    private static func caretRect(_ el: AXUIElement) -> NSRect? {
        // WebKit, Chromium and Electron answer the plain range query with junk but support text markers.
        if let markers: AnyObject = copy(el, "AXSelectedTextMarkerRange") {
            var out: AnyObject?
            if AXUIElementCopyParameterizedAttributeValue(el, "AXBoundsForTextMarkerRange" as CFString, markers, &out) == .success,
               let value = out, CFGetTypeID(value) == AXValueGetTypeID() {
                var rect = CGRect.zero
                AXValueGetValue(value as! AXValue, .cgRect, &rect)
                if isUsable(rect) { return flip(rect) }
            }
        }
        if let rangeValue: AXValue = copy(el, kAXSelectedTextRangeAttribute) {
            var range = CFRange()
            AXValueGetValue(rangeValue, .cfRange, &range)
            if let rect = bounds(el, range), isUsable(rect) { return flip(rect) }
            // Many apps return an empty rect for a zero-length range: measure the previous character.
            if range.location > 0, let rect = bounds(el, CFRange(location: range.location - 1, length: 1)), isUsable(rect) {
                return flip(CGRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height))
            }
        }
        // Last resort: the field itself (only useful for single-line fields).
        guard let posValue: AXValue = copy(el, kAXPositionAttribute), let sizeValue: AXValue = copy(el, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue, .cgSize, &size)
        guard size.height > 0, size.height < 80 else { return nil }
        return flip(CGRect(origin: pos, size: size))
    }

    private static func bounds(_ el: AXUIElement, _ range: CFRange) -> CGRect? {
        var range = range
        guard let param = AXValueCreate(.cfRange, &range) else { return nil }
        var out: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, param, &out) == .success,
              let value = out, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        AXValueGetValue(value as! AXValue, .cgRect, &rect)
        return rect
    }

    private static func isUsable(_ r: CGRect) -> Bool { r.height > 0 && r.origin.x > 0 }

    /// AX uses top-left screen coordinates; Cocoa uses bottom-left.
    private static func flip(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.minX, y: h - r.maxY, width: max(r.width, 1), height: r.height)
    }

    private static func copy<T>(_ el: AXUIElement, _ attribute: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// Electron and Chromium apps only build their accessibility tree when asked to.
    static func wakeAccessibility(of app: NSRunningApplication) {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.3)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let chromium = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
                        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium"]
        if let id = app.bundleIdentifier, chromium.contains(where: id.hasPrefix) {
            AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}

/// Clips a borderless window's frame view, so nothing in or around it can show square corners.
func roundFrame(of window: NSWindow, radius: CGFloat) {
    guard let frameView = window.contentView?.superview else { return }
    frameView.wantsLayer = true
    frameView.layer?.cornerRadius = radius
    frameView.layer?.cornerCurve = .continuous
    frameView.layer?.masksToBounds = true
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum EmojiTyper {
    /// The picker's panel takes the keyboard, so events posted to the system would come straight back to it.
    /// Keys and text are sent to the app that was in front instead.
    enum Target {
        case app(pid_t)
        case window(NSWindow)
        case system

        static func current(excluding panel: NSWindow) -> Target {
            guard let front = NSWorkspace.shared.frontmostApplication else { return .system }
            guard front.processIdentifier == getpid() else { return .app(front.processIdentifier) }
            if let window = NSApp.keyWindow, window !== panel { return .window(window) }
            return .system
        }
    }

    /// Replays a key press (arrows, delete, with their modifiers and auto-repeat) in the target.
    static func forward(_ event: NSEvent, to target: Target) {
        switch target {
        case .window(let window):
            window.firstResponder?.keyDown(with: event)
        case .app, .system:
            guard let down = event.cgEvent?.copy(), let up = event.cgEvent?.copy() else { return }
            up.type = .keyUp
            post(down, to: target)
            post(up, to: target)
        }
    }

    /// Types text into the target as synthetic key events, without touching the clipboard.
    static func type(_ text: String, to target: Target) {
        if case .window(let window) = target {
            (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            return
        }
        let source = CGEventSource(stateID: .hidSystemState)
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(e, to: target)
            }
            chunk.removeAll()
        }
        for character in text {
            let units = Array(String(character).utf16)
            if chunk.count + units.count > 20 { flush() }
            chunk += units
        }
        flush()
    }

    private static func post(_ event: CGEvent, to target: Target) {
        event.setIntegerValueField(.eventSourceUserData, value: KeyEngine.syntheticMarker)
        if case .app(let pid) = target { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
    }
}

// MARK: - Model

struct PickerItem {
    let index: Int     // position in the flat list (selection, arrow keys)
    let text: String   // what gets typed (skin tone applied)
    let emoji: Emoji
    let section: String
    /// View identity: what the cell shows, never its position, so a new search can't reuse stale cells.
    var key: String { "\(section)/\(text)" }
}

struct PickerSection: Identifiable {
    let id: String
    let title: String
    let items: [PickerItem]
}

@Observable
final class PickerModel {
    var query = "" { didSet { if query != oldValue { rebuild(); selection = 0; scrollTarget = 0 } } }
    var selection = 0
    var openCount = 0
    var scrollTarget: Int?
    private(set) var sections: [PickerSection] = []
    @ObservationIgnored private var flat: [(section: Int, index: Int)] = []

    private var settings: AppSettings { .shared }
    var french: Bool { settings.emojiLanguage.isFrench }

    var selectedItem: PickerItem? { item(at: selection) }

    func item(at index: Int) -> PickerItem? {
        guard index < flat.count else { return nil }
        let pos = flat[index]
        return sections[pos.section].items[pos.index]
    }

    func reset() {
        query = ""
        rebuild()
        selection = 0
        scrollTarget = 0
    }

    func rebuild() {
        let store = EmojiStore.shared
        let tone = settings.skinTone
        var counter = 0
        func items(_ list: [(String, Emoji)], _ section: String) -> [PickerItem] {
            list.map { text, emoji in
                defer { counter += 1 }
                return PickerItem(index: counter, text: text, emoji: emoji, section: section)
            }
        }
        var result: [PickerSection] = []
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            let recents = settings.recentEmoji.compactMap { s in store.byChar[s].map { (s, $0) } }
            if !recents.isEmpty {
                result.append(.init(id: "recent", title: french ? "Récents" : "Recently Used", items: items(recents, "recent")))
            }
            var groups = Array(repeating: [Emoji](), count: EmojiGroup.all.count)
            for e in store.all { groups[e.group].append(e) }
            for (i, list) in groups.enumerated() where !list.isEmpty {
                let group = EmojiGroup.all[i]
                result.append(.init(id: "g\(i)", title: french ? group.fr : group.en,
                                    items: items(list.map { ($0.display(tone: tone), $0) }, "g\(i)")))
            }
        } else {
            let hits = store.search(query)
            result.append(.init(id: "results", title: french ? "Résultats" : "Results",
                                items: items(hits.map { ($0.display(tone: tone), $0) }, "results")))
        }
        sections = result
        flat = result.enumerated().flatMap { s, section in section.items.indices.map { (s, $0) } }
    }

    /// Arrow-key navigation that respects section breaks in the grid.
    func move(dx: Int, dy: Int) {
        guard !flat.isEmpty else { return }
        let cols = EmojiPicker.columns
        var (s, i) = flat[min(selection, flat.count - 1)]
        if dx != 0 {
            selection = min(max(selection + dx, 0), flat.count - 1)
        } else {
            let col = i % cols
            if dy > 0 {
                if i + cols < sections[s].items.count { i += cols }
                else if i / cols < (sections[s].items.count - 1) / cols { i = sections[s].items.count - 1 }
                else if s + 1 < sections.count { s += 1; i = min(col, sections[s].items.count - 1) }
            } else {
                if i >= cols { i -= cols }
                else if s > 0 {
                    s -= 1
                    let count = sections[s].items.count
                    let lastRow = (count - 1) / cols
                    i = min(lastRow * cols + col, count - 1)
                }
            }
            selection = sections[s].items[i].index
        }
        scrollTarget = selection
    }
}

// MARK: - Views

private struct EmojiPickerView: View {
    @Bindable var model: PickerModel
    let picker: EmojiPicker
    @FocusState private var searchFocused: Bool
    @State private var store = EmojiStore.shared
    @State private var settings = AppSettings.shared

    private let grid = Array(repeating: GridItem(.fixed(40), spacing: 2), count: EmojiPicker.columns)

    var body: some View {
        VStack(spacing: 0) {
            searchField
            if model.query.isEmpty { categoryBar }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: grid, spacing: 2) {
                        ForEach(model.sections) { section in
                            Section {
                                ForEach(section.items, id: \.key) { item in cell(item) }
                            } header: {
                                Text(section.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6)
                                    .padding(.top, 8)
                                    .id(section.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    if model.sections.allSatisfy(\.items.isEmpty) && !store.all.isEmpty {
                        Text(model.french ? "Aucun emoji trouvé" : "No emoji found")
                            .foregroundStyle(.secondary)
                            .padding(.top, 60)
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: model.scrollTarget) { _, target in
                    guard let target else { return }
                    if target == 0 { proxy.scrollTo(model.sections.first?.id, anchor: .top) }
                    else if let item = model.item(at: target) { proxy.scrollTo(item.key) }
                    model.scrollTarget = nil
                }
                .onChange(of: categoryJump) { _, id in
                    guard let id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) }
                    categoryJump = nil
                }
            }
            footer
        }
        .frame(width: EmojiPicker.size.width, height: EmojiPicker.size.height)
        .onChange(of: model.openCount) { searchFocused = true }
        .onChange(of: store.all.count) { model.rebuild() }
        .onChange(of: settings.skinTone) { model.rebuild() }
        .onAppear { searchFocused = true }
    }

    @State private var categoryJump: String?

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(model.french ? "Rechercher un emoji" : "Search emoji", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searchFocused)
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.primary.opacity(0.07), in: .capsule)
        .padding([.horizontal, .top], 12)
        .padding(.bottom, 6)
    }

    private var categoryBar: some View {
        HStack(spacing: 0) {
            if !settings.recentEmoji.isEmpty { categoryButton("clock", "recent") }
            ForEach(EmojiGroup.all.indices, id: \.self) { i in
                categoryButton(EmojiGroup.all[i].symbol, "g\(i)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }

    private func categoryButton(_ symbol: String, _ id: String) -> some View {
        Button { categoryJump = id } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, minHeight: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func cell(_ item: PickerItem) -> some View {
        let selected = item.index == model.selection
        let base = Text(item.text)
            .font(.system(size: 27))
            .frame(width: 40, height: 40)
            .background {
                if selected { RoundedRectangle(cornerRadius: 9).fill(.tint.opacity(0.35)) }
            }
            .contentShape(.rect)
            .id(item.key)
            .onHover { if $0 { model.selection = item.index } }
            .onTapGesture { picker.insert(item.text, keepOpen: NSEvent.modifierFlags.contains(.shift)) }
        if let tones = item.emoji.tones {
            base.contextMenu {
                Button(item.emoji.char) { picker.insert(item.emoji.char) }
                ForEach(tones, id: \.self) { tone in Button(tone) { picker.insert(tone) } }
            }
        } else {
            base
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let item = model.selectedItem {
                Text(item.text).font(.system(size: 28))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.emoji.name(french: model.french).capitalizedFirst)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(item.emoji.name(french: !model.french).capitalizedFirst)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text("⇧↩ keep open")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
