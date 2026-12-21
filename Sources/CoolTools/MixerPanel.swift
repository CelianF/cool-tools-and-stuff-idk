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

/// One row per app that plays (or just paused): icon, name, play/pause, and its volume 0–200 %.
private struct MixerView: View {
    private let mixer = VolumeMixer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if mixer.apps.isEmpty {
                Label("No app is playing sound", systemImage: "speaker.slash")
                    .foregroundStyle(.secondary).font(.callout)
                    .frame(maxWidth: .infinity)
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
                else { Image(systemName: "app").frame(width: 28) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(app.playing ? "Playing" : "Paused").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { mixer.togglePlayback(of: app) } label: {
                    Image(systemName: app.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                        .background(.primary.opacity(0.1), in: .circle)
                }
                .buttonStyle(.plain)
                .help(app.playing ? "Pause" : "Play")
            }
            HStack(spacing: 8) {
                Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                    .font(.caption).foregroundStyle(.secondary).frame(width: 14)
                Slider(value: Binding(get: { Double(volume) }, set: { mixer.setVolume(Float($0), for: app) }), in: 0...2)
                    .controlSize(.small)
                Text(SystemStats.percent(Double(volume)))
                    .font(.caption).monospacedDigit().frame(width: 40, alignment: .trailing)
                    .foregroundStyle(volume > 1 ? Color.orange : .secondary)
            }
        }
    }
}
