import AppKit
import Carbon.HIToolbox
import Charts
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralPane() }
            Tab("Shortcuts", systemImage: "keyboard") { ShortcutsPane() }
            Tab("Emoji", systemImage: "face.smiling") { EmojiPane() }
            Tab("Caffeine", systemImage: "cup.and.saucer") { CaffeinePane() }
            Tab("Monitor", systemImage: "gauge.with.dots.needle.50percent") { ThermalPane() }
            Tab("Corners", systemImage: "square.dashed") { CornersPane() }
            Tab("HEIC", systemImage: "photo.on.rectangle.angled") { HEICPane() }
        }
        .frame(width: 560, height: 520)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @Bindable private var settings = AppSettings.shared
    private let engine = KeyEngine.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    private let karabinerRunning = NSWorkspace.shared.runningApplications
        .contains { $0.bundleIdentifier?.hasPrefix("org.pqrs") == true }

    var body: some View {
        Form {
            Section("Permissions") {
                LabeledContent("Accessibility") {
                    if engine.isRunning {
                        Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Grant Access…") {
                            KeyEngine.shared.start(prompt: true)
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
                if !engine.isRunning {
                    Text("Cool Tools needs Accessibility access to see the keyboard. Turn it on in System Settings → Privacy & Security → Accessibility; it starts working right away.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if karabinerRunning {
                Section {
                    Label("Karabiner-Elements is running. Its F1/F2 rules will fight with Cool Tools — remove them or quit Karabiner (Cool Tools replaces it).",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section("App") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                Toggle("Show on-screen feedback", isOn: $settings.showHUD)
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
                if !settings.showMenuBarIcon {
                    Text("Open Cool Tools again from Applications to get back here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Key tester") {
                LabeledContent("Last key", value: engine.lastKey.isEmpty ? "Press any key…" : engine.lastKey)
                    .monospacedDigit()
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shortcuts

private struct ShortcutsPane: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach($settings.hotkeys) { $hotkey in
                    HStack {
                        Toggle(isOn: $hotkey.enabled) {
                            Label(hotkey.action.title, systemImage: hotkey.action.symbol)
                        }
                        .toggleStyle(.checkbox)
                        Spacer()
                        Picker("Hold", selection: $hotkey.hold) {
                            ForEach(HoldAction.allCases) { Text($0 == .none ? "—" : "Hold: \($0.title)").tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .opacity(hotkey.action.supportsHold ? 1 : 0)
                        .disabled(!hotkey.action.supportsHold)
                        ShortcutRecorder(combo: $hotkey.combo)
                    }
                    .disabled(!hotkey.enabled && false)
                }
            } header: {
                Text("Hotkeys")
            } footer: {
                Text("Top-row keys match whether they're in media or F-key mode, so fn+F-keys still do their usual thing. Click a shortcut, then press the new keys (⌫ clears, ⎋ cancels).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Hold delay") {
                    HStack {
                        Slider(value: $settings.holdDuration, in: 0.25...1.5, step: 0.05)
                        Text("\(settings.holdDuration, specifier: "%.2f") s").monospacedDigit().frame(width: 52)
                    }
                }
                Button("Restore Defaults") { settings.resetHotkeys() }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutRecorder: View {
    @Binding var combo: KeyCombo?
    @State private var recording = false

    var body: some View {
        Button {
            recording.toggle()
            KeyEngine.shared.record(recording ? { new in
                recording = false
                switch (Int(new.keyCode), new.modifiers.isEmpty) {
                case (kVK_Escape, true): break
                case (kVK_Delete, true): combo = nil
                default: combo = new
                }
            } : nil)
        } label: {
            Text(recording ? "Press keys…" : combo?.display ?? "Not set")
                .monospaced()
                .frame(minWidth: 86)
        }
        .tint(recording ? .accentColor : nil)
        .buttonStyle(.bordered)
        .disabled(!KeyEngine.shared.isRunning)
    }
}

// MARK: - Emoji

private struct EmojiPane: View {
    @Bindable private var settings = AppSettings.shared
    @State private var globeUsage = GlobeKey.current
    @State private var newEmoji = ""
    @State private var newWords = ""
    @FocusState private var wordsFocused: Bool
    private let store = EmojiStore.shared

    private var resolvedEmoji: String? {
        guard let first = newEmoji.trimmingCharacters(in: .whitespaces).first else { return nil }
        return store.byChar[String(first)]?.char
    }

    private func add() {
        guard let emoji = resolvedEmoji else { return }
        settings.addWords(newWords.split(separator: ",").map(String.init), to: emoji)
        newEmoji = ""
        newWords = ""
    }

    var body: some View {
        Form {
            Section {
                Toggle("Open emoji picker with fn / 🌐", isOn: $settings.emojiPickerEnabled)
                    .onChange(of: settings.emojiPickerEnabled) { _, on in
                        on ? GlobeKey.claim() : GlobeKey.release()
                        globeUsage = GlobeKey.current
                    }
                if settings.emojiPickerEnabled && globeUsage != 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("macOS still opens its own picker on 🌐. Set “Press 🌐 key to” → “Do Nothing”.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Button("Open Keyboard Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                        }
                    }
                }
                Button("Open Picker Now") { EmojiPicker.shared.open() }
            } footer: {
                Text("\(store.all.count) emoji indexed with English and French names. Opens only when you're typing in a text field. Arrows to move, ↩ to insert, ⇧↩ or ⇧-click to keep it open, right-click for skin tones. Double-tap 🌐 to type your last emoji again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Options") {
                Picker("Names", selection: $settings.emojiLanguage) {
                    ForEach(EmojiLanguage.allCases) { Text($0.title).tag($0) }
                }
                Picker("Default skin tone", selection: $settings.skinTone) {
                    ForEach(0..<6) { i in
                        Text(["👋", "👋🏻", "👋🏼", "👋🏽", "👋🏾", "👋🏿"][i]).tag(i)
                    }
                }
                .pickerStyle(.segmented)
                Button("Clear Recently Used") { settings.recentEmoji = [] }
                    .disabled(settings.recentEmoji.isEmpty)
            }
            Section {
                ForEach(settings.customWords.keys.sorted(), id: \.self) { char in
                    HStack(alignment: .firstTextBaseline) {
                        Text(char).font(.system(size: 22))
                        Spacer()
                        FlowWords(words: settings.customWords[char] ?? []) { settings.removeWord($0, from: char) }
                    }
                }
                HStack {
                    Button {
                        EmojiPicker.shared.choose { newEmoji = $0; wordsFocused = true }
                    } label: {
                        Group {
                            if newEmoji.isEmpty { Image(systemName: "plus").font(.system(size: 18, weight: .semibold)) }
                            else { Text(newEmoji).font(.system(size: 24)) }
                        }
                        .frame(width: 40, height: 40)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .background(.primary.opacity(0.08), in: .rect(cornerRadius: 10))
                    .help("Choose an emoji")
                    TextField("words, separated, by commas", text: $newWords)
                        .focused($wordsFocused)
                        .onSubmit(add)
                    Button("Add", action: add).disabled(resolvedEmoji == nil || newWords.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Custom search words")
            } footer: {
                Text("Teach the picker your own words: they rank above the built-in names. Click + to choose the emoji, then type its words.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            globeUsage = GlobeKey.current
        }
    }
}

/// A wrapping row of removable word chips.
private struct FlowWords: View {
    let words: [String]
    let remove: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(words, id: \.self) { word in
                HStack(spacing: 3) {
                    Text(word)
                    Button { remove(word) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.primary.opacity(0.08), in: .capsule)
            }
        }
    }
}

// MARK: - Caffeine

private struct CaffeinePane: View {
    @Bindable private var settings = AppSettings.shared
    @Bindable private var caffeine = Caffeine.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Label(caffeine.isActive ? "Awake" : "Off",
                          systemImage: caffeine.isActive ? "cup.and.heat.waves.fill" : "cup.and.saucer")
                        .foregroundStyle(caffeine.isActive ? .orange : .secondary)
                }
                Toggle("Caffeinate while Caps Lock is on", isOn: $settings.capsLockCaffeine)
                    .onChange(of: settings.capsLockCaffeine) { caffeine.update(announce: true) }
                Toggle("Caffeinate now (manual)", isOn: $caffeine.manual)
                Toggle("Keep the display on too", isOn: $settings.caffeineKeepsDisplayOn)
                    .onChange(of: settings.caffeineKeepsDisplayOn) { caffeine.update() }
            }
            Section {
                Toggle("Stay awake with the lid closed", isOn: $settings.caffeineLidClosed)
                    .onChange(of: settings.caffeineLidClosed) { caffeine.update() }
                Toggle("Turn the display off when the lid closes", isOn: $settings.caffeineLidDisplayOff)
                LabeledContent("Lid-closed helper") {
                    if caffeine.lidRuleInstalled {
                        HStack {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Button("Remove") { caffeine.removeLidRule() }
                        }
                    } else {
                        Button("Set Up…") { caffeine.installLidRule() }
                    }
                }
            } footer: {
                Text("Closing the lid always sleeps a Mac unless sleep is disabled with `pmset disablesleep`, which needs admin rights. Set Up asks for your password once and adds a sudoers rule that only allows that one command. It's switched back off as soon as caffeine stops.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Stepper("Turn off below \(settings.caffeineBatteryFloor)% battery",
                        value: $settings.caffeineBatteryFloor, in: 0...50, step: 5)
            } footer: {
                Text("A closed MacBook that never sleeps can get hot in a bag — this is the safety net.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Thermal

private struct ThermalPane: View {
    @Bindable private var settings = AppSettings.shared
    private let thermal = Thermal.shared
    private let stats = SystemStats.shared

    var body: some View {
        Form {
            Section("System") {
                LabeledContent("CPU", value: SystemStats.percent(stats.cpu))
                LabeledContent("GPU", value: SystemStats.percent(stats.gpu))
                LabeledContent("Memory", value: "\(SystemStats.bytes(stats.memoryUsed)) of \(SystemStats.bytes(stats.memoryTotal))")
                LabeledContent("Memory pressure", value: SystemStats.percent(stats.memoryPressure))
                LabeledContent("Swap", value: SystemStats.bytes(stats.swapUsed))
                LabeledContent("Network", value: "↓ \(SystemStats.rate(stats.networkDown))  ↑ \(SystemStats.rate(stats.networkUp))")
                if let free = stats.diskFree, let total = stats.diskTotal {
                    LabeledContent("Disk", value: "\(SystemStats.bytes(UInt64(free))) free of \(SystemStats.bytes(UInt64(total)))")
                }
                if stats.history.count > 1 {
                    Chart(stats.history) { s in
                        LineMark(x: .value("Time", s.date), y: .value("%", s.cpu * 100), series: .value("Series", "CPU"))
                            .foregroundStyle(by: .value("Series", "CPU"))
                        if let gpu = s.gpu {
                            LineMark(x: .value("Time", s.date), y: .value("%", gpu * 100), series: .value("Series", "GPU"))
                                .foregroundStyle(by: .value("Series", "GPU"))
                        }
                        LineMark(x: .value("Time", s.date), y: .value("%", s.memory * 100), series: .value("Series", "Memory"))
                            .foregroundStyle(by: .value("Series", "Memory"))
                    }
                    .chartYScale(domain: 0...100)
                    .chartXAxis(.hidden)
                    .frame(height: 120)
                }
            }
            Section {
                LabeledContent("CPU temperature") {
                    Text(thermal.format(thermal.cpuTemperature)).monospacedDigit()
                        .foregroundStyle(thermal.isThrottling ? .orange : .primary)
                }
                LabeledContent("Thermal pressure") {
                    Text(thermal.pressureTitle).foregroundStyle(thermal.pressure == .nominal ? .primary : Color.orange)
                }
                if let limit = thermal.speedLimit { LabeledContent("CPU speed limit", value: "\(limit) %") }
                if let limit = thermal.schedulerLimit { LabeledContent("Scheduler limit", value: "\(limit) %") }
                if let cpus = thermal.availableCPUs { LabeledContent("Available CPUs", value: "\(cpus)") }
                if thermal.history.count > 1 {
                    Chart(thermal.history) { sample in
                        LineMark(x: .value("Time", sample.date), y: .value("°C", sample.celsius))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(thermal.isThrottling ? Color.orange : Color.accentColor)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxis(.hidden)
                    .frame(height: 110)
                }
            } footer: {
                Text("Like Hot: the text in the menu bar turns orange as soon as macOS reports thermal pressure (or, on Intel, limits the CPU speed under 60 %).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Options") {
                Toggle("Show the CPU temperature in the menu bar", isOn: $settings.thermalInMenuBar)
                Toggle("Show CPU usage in the menu bar", isOn: $settings.menuBarCPU)
                Toggle("Show memory usage in the menu bar", isOn: $settings.menuBarMemory)
                Toggle("Alert when thermal pressure gets serious", isOn: $settings.thermalAlert)
                Picker("Unit", selection: $settings.thermalFahrenheit) {
                    Text("°C").tag(false)
                    Text("°F").tag(true)
                }
                .pickerStyle(.segmented)
                Picker("Refresh every", selection: $settings.thermalInterval) {
                    ForEach([1.0, 2, 5, 10], id: \.self) { Text("\(Int($0)) s").tag($0) }
                }
                .onChange(of: settings.thermalInterval) { thermal.restartTimer() }
            }
            Section("All sensors") {
                if thermal.sensors.isEmpty {
                    Text("No temperature sensors found on this Mac.").foregroundStyle(.secondary)
                }
                ForEach(thermal.sensors) { sensor in
                    LabeledContent(sensor.name, value: thermal.format(sensor.celsius)).monospacedDigit()
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Corners

private struct CornersPane: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("Round the screen corners", isOn: $settings.cornersEnabled)
                LabeledContent("Radius") {
                    HStack {
                        Slider(value: $settings.cornerRadius, in: 2...40, step: 1)
                        Text("\(Int(settings.cornerRadius)) pt").monospacedDigit().frame(width: 44)
                    }
                }
                Picker("Shape", selection: $settings.cornerContinuous) {
                    Text("Circular").tag(false)
                    Text("Continuous").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Like Displaperture: small click-through masks at each corner, above the menu bar and full-screen apps.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Where") {
                Toggle("Top corners", isOn: $settings.cornersTop)
                Toggle("Bottom corners", isOn: $settings.cornersBottom)
                Picker("Displays", selection: $settings.cornerDisplays) {
                    ForEach(CornerDisplays.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Leave them out of screenshots", isOn: $settings.cornersHiddenInScreenshots)
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.cornersEnabled) { ScreenCorners.update() }
        .onChange(of: settings.cornerRadius) { ScreenCorners.update() }
        .onChange(of: settings.cornerContinuous) { ScreenCorners.update() }
        .onChange(of: settings.cornersTop) { ScreenCorners.update() }
        .onChange(of: settings.cornersBottom) { ScreenCorners.update() }
        .onChange(of: settings.cornerDisplays) { ScreenCorners.update() }
        .onChange(of: settings.cornersHiddenInScreenshots) { ScreenCorners.update() }
    }
}

// MARK: - HEIC

private struct HEICPane: View {
    @Bindable private var settings = AppSettings.shared
    @State private var targeted = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34, weight: .light))
                    Text("Drop HEIC images or folders here").font(.headline)
                    Text("The PNGs are saved next to the originals.").font(.caption).foregroundStyle(.secondary)
                    Button("Choose Files…") { HEICConverter.chooseAndConvert() }
                }
                .frame(maxWidth: .infinity, minHeight: 170)
                .background(targeted ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                    .foregroundStyle(targeted ? Color.accentColor : .secondary.opacity(0.5)))
                .dropDestination(for: URL.self) { urls, _ in
                    HEICConverter.convertAndReport(urls)
                    return true
                } isTargeted: { targeted = $0 }
            } footer: {
                Text("In Finder: right-click HEIC files or a folder → Services → Convert to PNG. Orientation, colour profile, full resolution and metadata are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Options") {
                Toggle("Move the originals to the Trash", isOn: $settings.heicTrashOriginals)
                Toggle("Show the PNGs in Finder when done", isOn: $settings.heicRevealInFinder)
            }
        }
        .formStyle(.grouped)
    }
}
