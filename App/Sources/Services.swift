import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import CommonCrypto
import JardasCore

/// Opens the next episode's page in a hidden, ad-blocked tab, lets its player start (muted, never
/// shown), grabs the video address, then closes the tab.
final class EpisodeFinder {
    private var tab: BrowserTab?
    private var timer: Timer?

    func resolve(_ pageUrl: String, _ cb: @escaping (MediaItem?, String?, String?) -> Void) {
        cancel()
        // Sites whose episode list works by clicking: open the page, then click that episode.
        let click = Episodes.clickTarget(pageUrl)
        let t = BrowserTab(url: click?.page ?? pageUrl, isPrivate: true, background: true)
        tab = t
        guard let wv = t.webView else { cb(nil, nil, nil); return }
        // Attached to the window (so the page runs normally) but invisible.
        wv.frame = CGRect(x: -2000, y: 0, width: 390, height: 700)
        wv.alpha = 0.01
        wv.isUserInteractionEnabled = false
        keyWindow()?.addSubview(wv)
        var started = Date()
        var firstSeen: Date?
        var clicked = click == nil, clicking = false, clickTries = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] tm in
            guard let self = self, self.tab === t else { tm.invalidate(); return }
            if !clicked {
                // Wait for the episode list, click the episode, then forget what the old one loaded.
                guard !clicking, t.progress >= 1 || Date().timeIntervalSince(started) > 8, let c = click else { return }
                clicking = true
                t.webView?.evaluateJavaScript(JS.click(c.n)) { ok, _ in
                    clicking = false
                    guard self.tab === t, !clicked else { return }
                    if (ok as? String) == "ok" {
                        clicked = true; started = Date(); firstSeen = nil
                        t.videos = []
                    } else {
                        clickTries += 1
                        if clickTries > 25 { tm.invalidate(); self.finish(t); cb(nil, nil, nil) }
                    }
                }
                return
            }
            if !t.videos.isEmpty && firstSeen == nil { firstSeen = Date() }
            // A few seconds after the first hit, the player has asked for its main playlist.
            let ready = firstSeen.map { Date().timeIntervalSince($0) > 4 } ?? false
            guard ready || Date().timeIntervalSince(started) > 45 else { return }
            tm.invalidate()
            guard var pick = VideoDetector.pickMain(t.videos) else { self.finish(t); cb(nil, nil, nil); return }
            pick.pageUrl = t.url
            t.findEpisodeInfo { next, prev, cur in
                pick.title = Episodes.niceTitle(t.title.isEmpty ? (hostOf(t.url) ?? t.url) : t.title, current: cur > 0 ? cur : (click?.n ?? 0))
                pick = t.withTimes(pick)
                self.finish(t)
                cb(pick, next == pageUrl ? nil : next, prev == pageUrl ? nil : prev)
            }
        }
    }

    private func finish(_ t: BrowserTab) {
        if tab === t { tab = nil }
        timer?.invalidate(); timer = nil
        t.destroy()
    }

    func cancel() { if let t = tab { finish(t) } }
}

func keyWindow() -> UIWindow? {
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
        ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.windows.first
}

/// While connected to a TV, plays silence so iOS keeps Jardascast running with the screen off
/// (remote buttons, lock-screen controls, sleep timer, next episode, the phone relay).
final class KeepAlive {
    static let shared = KeepAlive()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    func start() {
        guard engine == nil else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true)
        let e = AVAudioEngine(), p = AVAudioPlayerNode()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
        e.attach(p)
        e.connect(p, to: e.mainMixerNode, format: fmt)
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 22050) else { return }
        buf.frameLength = 22050 // one second of silence, looped
        p.scheduleBuffer(buf, at: nil, options: .loops)
        do { try e.start(); p.play(); engine = e; player = p } catch { NSLog("keepalive: \(error)") }
    }

    func stop() {
        player?.stop(); engine?.stop(); engine = nil; player = nil
    }
}

/// Lock-screen and Control Center controls for the TV.
final class NowPlaying {
    static let shared = NowPlaying()
    private weak var cast: CastManager?
    private var attached = false

    func attach(_ c: CastManager) {
        cast = c
        guard !attached else { return }
        attached = true
        let r = MPRemoteCommandCenter.shared()
        r.playCommand.addTarget { [weak self] _ in self?.cast?.player?.play(); return .success }
        r.pauseCommand.addTarget { [weak self] _ in self?.cast?.player?.pause(); return .success }
        r.togglePlayPauseCommand.addTarget { [weak self] _ in self?.cast?.togglePlay(); return .success }
        r.skipForwardCommand.preferredIntervals = [30]
        r.skipForwardCommand.addTarget { [weak self] _ in self?.cast?.skip(30); return .success }
        r.skipBackwardCommand.preferredIntervals = [10]
        r.skipBackwardCommand.addTarget { [weak self] _ in self?.cast?.skip(-10); return .success }
        r.nextTrackCommand.addTarget { [weak self] _ in
            guard let c = self?.cast else { return .commandFailed }
            if c.inPlaylist { c.skipPlaylist(1) } else { c.playNextEpisodeNow() }
            return .success
        }
        r.previousTrackCommand.addTarget { [weak self] _ in
            guard let c = self?.cast else { return .commandFailed }
            if c.inPlaylist { c.skipPlaylist(-1) } else { c.playPreviousEpisodeNow() }
            return .success
        }
        r.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let ev = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.cast?.player?.seek(to: Int64(ev.positionTime * 1000)); return .success
        }
    }

    func update(_ s: PlaybackState, device: String) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.item?.title ?? "Jardascast",
            MPMediaItemPropertyArtist: "On \(device)",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(s.positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: s.status == .playing ? Double(s.speed) : 0,
        ]
        if s.durationMs > 0 { info[MPMediaItemPropertyPlaybackDuration] = Double(s.durationMs) / 1000 }
        if s.item?.isLive == true { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = s.status == .playing ? .playing : s.status == .paused ? .paused : .stopped
    }

    func clear() { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
}

enum Crypto {
    /// Plugs CommonCrypto into the shared HLS code (encrypted streams for LG TVs and downloads).
    static func install() {
        AES128.decryptCBC = { key, iv, data in
            var out = Data(count: data.count + kCCBlockSizeAES128)
            var moved = 0
            let outCount = out.count
            let st = out.withUnsafeMutableBytes { o in
                data.withUnsafeBytes { d in key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, v.baseAddress, d.baseAddress, data.count, o.baseAddress, outCount, &moved)
                } } }
            }
            guard st == kCCSuccess else { return nil }
            out.removeSubrange(moved...)
            return out
        }
    }
}

/// How long until the free signing runs out (apps installed with a free Apple ID last 7 days).
enum Signing {
    static var expiry: Date? {
        guard let u = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let d = try? Data(contentsOf: u), let s = String(data: d, encoding: .isoLatin1),
              let start = s.range(of: "<plist"), let end = s.range(of: "</plist>") else { return nil }
        let plist = Data(s[start.lowerBound..<end.upperBound].utf8)
        let o = (try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any]
        return o?["ExpirationDate"] as? Date
    }

    static var daysLeft: Int? {
        guard let e = expiry else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: Date(), to: e).day ?? 0)
    }

    /// Opens SideStore to renew. Returns false when SideStore isn't installed.
    static func openSideStore(_ done: @escaping (Bool) -> Void) {
        for s in ["sidestore://", "altstore://"] {
            if let u = URL(string: s), UIApplication.shared.canOpenURL(u) { UIApplication.shared.open(u); done(true); return }
        }
        done(false)
    }
}
