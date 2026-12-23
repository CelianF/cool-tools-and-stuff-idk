import AppKit
import Carbon.HIToolbox
import Observation

/// A key plus modifiers. `keyCode` is a normalized virtual keycode: media versions of the
/// top-row keys (brightness, Spotlight, DND…) are folded onto their F-key so a shortcut works
/// whatever "Use F1, F2, etc. as standard function keys" is set to.
struct KeyCombo: Codable, Hashable {
    var keyCode: UInt16
    var modifiers: Modifiers

    struct Modifiers: OptionSet, Codable, Hashable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1 << 0)
        static let control = Modifiers(rawValue: 1 << 1)
        static let option = Modifiers(rawValue: 1 << 2)
        static let shift = Modifiers(rawValue: 1 << 3)

        init(rawValue: Int) { self.rawValue = rawValue }
        init(_ flags: CGEventFlags) {
            var m: Modifiers = []
            if flags.contains(.maskCommand) { m.insert(.command) }
            if flags.contains(.maskControl) { m.insert(.control) }
            if flags.contains(.maskAlternate) { m.insert(.option) }
            if flags.contains(.maskShift) { m.insert(.shift) }
            self = m
        }

        var symbols: String {
            (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") +
            (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
        }
    }

    var display: String { modifiers.symbols + KeyNames.name(for: keyCode) }
}

enum HotkeyAction: String, Codable, CaseIterable, Identifiable {
    case backlightDown, backlightUp, doNotDisturb, appSwitcher, nextOutput, volumeMixer
    var id: String { rawValue }

    var title: String {
        switch self {
        case .backlightDown: "Keyboard brightness down"
        case .backlightUp: "Keyboard brightness up"
        case .doNotDisturb: "Toggle Do Not Disturb"
        case .appSwitcher: "App switcher (⌘⇥)"
        case .nextOutput: "Next audio output"
        case .volumeMixer: "Volume mixer"
        }
    }

    var symbol: String {
        switch self {
        case .backlightDown: "light.min"
        case .backlightUp: "light.max"
        case .doNotDisturb: "moon.zzz.fill"
        case .appSwitcher: "square.on.square"
        case .nextOutput: "hifispeaker.2"
        case .volumeMixer: "slider.vertical.3"
        }
    }

    /// Whether holding the key should auto-repeat the action (only when no hold action is set).
    var repeats: Bool { self == .backlightDown || self == .backlightUp }

    /// The app switcher acts while the key is held, so it can't also have a hold action.
    var supportsHold: Bool { self != .appSwitcher }
}

enum HoldAction: String, Codable, CaseIterable, Identifiable {
    case none, sleepFocus, sleepMac, lockScreen, toggleCaffeine
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "Nothing"
        case .sleepFocus: "Toggle Sleep Focus"
        case .sleepMac: "Put Mac to sleep"
        case .lockScreen: "Lock screen"
        case .toggleCaffeine: "Toggle caffeine"
        }
    }
}

struct Hotkey: Codable, Identifiable, Hashable {
    var action: HotkeyAction
    var combo: KeyCombo?
    var enabled = true
    var hold: HoldAction = .none
    var id: HotkeyAction { action }

    static let defaults: [Hotkey] = [
        Hotkey(action: .backlightDown, combo: KeyCombo(keyCode: KeyNames.f1, modifiers: .command)),
        Hotkey(action: .backlightUp, combo: KeyCombo(keyCode: KeyNames.f2, modifiers: .command)),
        Hotkey(action: .doNotDisturb, combo: KeyCombo(keyCode: KeyNames.f6, modifiers: []), hold: .sleepFocus),
        Hotkey(action: .appSwitcher, combo: KeyCombo(keyCode: KeyNames.f3, modifiers: [])),
        Hotkey(action: .nextOutput, combo: nil),
        Hotkey(action: .volumeMixer, combo: nil),
    ]
}

enum EmojiLanguage: String, CaseIterable, Identifiable {
    case auto, english, french
    var id: String { rawValue }
    var title: String { switch self { case .auto: "System"; case .english: "English"; case .french: "Français" } }
    var isFrench: Bool {
        switch self {
        case .auto: Locale.preferredLanguages.first?.hasPrefix("fr") ?? false
        case .english: false
        case .french: true
        }
    }
}

@Observable
final class AppSettings {
    static let shared = AppSettings()
    private let store = UserDefaults.standard

