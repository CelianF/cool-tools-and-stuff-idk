import AppKit
import Carbon.HIToolbox
import Charts
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable private var nav = SettingsNavigation.shared

    var body: some View {
        TabView(selection: $nav.tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) { GeneralPane() }
            Tab("Shortcuts", systemImage: "keyboard", value: .shortcuts) { ShortcutsPane() }
            Tab("Emoji", systemImage: "face.smiling", value: .emoji) { EmojiPane() }
            Tab("Caffeine", systemImage: "cup.and.saucer", value: .caffeine) { CaffeinePane() }
            Tab("Monitor", systemImage: "gauge.with.dots.needle.50percent", value: .monitor) { ThermalPane() }
            Tab("Audio", systemImage: "speaker.wave.2", value: .audio) { AudioPane() }
            Tab("Finder", systemImage: "folder", value: .finder) { HEICPane() }
            Tab("Shelf", systemImage: "tray", value: .shelf) { ShelfPane() }
            Tab("Corners", systemImage: "square.dashed", value: SettingsTab.corners) { CornersPane() }
        }
        .frame(width: 660, height: 540)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @Bindable private var settings = AppSettings.shared
    private let engine = KeyEngine.shared
    private let pill = ProtectionPill.shared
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
                Toggle("⌘Q quits Chrome and other Chromium browsers at once (no “hold ⌘Q”)", isOn: $settings.instantQuit)
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
                if !settings.showMenuBarIcon {
                    Text("Open Cool Tools again from Applications to get back here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Menu bar in full screen") {
                Toggle("Dim the text and icons", isOn: $settings.dimMenuBar)
                if settings.dimMenuBar {
                    LabeledContent("Amount") {
                        HStack {
                            Slider(value: $settings.dimMenuBarAmount, in: 0.1...0.7)
                            Text("\(Int((settings.dimMenuBarAmount * 100).rounded())) %").monospacedDigit().frame(width: 44)
                        }
                    }
                }
                Text("White on the black bar turns grey, and coloured icons get darker too. It needs the menu bar to stay visible: System Settings → Menu Bar → Automatically hide and show the menu bar → Never.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if #available(macOS 27.3, *) {
                Section("macOS privacy pill") {
                    Toggle("Hide it for ignored apps", isOn: Binding(get: { settings.hideProtectionPill }, set: { on in
                        if on { settings.hideProtectionPill = pill.enable() } else { settings.hideProtectionPill = false; pill.disable() }
                    }))
                    switch pill.status {
                    case .off: EmptyView()
                    case .hidden: Label("Hidden: only ignored apps are using this access", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .shown(let apps): Label("Shown because of \(apps.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case .needsAccess:
                        LabeledContent {
                            Button("Allow…") { _ = pill.enable() }
                        } label: {
                            Label("Cool Tools needs access to two macOS settings files", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    case .unsupported: Label("This version of macOS stores its menu bar list differently.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    if settings.hideProtectionPill {
                        ForEach(pill.apps) { app in
                            Toggle(isOn: Binding(get: { app.ignored }, set: { pill.setIgnored($0, app) })) {
                                HStack {
                                    Image(nsImage: app.path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .application))
                                        .resizable().frame(width: 24, height: 24)
                                    VStack(alignment: .leading) {
                                        Text(app.name)
                                        Text(app.id == Bundle.main.bundleIdentifier ? "This app" : app.verified ? "Verified" : "Not verified")
                                            .font(.caption).foregroundStyle(app.verified ? Color.secondary : .orange)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                            .help(app.path ?? app.id)
                        }
                    }
                    Text("The “System & App Protection Override” pill shows which apps can control your Mac or read the keyboard. Check the apps to ignore: the pill comes back while any other app uses this access. Verified apps (signed by Apple, from the App Store, or notarized by Apple) are checked to start with.")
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
                Toggle("Tap ⌘, then hold it: select text on screen like in a PDF, C to copy", isOn: $settings.screenTextHoldCommand)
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
                LabeledContent("Swap") {
                    Text(SystemStats.bytes(stats.swapUsed)).foregroundStyle(stats.swapUsed > 0 ? Color.orange : .primary)
                }
                LabeledContent("Network", value: "↓ \(SystemStats.rate(stats.networkDown))  ↑ \(SystemStats.rate(stats.networkUp))")
                if let free = stats.diskFree, let total = stats.diskTotal {
                    LabeledContent("Disk", value: "\(SystemStats.diskBytes(free)) free of \(SystemStats.diskBytes(total))")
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

// MARK: - Finder

private struct HEICPane: View {
    @Bindable private var settings = AppSettings.shared
    @State private var targeted = false
    @State private var extensionOn = FinderExtension.isEnabled

    var body: some View {
        Form {
            Section("Finder") {
                Toggle("⌘X then ⌘V moves files", isOn: $settings.finderCutPaste)
                LabeledContent("Right-click menu") {
                    if extensionOn {
                        Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Turn On…") {
                            FinderExtension.enable()
                            extensionOn = FinderExtension.isEnabled
                            if !extensionOn { FinderExtension.openSettings() }
                        }
                    }
                }
                Text("Right-click in a Finder window → New File, or on HEIC or WebP images → Convert to PNG.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            NewFileSection()
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34, weight: .light))
                    Text("Drop HEIC or WebP images, or folders, here").font(.headline)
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
            } header: {
                Text("HEIC and WebP to PNG")
            } footer: {
                Text("In Finder: right-click HEIC or WebP images → Convert to PNG (or a folder → Services → Convert to PNG); ⌘Z undoes it. Orientation, colour profile, full resolution and metadata are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Move the originals to the Trash", isOn: $settings.heicTrashOriginals)
                Toggle("Show the PNGs in Finder when done", isOn: $settings.heicRevealInFinder)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Audio

private struct AudioPane: View {
    private let outputs = AudioOutputs.shared
    private let mixer = VolumeMixer.shared
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Output") {
                Picker("Play sound through", selection: Binding(get: { outputs.defaultID }, set: { id in
                    if let d = outputs.devices.first(where: { $0.id == id }) { outputs.select(d) }
                })) {
                    ForEach(outputs.devices) { Text($0.name).tag($0.id) }
                }
                LabeledContent("Volume") {
                    Slider(value: Binding(get: { Double(outputs.volume) }, set: { outputs.setVolume(Float($0)) }), in: 0...1)
                }
            }
            Section {
                if mixer.apps.isEmpty { Text("No app is playing sound.").foregroundStyle(.secondary) }
                ForEach(mixer.apps) { app in
                    LabeledContent {
                        HStack {
                            Slider(value: Binding(get: { Double(mixer.volume(of: app)) }, set: { mixer.setVolume(Float($0), for: app) }), in: 0...2)
                            Text(SystemStats.percent(Double(mixer.volume(of: app)))).monospacedDigit().frame(width: 48, alignment: .trailing)
                        }
                    } label: {
                        Label {
                            Text(app.name)
                        } icon: {
                            if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                        }
                    }
                }
                if #available(macOS 27.3, *) {
                    Toggle("Open it from macOS’ Now Playing bubble", isOn: $settings.audioBubble)
                        .help("Click the bubble in the menu bar for the mixer, scroll on it for the volume. ⌥-click opens Apple’s player.")
                }
                Button("Reset All to 100 %") { mixer.resetAll() }.disabled(mixer.volumes.isEmpty)
                Button("Open Volume Mixer") { MixerPanel.show() }
            } header: {
                Text("Volume mixer")
            } footer: {
                Text("0–200 % per app, no audio driver. Apps at 100 % are left alone; others go through a Core Audio tap, which needs the System Audio Recording permission (asked the first time). Shortcuts for the mixer and for switching outputs are in Shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shelf

private struct ShelfPane: View {
    @Bindable private var settings = AppSettings.shared
    private let shelf = Shelf.shared

    var body: some View {
        Form {
            Section {
                Toggle("File shelf in the notch", isOn: $settings.shelfEnabled)
                    .onChange(of: settings.shelfEnabled) { shelf.update() }
                LabeledContent("On the shelf", value: "\(shelf.items.count) file\(shelf.items.count == 1 ? "" : "s"), \(shelf.clips.count) pasted")
                Button("Clear the Shelf") { shelf.clear() }.disabled(shelf.isEmpty)
            } footer: {
                Text("Drag files toward the notch: the shelf opens to take them. Hover the notch to see them again; drag one out and drop it somewhere and it leaves the shelf. Without a notch it sits at the top centre of the screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Ask for Touch ID before showing or copying a password", isOn: $settings.shelfSecretAuth)
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Pointer on the notch, ⌘V: what's on the clipboard goes on the shelf, without opening it. Text and images are kept encrypted on this Mac, with the key in your keychain. Passwords (from a password manager, or that look like one) show as dots and are cleared from the clipboard 90 s after you copy them. The shelf never shows in screenshots or screen sharing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct NewFileSection: View {
    @Bindable private var settings = AppSettings.shared
    @State private var custom = FinderNewFile.customTemplates

    var body: some View {
        Section {
            ForEach(FinderNewFile.builtIn) { template in
                Toggle(isOn: Binding(
                    get: { settings.newFileTypes.contains(template.ext) },
                    set: { on in
                        if on { settings.newFileTypes = FinderNewFile.builtIn.map(\.ext).filter { settings.newFileTypes.contains($0) || $0 == template.ext } }
                        else { settings.newFileTypes.removeAll { $0 == template.ext } }
                    })) {
                    Label {
                        HStack(spacing: 6) {
                            Text(template.name)
                            Text(".\(template.ext)").foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: template.ext) ?? .data))
                            .resizable().frame(width: 18, height: 18)
                    }
                }
            }
            ForEach(custom, id: \.self) { url in
                HStack {
                    Label {
                        Text(url.lastPathComponent)
                    } icon: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
                    }
                    Spacer()
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Button(role: .destructive) {
                        FinderNewFile.removeCustomTemplate(url)
                        custom = FinderNewFile.customTemplates
                    } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            Button("Add Your Own Template…") {
                FinderNewFile.addCustomTemplates()
                custom = FinderNewFile.customTemplates
            }
        } header: {
            Text("New File menu")
        } footer: {
            Text("Tick the types the right-click menu offers. Your own templates can be any file (a Word or Pages document, a project starter…): New File makes a copy of it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
