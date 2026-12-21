import AppKit
import SwiftUI

/// A Liquid Glass panel under the menu bar: output device, main volume and one slider per app.
/// Closes when you click anywhere else.
enum MixerPanel {
    private static var panel: NSPanel?
    private static var monitor: Any?

    static func toggle() { panel?.isVisible == true ? close() : show() }

    static func show() {
        AudioOutputs.shared.refresh()
        let p = panel ?? make()
        panel = p
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let x = min(max(NSEvent.mouseLocation.x - p.frame.width / 2, frame.minX + 8), frame.maxX - p.frame.width - 8)
            p.setFrameTopLeftPoint(NSPoint(x: x, y: frame.maxY - 6))
        }
        p.orderFrontRegardless()
        p.makeKey()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in close() }
    }

    static func close() {
        panel?.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func make() -> NSPanel {
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 420),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let glass = NSGlassEffectView()
        glass.cornerRadius = 22
        let host = NSHostingView(rootView: MixerView())
        host.sizingOptions = [.preferredContentSize]
        glass.contentView = host
        p.contentView = glass
        // Follow SwiftUI's height as apps come and go.
        host.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { _ in
            let top = p.frame.maxY
            let size = host.fittingSize
            p.setFrame(NSRect(x: p.frame.minX, y: top - size.height, width: 340, height: size.height), display: true)
        }
        return p
    }
}

private struct MixerView: View {
    private let outputs = AudioOutputs.shared
    private let mixer = VolumeMixer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sound").font(.headline)
                Spacer()
                Menu {
                    ForEach(outputs.devices) { device in
                        Button {
                            outputs.select(device)
                        } label: {
                            if device.id == outputs.defaultID { Label(device.name, systemImage: "checkmark") } else { Text(device.name) }
                        }
                    }
                } label: {
                    Label(outputs.current?.name ?? "Output", systemImage: "hifispeaker")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            HStack(spacing: 10) {
                Button { outputs.setMuted(!outputs.muted) } label: {
                    Image(systemName: outputs.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 22)
                }
                .buttonStyle(.plain)
                Slider(value: Binding(get: { Double(outputs.volume) }, set: { outputs.setVolume(Float($0)) }), in: 0...1)
                Text(SystemStats.percent(Double(outputs.volume))).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Divider()
            if mixer.apps.isEmpty {
                Text("No app is playing sound.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(mixer.apps) { app in
                AppRow(app: app)
            }
            if mixer.permissionProblem {
                Button {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                } label: {
                    Label("Allow System Audio Recording for Cool Tools to change app volumes.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.caption).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onExitCommand { MixerPanel.close() }
    }
}

private struct AppRow: View {
    let app: VolumeMixer.AudioApp
    private let mixer = VolumeMixer.shared

    var body: some View {
        let volume = mixer.volume(of: app)
        HStack(spacing: 10) {
            if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
            else { Image(systemName: "app").frame(width: 22) }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.callout).lineLimit(1).foregroundStyle(app.playing ? .primary : .secondary)
                Slider(value: Binding(get: { Double(volume) }, set: { mixer.setVolume(Float($0), for: app) }), in: 0...2)
                    .controlSize(.small)
            }
            Button { mixer.setVolume(volume == 0 ? 1 : 0, for: app) } label: {
                Text(volume == 0 ? "Muted" : SystemStats.percent(Double(volume)))
                    .monospacedDigit().frame(width: 52, alignment: .trailing)
                    .foregroundStyle(volume == 1 ? .secondary : volume > 1 ? Color.orange : .primary)
            }
            .buttonStyle(.plain)
            .help("Click to mute or reset")
        }
    }
}
