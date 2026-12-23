import AppKit
import Observation

/// What macOS says is playing: title, artist and position, with Music's cover or else the app's icon. macOS follows one player at a time.
/// MediaRemote only answers Apple's own programs, so `osascript` asks; only while the mixer is open.
@Observable
final class NowPlaying {
    static let shared = NowPlaying()

    struct Track: Equatable {
        let title: String, artist: String, app: String, bundleID: String
        let duration: Double, elapsed: Double, rate: Double, at: Date
        func position(at date: Date) -> Double { min(max(elapsed + date.timeIntervalSince(at) * rate, 0), duration) }
    }

    private(set) var track: Track?
    private(set) var cover: NSImage?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var coverOf = ""
    @ObservationIgnored private var coverTries = 0

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func next() { skip(17) }      // NX_KEYTYPE_NEXT
    func previous() { skip(18) }  // NX_KEYTYPE_PREVIOUS
    func playPause() { skip(16) } // NX_KEYTYPE_PLAY
    private func skip(_ key: Int32) {
        MediaKey.post(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refresh() }
    }

    private struct Answer: Decodable {
        var title: String?, artist: String?, app: String?, bundleID: String?
        var duration: Double?, elapsed: Double?, rate: Double?, at: Double?
    }

    private func refresh() {
        guard !asking else { return }
        asking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = Self.ask()
            DispatchQueue.main.async {
                self.asking = false
                guard let answer, let title = answer.title, !title.isEmpty else {
                    self.track = nil; self.cover = nil; self.coverOf = ""
                    return
                }
                let track = Track(title: title, artist: answer.artist ?? "", app: answer.app ?? "", bundleID: answer.bundleID ?? "",
                                  duration: answer.duration ?? 0, elapsed: answer.elapsed ?? 0, rate: answer.rate ?? 0,
                                  at: answer.at.map { Date(timeIntervalSince1970: $0) } ?? Date())
                self.track = track
                self.loadCover(of: track)
            }
        }
    }

    private func loadCover(of track: Track) {
        let key = track.title + "\n" + track.artist
        if key != coverOf {
            coverOf = key
            coverTries = 0
            cover = NSWorkspace.shared.urlForApplication(withBundleIdentifier: track.bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
        // macOS no longer hands out the cover. Music does, sometimes a moment after the title.
        guard track.bundleID == "com.apple.Music", coverTries < 3 else { return }
        coverTries += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let script = "tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track"
            guard let data = NSAppleScript(source: script)?.executeAndReturnError(nil).data, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                guard self.coverOf == key else { return }
                self.cover = image
                self.coverTries = 3
            }
        }
    }

    private static func ask() -> Answer? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", script]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try? JSONDecoder().decode(Answer.self, from: data)
    }

    private static let script = """
    ObjC.import('Foundation');
    function run() {
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
      const R = $.NSClassFromString('MRNowPlayingRequest'), o = {};
      const s = v => { const x = ObjC.unwrap(v); return x === undefined ? null : x; };
      try { const c = R.localNowPlayingPlayerPath.client; o.app = s(c.displayName); o.bundleID = s(c.bundleIdentifier); } catch (e) {}
      try {
        const i = R.localNowPlayingItem.nowPlayingInfo, k = n => i.valueForKey('kMRMediaRemoteNowPlayingInfo' + n);
        o.title = s(k('Title')); o.artist = s(k('Artist')); o.duration = s(k('Duration')); o.elapsed = s(k('ElapsedTime')); o.rate = s(k('PlaybackRate'));
        const t = k('Timestamp'); if (t && t.js !== undefined) o.at = t.timeIntervalSince1970;
      } catch (e) {}
      return JSON.stringify(o);
    }
    """
}
