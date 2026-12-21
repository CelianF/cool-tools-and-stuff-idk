import AppKit
import Observation
import SwiftUI

/// The menu bar item. An AppKit NSMenu rather than SwiftUI's MenuBarExtra: the menu is built once
/// each time it opens (so rows don't move under the pointer while values refresh), and it can hold
/// real controls, like the mixer rows with their slider and play/pause button.
final class StatusMenu: NSObject, NSMenuDelegate {
    static let shared = StatusMenu()

    private var item: NSStatusItem?
    private let menu = NSMenu()

    private var settings: AppSettings { .shared }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
        observe()
    }

    // MARK: Menu bar icon

    /// Redraws the icon (and shows or hides the item) whenever what it depends on changes.
    private func observe() {
        withObservationTracking {
            updateButton()
        } onChange: {
            DispatchQueue.main.async { StatusMenu.shared.observe() }
        }
    }

    private func updateButton() {
        let caffeine = Caffeine.shared, thermal = Thermal.shared, stats = SystemStats.shared
        var parts: [String] = []
        if settings.thermalInMenuBar { parts.append(thermal.format(thermal.cpuTemperature)) }
        if settings.menuBarCPU { parts.append("CPU \(Int((stats.cpu * 100).rounded()))%") }
        if settings.menuBarMemory { parts.append("RAM \(Int((stats.memoryFraction * 100).rounded()))%") }
        item?.isVisible = settings.showMenuBarIcon
        item?.button?.image = MenuBarIcon.image(awake: caffeine.isActive,
                                                text: parts.isEmpty ? nil : parts.joined(separator: "  "),
                                                hot: thermal.isThrottling)
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        AudioOutputs.shared.refresh()
        menu.removeAllItems()
        let caffeine = Caffeine.shared, thermal = Thermal.shared, stats = SystemStats.shared

        let caf = add("Caffeinate", #selector(toggleCaffeine))
        caf.state = caffeine.manual ? .on : .off
        if caffeine.isActive { addInfo(caffeine.manual ? "Awake (manual)" : "Awake (Caps Lock)") }
        menu.addItem(.separator())

        add("Temperature \(thermal.format(thermal.cpuTemperature)) · Thermal pressure \(thermal.pressureTitle)", #selector(openMonitor))
        add("CPU \(SystemStats.percent(stats.cpu)) · GPU \(SystemStats.percent(stats.gpu))", #selector(openCPU))
        let swapping = stats.swapUsed > 0
        let memory = add("Memory \(SystemStats.bytes(stats.memoryUsed)) of \(SystemStats.bytes(stats.memoryTotal)) · Pressure \(SystemStats.percent(stats.memoryPressure))", #selector(openMemory))
        if swapping {
            memory.image = MenuDot.orange
            add("Swap \(SystemStats.bytes(stats.swapUsed))", #selector(openMemory)).image = MenuDot.orange
        }
        add("Network ↓ \(SystemStats.rate(stats.networkDown)) ↑ \(SystemStats.rate(stats.networkUp))", #selector(openNetwork))
        if let free = stats.diskFree { add("Disk \(SystemStats.diskBytes(free)) free", #selector(openStorage)) }
        if let limit = thermal.speedLimit { add("CPU speed limit \(limit) % · \(thermal.availableCPUs ?? 0) CPUs", #selector(openMonitor)) }
        menu.addItem(.separator())

        // Output devices, then one row per app that plays: name, play/pause, volume.
        let outputs = AudioOutputs.shared
        let output = NSMenuItem(title: "Output: \(outputs.current?.name ?? "—")", action: nil, keyEquivalent: "")
        let devices = NSMenu()
        for device in outputs.devices {
            let d = NSMenuItem(title: device.name, action: #selector(selectOutput(_:)), keyEquivalent: "")
            d.target = self
            d.representedObject = device.uid
            d.state = device.id == outputs.defaultID ? .on : .off
            devices.addItem(d)
        }
        output.submenu = devices
        menu.addItem(output)
        let apps = VolumeMixer.shared.apps
        if apps.isEmpty {
            addInfo("No app is playing sound")
        } else {
            for app in apps { menu.addItem(viewItem(MenuMixerRow(bundleID: app.bundleID))) }
        }
        menu.addItem(.separator())

        add("Settings…", #selector(openSettings), key: ",")
        add("Quit Cool Tools", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        menu.addItem(i)
        return i
    }

    private func addInfo(_ title: String) {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        menu.addItem(i)
    }

    private func viewItem<V: View>(_ view: V) -> NSMenuItem {
        let host = NSHostingView(rootView: view.frame(width: 300))
        host.frame.size = host.fittingSize
        let i = NSMenuItem()
        i.view = host
        return i
    }

    // MARK: Actions

    @objc private func toggleCaffeine() { Caffeine.shared.toggleManual() }
    @objc private func openMonitor() { DispatchQueue.main.async { SettingsWindow.show(tab: .monitor) } }
    @objc private func openCPU() { ActivityMonitor.open(.cpu) }
    @objc private func openMemory() { ActivityMonitor.open(.memory) }
    @objc private func openNetwork() { ActivityMonitor.open(.network) }
    @objc private func openStorage() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!) }
    @objc private func openSettings() { DispatchQueue.main.async { SettingsWindow.show(tab: nil) } }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func selectOutput(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String,
              let device = AudioOutputs.shared.devices.first(where: { $0.uid == uid }) else { return }
        AudioOutputs.shared.select(device)
    }
}

/// A mixer row inside the menu, laid out like the system's Sound menu: icon, name and state,
/// play/pause, then the app's volume slider. Looks the app up by bundle ID so it follows live state.
private struct MenuMixerRow: View {
    let bundleID: String
    private let mixer = VolumeMixer.shared

    var body: some View {
        if let app = mixer.apps.first(where: { $0.bundleID == bundleID }) {
            let volume = mixer.volume(of: app)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 20, height: 20) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(app.playing ? "Playing" : "Paused").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { mixer.togglePlayback(of: app) } label: {
                        Image(systemName: app.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .background(.primary.opacity(0.1), in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 6) {
                    Slider(value: Binding(get: { Double(volume) }, set: { mixer.setVolume(Float($0), for: app) }), in: 0...2)
                        .controlSize(.small)
                    Text(SystemStats.percent(Double(volume)))
                        .font(.system(size: 11)).monospacedDigit().frame(width: 38, alignment: .trailing)
                        .foregroundStyle(volume > 1 ? Color.orange : .secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
        }
    }
}
