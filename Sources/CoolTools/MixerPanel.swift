import AppKit
import SwiftUI

/// A Liquid Glass panel under the menu bar: the current track and one volume slider per app.
/// Closes when you click anywhere else.
enum MixerPanel {
    private static var panel: NSPanel?
    private static var monitor: Any?

    /// `bubble`: macOS' Now Playing bubble, in CGEvent coordinates; the panel opens under it.
    static func toggle(under bubble: CGRect? = nil) { panel?.isVisible == true ? close() : show(under: bubble) }

    static func show(under bubble: CGRect? = nil) {
        AudioOutputs.shared.refresh()
        let p = panel ?? make()
        panel = p
        NowPlaying.shared.start()
        let middle = bubble?.midX ?? NSEvent.mouseLocation.x
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let x = min(max(middle - p.frame.width / 2, frame.minX + 8), frame.maxX - p.frame.width - 8)
            p.setFrameTopLeftPoint(NSPoint(x: x, y: frame.maxY - 6))
        }
        p.orderFrontRegardless()
        p.makeKey()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in close() }
    }

    static func close() {
        panel?.orderOut(nil)
        NowPlaying.shared.stop()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Follows SwiftUI's height as the track and apps come and go; the top edge stays where it is.
    fileprivate static func fit(height: CGFloat) {
        guard let p = panel, height > 0, abs(p.frame.height - height) > 0.5 else { return }
        p.setFrame(NSRect(x: p.frame.minX, y: p.frame.maxY - height, width: 340, height: height), display: true)
        p.invalidateShadow()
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
        host.sizingOptions = []
        glass.contentView = host
        p.contentView = glass
        roundFrame(of: p, radius: 22)
        return p
    }
}

/// The track macOS says is playing: cover, title, artist, position, previous / play / next.
private struct TrackView: View {
    let track: NowPlaying.Track
    private let now = NowPlaying.shared

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Group {
                    if let cover = now.cover { Image(nsImage: cover).resizable().scaledToFill() }
                    else { Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity).background(.primary.opacity(0.08)) }
                }
                .frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.headline).lineLimit(1)
                    if !track.artist.isEmpty { Text(track.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            if track.duration > 0 {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let position = track.position(at: context.date)
                    HStack(spacing: 8) {
                        Text(Self.time(position)).frame(width: 40, alignment: .leading)
                        ProgressView(value: position, total: track.duration).controlSize(.small)
                        Text(Self.time(track.duration)).frame(width: 40, alignment: .trailing)
                    }
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 26) {
                button("backward.fill", "Previous") { now.previous() }
                button(track.rate > 0 ? "pause.fill" : "play.fill", track.rate > 0 ? "Pause" : "Play") { now.playPause() }
                button("forward.fill", "Next") { now.next() }
            }
        }
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).help(help)
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// One row per app that plays (or just paused): icon, name, play/pause, and its volume 0–200 %.
private struct MixerView: View {
    private let mixer = VolumeMixer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let track = NowPlaying.shared.track {
                TrackView(track: track)
                Divider()
            }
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
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            DispatchQueue.main.async { MixerPanel.fit(height: height) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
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