    var hotkeys: [Hotkey] { didSet { save(hotkeys, "hotkeys") } }
    var holdDuration: Double { didSet { store.set(holdDuration, forKey: "holdDuration") } }
    var showHUD: Bool { didSet { store.set(showHUD, forKey: "showHUD") } }
    var showMenuBarIcon: Bool { didSet { store.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }

    var emojiPickerEnabled: Bool { didSet { store.set(emojiPickerEnabled, forKey: "emojiPickerEnabled") } }
    var emojiLanguage: EmojiLanguage { didSet { store.set(emojiLanguage.rawValue, forKey: "emojiLanguage") } }
    /// 0 = default yellow, 1…5 = light → dark.
    var skinTone: Int { didSet { store.set(skinTone, forKey: "skinTone") } }
    var recentEmoji: [String] { didSet { store.set(recentEmoji, forKey: "recentEmoji") } }
    /// Words the user added to an emoji's search index (emoji → words).
    var customWords: [String: [String]] { didSet { store.set(customWords, forKey: "customEmojiWords") } }

    var capsLockCaffeine: Bool { didSet { store.set(capsLockCaffeine, forKey: "capsLockCaffeine") } }
    var caffeineKeepsDisplayOn: Bool { didSet { store.set(caffeineKeepsDisplayOn, forKey: "caffeineKeepsDisplayOn") } }
    var caffeineLidDisplayOff: Bool { didSet { store.set(caffeineLidDisplayOff, forKey: "caffeineLidDisplayOff") } }
    var caffeineLidClosed: Bool { didSet { store.set(caffeineLidClosed, forKey: "caffeineLidClosed") } }
    var caffeineBatteryFloor: Int { didSet { store.set(caffeineBatteryFloor, forKey: "caffeineBatteryFloor") } }

    var thermalInMenuBar: Bool { didSet { store.set(thermalInMenuBar, forKey: "thermalInMenuBar") } }
    var menuBarCPU: Bool { didSet { store.set(menuBarCPU, forKey: "menuBarCPU") } }
    var menuBarMemory: Bool { didSet { store.set(menuBarMemory, forKey: "menuBarMemory") } }
    var thermalFahrenheit: Bool { didSet { store.set(thermalFahrenheit, forKey: "thermalFahrenheit") } }
    var thermalInterval: Double { didSet { store.set(thermalInterval, forKey: "thermalInterval") } }
    var thermalAlert: Bool { didSet { store.set(thermalAlert, forKey: "thermalAlert") } }

    var cornersEnabled: Bool { didSet { store.set(cornersEnabled, forKey: "cornersEnabled") } }
    var cornerRadius: Double { didSet { store.set(cornerRadius, forKey: "cornerRadius") } }
    var cornerContinuous: Bool { didSet { store.set(cornerContinuous, forKey: "cornerContinuous") } }
    var cornersTop: Bool { didSet { store.set(cornersTop, forKey: "cornersTop") } }
    var cornersBottom: Bool { didSet { store.set(cornersBottom, forKey: "cornersBottom") } }
    var cornerDisplays: CornerDisplays { didSet { store.set(cornerDisplays.rawValue, forKey: "cornerDisplays") } }
    var cornersHiddenInScreenshots: Bool { didSet { store.set(cornersHiddenInScreenshots, forKey: "cornersHiddenInScreenshots") } }

    var finderCutPaste: Bool { didSet { store.set(finderCutPaste, forKey: "finderCutPaste") } }
    /// Built-in New File types shown in Finder's menu (by extension).
    var newFileTypes: [String] { didSet { store.set(newFileTypes, forKey: "newFileTypes"); FinderNewFile.syncMenu() } }
    var screenTextHoldCommand: Bool { didSet { store.set(screenTextHoldCommand, forKey: "screenTextHoldCommand") } }
    var hideProtectionPill: Bool { didSet { store.set(hideProtectionPill, forKey: "hideProtectionPill") } }
    var audioBubble: Bool { didSet { store.set(audioBubble, forKey: "audioBubble"); AudioBubble.shared.update() } }
    var dimMenuBar: Bool { didSet { store.set(dimMenuBar, forKey: "dimMenuBar"); MenuBarDimmer.update() } }
    /// How much darker the text and icons get, 0…1.
    var dimMenuBarAmount: Double { didSet { store.set(dimMenuBarAmount, forKey: "dimMenuBarAmount"); MenuBarDimmer.update() } }
    var instantQuit: Bool { didSet { store.set(instantQuit, forKey: "instantQuit") } }
    var shelfEnabled: Bool { didSet { store.set(shelfEnabled, forKey: "shelfEnabled") } }
    var shelfSecretAuth: Bool { didSet { store.set(shelfSecretAuth, forKey: "shelfSecretAuth") } }
    var heicTrashOriginals: Bool { didSet { store.set(heicTrashOriginals, forKey: "heicTrashOriginals") } }
    var heicRevealInFinder: Bool { didSet { store.set(heicRevealInFinder, forKey: "heicRevealInFinder") } }

    private init() {
        store.register(defaults: [
            "holdDuration": 0.5, "showHUD": true, "showMenuBarIcon": true,
            "emojiPickerEnabled": true, "emojiLanguage": EmojiLanguage.auto.rawValue, "skinTone": 0,
            "capsLockCaffeine": true, "caffeineKeepsDisplayOn": false, "caffeineLidDisplayOff": true, "caffeineLidClosed": true,
            "caffeineBatteryFloor": 15,
            "thermalInMenuBar": false, "menuBarCPU": false, "menuBarMemory": false, "thermalFahrenheit": false, "thermalInterval": 2.0, "thermalAlert": true,
            "cornersEnabled": true, "cornerRadius": 10.0, "cornerContinuous": true, "cornersTop": true, "cornersBottom": true,
            "cornerDisplays": CornerDisplays.all.rawValue, "cornersHiddenInScreenshots": true,
            "dimMenuBarAmount": 0.3,
            "heicTrashOriginals": false, "finderCutPaste": true, "instantQuit": true, "screenTextHoldCommand": true, "shelfEnabled": true, "shelfSecretAuth": true, "heicRevealInFinder": true,
        ])
        // Keep the user's bindings across versions: drop actions that no longer exist, add new ones with their defaults.
        let saved = Self.decodeHotkeys(store.data(forKey: "hotkeys"))
        hotkeys = Hotkey.defaults.map { d in saved.first { $0.action == d.action } ?? d }
        holdDuration = store.double(forKey: "holdDuration")
        showHUD = store.bool(forKey: "showHUD")
        showMenuBarIcon = store.bool(forKey: "showMenuBarIcon")
        emojiPickerEnabled = store.bool(forKey: "emojiPickerEnabled")
        emojiLanguage = EmojiLanguage(rawValue: store.string(forKey: "emojiLanguage") ?? "") ?? .auto
        skinTone = store.integer(forKey: "skinTone")
        recentEmoji = store.stringArray(forKey: "recentEmoji") ?? []
        customWords = store.dictionary(forKey: "customEmojiWords") as? [String: [String]] ?? [:]
        capsLockCaffeine = store.bool(forKey: "capsLockCaffeine")
        caffeineKeepsDisplayOn = store.bool(forKey: "caffeineKeepsDisplayOn")
        caffeineLidDisplayOff = store.bool(forKey: "caffeineLidDisplayOff")
        caffeineLidClosed = store.bool(forKey: "caffeineLidClosed")
        caffeineBatteryFloor = store.integer(forKey: "caffeineBatteryFloor")
        thermalInMenuBar = store.bool(forKey: "thermalInMenuBar")
        menuBarCPU = store.bool(forKey: "menuBarCPU")
        menuBarMemory = store.bool(forKey: "menuBarMemory")
        thermalFahrenheit = store.bool(forKey: "thermalFahrenheit")
        thermalInterval = store.double(forKey: "thermalInterval")
        thermalAlert = store.bool(forKey: "thermalAlert")
        cornersEnabled = store.bool(forKey: "cornersEnabled")
        cornerRadius = store.double(forKey: "cornerRadius")
        cornerContinuous = store.bool(forKey: "cornerContinuous")
        cornersTop = store.bool(forKey: "cornersTop")
        cornersBottom = store.bool(forKey: "cornersBottom")
        cornerDisplays = CornerDisplays(rawValue: store.string(forKey: "cornerDisplays") ?? "") ?? .all
        cornersHiddenInScreenshots = store.bool(forKey: "cornersHiddenInScreenshots")
        heicTrashOriginals = store.bool(forKey: "heicTrashOriginals")
        finderCutPaste = store.bool(forKey: "finderCutPaste")
        hideProtectionPill = store.bool(forKey: "hideProtectionPill")
        audioBubble = store.bool(forKey: "audioBubble")
        dimMenuBar = store.bool(forKey: "dimMenuBar")
        dimMenuBarAmount = store.double(forKey: "dimMenuBarAmount")
        instantQuit = store.bool(forKey: "instantQuit")
        screenTextHoldCommand = store.bool(forKey: "screenTextHoldCommand")
        shelfEnabled = store.bool(forKey: "shelfEnabled")
        shelfSecretAuth = store.bool(forKey: "shelfSecretAuth")
        newFileTypes = store.stringArray(forKey: "newFileTypes") ?? FinderNewFile.builtIn.map(\.ext)
        heicRevealInFinder = store.bool(forKey: "heicRevealInFinder")
    }

    func resetHotkeys() { hotkeys = Hotkey.defaults }

    private static func decodeHotkeys(_ data: Data?) -> [Hotkey] {
        guard let data, let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let raw = item["action"] as? String, HotkeyAction(rawValue: raw) != nil,
                  let one = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(Hotkey.self, from: one)
        }
    }

    func addWords(_ words: [String], to emoji: String) {
        let cleaned = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        var list = customWords[emoji] ?? []
        for w in cleaned where !list.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) { list.append(w) }
        customWords[emoji] = list
    }

    func removeWord(_ word: String, from emoji: String) {
        var list = customWords[emoji] ?? []
        list.removeAll { $0 == word }
        customWords[emoji] = list.isEmpty ? nil : list
    }

    func noteRecent(_ emoji: String) {
        recentEmoji = Array(([emoji] + recentEmoji.filter { $0 != emoji }).prefix(27))
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
