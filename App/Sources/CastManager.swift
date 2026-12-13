import Foundation
import Network
import UIKit
import JardasCore

enum CastDevice: Identifiable, Equatable {
    case chromecast(id: String, name: String, model: String?, endpoint: NWEndpoint)
    case dlna(DlnaRenderer)
    case roku(base: String, name: String)

    var id: String {
        switch self {
        case .chromecast(let id, _, _, _): return "cc:" + id
        case .dlna(let r): return r.location
        case .roku(let b, _): return b
        }
    }
    var name: String {
        switch self {
        case .chromecast(_, let n, _, _): return n
        case .dlna(let r): return r.friendlyName
        case .roku(_, let n): return n
        }
    }
    var kind: String {
        switch self {
        case .chromecast(_, _, let m, _): return m.map { "Chromecast · \($0)" } ?? "Chromecast"
        case .dlna(let r): return r.isJardascast ? "Jardascast on TV" : (r.manufacturer.map { "\($0) · DLNA" } ?? "Smart TV · DLNA")
        case .roku: return "Roku"
        }
    }
    var icon: String {
        switch self {
        case .chromecast: return "tv.and.mediabox"
        case .dlna(let r): return r.isJardascast ? "play.tv" : "tv"
        case .roku: return "appletvremote.gen4"
        }
    }
    static func == (a: CastDevice, b: CastDevice) -> Bool { a.id == b.id }
}

/// Finds TVs, connects to one, and sends videos to it. The screens only talk to this class.
final class CastManager: ObservableObject {
    static let shared = CastManager()
    private let store = Store.shared
    private let server = RelayServer.shared

    @Published private(set) var devices: [CastDevice] = []
    @Published private(set) var scanning = false
    @Published private(set) var player: RemotePlayer?
    @Published private(set) var state = PlaybackState()
    @Published private(set) var connecting: String?
    @Published var notice: String?
    @Published var nextPage: String?
    @Published var prevPage: String?
    @Published private(set) var upNext: MediaItem?
    @Published private(set) var findingNext = false
    /// Time to stop the TV, or .distantFuture = "at the end of this video".
    @Published private(set) var sleepAt: Date?

    private let bonjour = BonjourFinder()
    private var pending: (MediaItem, Int64)?
    private var playlistIndex: Int?
    private(set) var currentItem: MediaItem?
    private var triedRelayFallback = false
    private var refreshedFor: String?
    private var endHandledFor: String?
    private var playedCurrent = false
    private var playWhenFound = false
    private var upNextLinks: (String?, String?) = (nil, nil)
    private var sleepTimer: Timer?
    private var lastSave = Date.distantPast
    let resolver = EpisodeFinder()

    var inPlaylist: Bool { playlistIndex != nil }
    var nowPlaying: MediaItem? { currentItem }

    // MARK: discovery

    private func publish(_ d: CastDevice) {
        if let i = devices.firstIndex(of: d) { devices[i] = d } else { devices.append(d) }
        devices.sort { isLastTv($0) && !isLastTv($1) }
        // You tapped Cast on a video and your last TV just showed up: connect to it.
        if pending != nil, player == nil, connecting == nil, let first = devices.first, isLastTv(first) { connect(first) }
    }

    private func tvKey(_ d: CastDevice) -> String { "\(d.kind.components(separatedBy: " ").first ?? ""):\(d.name)" }
    func isLastTv(_ d: CastDevice) -> Bool { store.settings.lastTv == tvKey(d) }

    func startDiscovery() {
        bonjour.start(onCast: { [weak self] f in
            DispatchQueue.main.async { self?.publish(.chromecast(id: f.id, name: f.name, model: f.model, endpoint: f.endpoint)) }
        }, onTvApp: { [weak self] hostPort in
            DispatchQueue.global().async {
                if let r = Discovery.describe("http://\(hostPort)/desc.xml") { DispatchQueue.main.async { self?.publish(.dlna(r)) } }
            }
        })
        guard !scanning else { return }
        scanning = true
        let manual = store.settings.manualTvs
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for m in manual {
                let p = Discovery.probe(m)
                DispatchQueue.main.async {
                    if let r = p.dlna { self?.publish(.dlna(r)) }
                    if let k = p.roku { self?.publish(.roku(base: k.0, name: k.1)) }
                }
            }
            if let ip = Sock.localIPv4() {
                Discovery.sweep(localIP: ip, seconds: 3, onDlna: { r in DispatchQueue.main.async { self?.publish(.dlna(r)) } },
                                onRoku: { b, n in DispatchQueue.main.async { self?.publish(.roku(base: b, name: n)) } })
            }
            DispatchQueue.main.async { self?.scanning = false }
        }
    }

    func stopDiscovery() { bonjour.stop() }

    /// "Add TV by address". Returns its name, or nil when nothing answered there.
    func addTv(address: String, done: @escaping (String?) -> Void) {
        DispatchQueue.global().async {
            let p = Discovery.probe(address)
            DispatchQueue.main.async {
                if let r = p.dlna { self.publish(.dlna(r)) }
                if let k = p.roku { self.publish(.roku(base: k.0, name: k.1)) }
                let name = p.dlna?.friendlyName ?? p.roku?.1
                if name != nil && !self.store.settings.manualTvs.contains(address.trimmed()) { self.store.settings.manualTvs.append(address.trimmed()) }
                done(name)
            }
        }
    }

    // MARK: connection

    func connect(_ d: CastDevice) {
        if player != nil { disconnect() }
        store.settings.lastTv = tvKey(d)
        connecting = d.name
        let p: RemotePlayer
        switch d {
        case .chromecast(_, let name, _, let ep):
            let c = CastV2Player(name: name, transport: NWCastTransport(endpoint: ep))
            c.start()
            p = c
        case .dlna(let r): p = DlnaPlayer(r)
        case .roku(let b, let n): p = RokuPlayer(base: b, name: n)
        }
        setPlayer(p)
    }

    private func setPlayer(_ p: RemotePlayer) {
        connecting = nil
        player = p
        state = p.state
        p.onChange = { [weak self] s in DispatchQueue.main.async { self?.onState(s) } }
        KeepAlive.shared.start() // keeps the app running with the screen off: remote, sleep timer, next episode
        NowPlaying.shared.attach(self)
        if let (item, start) = pending { pending = nil; send(item, start) }
    }

    func disconnect() {
        setEpisodes(nil, nil)
        player?.onChange = nil
        if let c = player as? CastV2Player { c.stopApp() }
        player?.release()
        player = nil
        state = PlaybackState()
        connecting = nil
        playlistIndex = nil
        currentItem = nil
        KeepAlive.shared.stop()
        NowPlaying.shared.clear()
        server.stop() // nothing listens on the network unless we're casting
    }

    // MARK: playback

    /// False when no TV is connected yet (the screen opens the picker; we play once connected).
    @discardableResult
    func cast(_ item: MediaItem, startMs: Int64 = 0, fromPlaylist: Int? = nil) -> Bool {
        var start = startMs
        if start == 0 && !item.isLive {
            start = store.resumeFor(item)
            if start > 0 { notice = "Resuming at \(formatTime(start))" }
        }
        playlistIndex = fromPlaylist
        guard player != nil else { pending = (item, start); return false }
        send(item, start)
        return true
    }

    func cancelPending() { pending = nil }

    private func send(_ original: MediaItem, _ startMs: Int64, forceRelay: Bool = false) {
        guard let p = player else { return }
        server.maxQuality = store.settings.maxQuality
        currentItem = original
        endHandledFor = nil
        playedCurrent = false
        lastPlayDur = 0
        triedRelayFallback = forceRelay
        var item = original
        // TVs need subtitles as WebVTT with CORS, so they always come through the phone.
        if let s = original.subtitleUrl { item.subtitleUrl = server.subtitleUrl(s, headers: original.headers) }
        guard let url = playUrl(for: item, player: p, forceRelay: forceRelay) else { notice = "Your iPhone needs to be on Wi-Fi to cast this."; return }
        if !original.isSlide { store.addRecent(original) }
        if item.loveNote == nil, store.settings.loveMode, store.settings.loveNotes, Love.available {
            item.loveNote = Love.phrases.randomElement()
        }
        if !original.isSlide { LoveShow.shared.stop() }
        if let c = p as? CastV2Player { c.subtitleScale = store.settings.subtitleScale; c.subtitleStyle = store.settings.subtitleStyle }
        if let d = p as? DlnaPlayer {
            d.subtitleScale = store.settings.subtitleScale; d.subtitleStyle = store.settings.subtitleStyle; d.continuous = nil
            d.introSeconds = store.settings.skipIntro || item.introEndMs > 0 ? store.settings.introSeconds : 0
        }
        // Smart TVs (LG…) over DLNA: send HLS streams as one continuous video made on the phone.
        if let d = p as? DlnaPlayer, !d.renderer.isJardascast, !forceRelay, item.isHls, item.url.hasPrefix("http") {
            let maxQ = store.settings.maxQuality
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let media = try? HlsRemux.load(item.url, headers: item.headers, maxHeight: maxQ > 0 ? maxQ : nil)
                DispatchQueue.main.async {
                    guard let self = self, self.player === d, self.currentItem == original else { return }
                    guard let m = media, !m.segs.isEmpty else { d.load(item, url: url, startMs: startMs); return }
                    let i = Hls.indexAt(m, m.ended ? startMs : 0)
                    let offset = m.segs.prefix(i).reduce(0) { $0 + $1.durationMs }
                    guard let cUrl = self.server.continuousUrl(m, headers: item.headers, startMs: offset) else { d.load(item, url: url, startMs: startMs); return }
                    d.continuous = DlnaPlayer.Continuous(offsetMs: offset, totalMs: m.ended ? m.totalMs : 0) { [weak self] ms in
                        DispatchQueue.main.async { self?.send(original, ms) }
                    }
                    var tvItem = item
                    tvItem.mimeType = m.fmp4 ? "video/mp4" : "video/mp2t"
                    tvItem.isLive = !m.ended || item.isLive
                    d.load(tvItem, url: cUrl, startMs: offset)
                }
            }
            return
        }
        if let c = p as? CastV2Player, item.isHls {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let info = HlsRemux.probe(item.url, headers: item.headers)
                DispatchQueue.main.async {
                    guard self?.player === c else { return }
                    c.hlsSegmentFormat = info?.segmentFormat
                    var it2 = item
                    if info?.live == true { it2.isLive = true }
                    c.load(it2, url: url, startMs: startMs)
                }
            }
        } else {
            p.load(item, url: url, startMs: startMs)
        }
    }

    private func playUrl(for item: MediaItem, player p: RemotePlayer, forceRelay: Bool) -> String? {
        let u = item.url
        if u.hasPrefix("file://") || u.hasPrefix("/") {
            let path = u.hasPrefix("file://") ? (URL(string: u)?.path ?? u) : u
            return server.urlForFile(path, mime: item.mimeType)
        }
        let relay: Bool
        if forceRelay { relay = true }
        else {
            switch store.settings.relayMode {
            case 1: relay = true
            case 2: relay = false
            default:
                // Chromecast needs CORS for HLS/DASH, which many sites don't send; many TVs can't open
                // https over DLNA; our TV app fetches with the site's headers itself.
                if p is CastV2Player { relay = item.isStream || !item.headers.isEmpty && item.headers["Cookie"] != nil }
                else if let d = p as? DlnaPlayer { relay = !d.renderer.isJardascast && u.hasPrefix("https") }
                else { relay = p is RokuPlayer }
            }
        }
        return relay ? (server.relayUrl(u, headers: item.headers) ?? u) : u
    }

    // MARK: skip intro / credits

    static let introWindowMs: Int64 = 6 * 60_000
    static let doubleOkSec: TimeInterval = 3
    private var pausedAt = Date.distantPast
    private var lastStatus: PlayStatus?
    private var autoSkippedFor: String?
    private var lastPlayPos: Int64 = 0
    private var lastPlayDur: Int64 = 0

    /// Jumps past the opening song: the site's exact intro end when known, otherwise the length from Settings.
    func skipIntro() {
        guard let p = player else { return }
        let pos = p.state.positionMs
        let end = currentItem?.introEndMs ?? 0
        p.seek(to: end > pos ? end : pos + Int64(store.settings.introSeconds) * 1000)
        if p.state.status == .paused { p.play() }
        notice = "Skipped the intro"
    }

    /// True while "Skip intro" makes sense.
    func introWindow(_ s: PlaybackState) -> Bool {
        if s.item?.isLive == true || s.item?.isImage == true || s.durationMs <= 5 * 60_000 { return false }
        if let it = currentItem, it.introEndMs > 0 {
            // Known intro (from the site): offer it around the intro, even without the setting.
            return s.positionMs >= max(1, it.introStartMs - 15_000) && s.positionMs <= it.introEndMs - 3_000
        }
        return store.settings.skipIntro && s.positionMs >= 1 && s.positionMs <= Self.introWindowMs
    }

    /// Any TV remote: OK pauses, OK again resumes. Doing that quickly in the first minutes = skip the intro.
    /// (Our own TV app does this by itself.)
    private func watchDoubleOk(_ s: PlaybackState) {
        let prev = lastStatus
        lastStatus = s.status
        if !store.settings.skipIntro { return }
        if let d = player as? DlnaPlayer, d.renderer.isJardascast { return }
        if s.status == .paused && prev == .playing { pausedAt = Date() }
        if s.status == .playing && prev == .paused && Date().timeIntervalSince(pausedAt) < Self.doubleOkSec && introWindow(s) {
            pausedAt = .distantPast
            skipIntro()
        }
    }

    private func onState(_ raw: PlaybackState) {
        var s = raw
        // Some TVs go idle (or report an error) in the last seconds instead of "finished": count that as the end.
        if s.status == .playing && s.durationMs > 0 { lastPlayPos = s.positionMs; lastPlayDur = s.durationMs }
        if (s.status == .idle || s.status == .error) && playedCurrent && currentItem?.isLive == false && currentItem?.isSlide == false &&
            lastPlayDur > 60_000 && (0...10_000).contains(lastPlayDur - lastPlayPos) {
            lastPlayDur = 0
            s.status = .ended
            s.positionMs = s.durationMs > 0 ? s.durationMs : lastPlayPos
        }
        watchDoubleOk(s)
        if let it = currentItem, !it.isSlide {
            // End credits (the site said where they start): go straight to the next episode.
            if store.settings.skipCredits && store.settings.autoNextEpisode && it.outroStartMs > 0 && playlistIndex == nil &&
                s.status == .playing && s.positionMs >= it.outroStartMs && Double(it.outroStartMs) > Double(s.durationMs) * 0.6 &&
                nextPage != nil && endHandledFor != it.url {
                state = s
                endHandledFor = it.url
                store.clearPosition(it)
                if upNext != nil { playUpNext() } else { playWhenFound = true; notice = "Skipping the credits…"; findNext() }
                return
            }
            // Skip by itself when the site told us exactly where the intro is (if turned on).
            if store.settings.autoSkipIntro && it.introEndMs > 0 && s.status == .playing && autoSkippedFor != it.url &&
                s.positionMs >= it.introStartMs && s.positionMs <= it.introEndMs - 3_000 {
                autoSkippedFor = it.url
                skipIntro()
            }
        }
        state = s
        NowPlaying.shared.update(s, device: player?.deviceName ?? "")
        let item = currentItem
        if s.status == .playing && (s.item == nil || s.item?.url == item?.url || s.item?.title == item?.title) { playedCurrent = true }
        if let it = item, !it.isLive, !it.isSlide, s.status == .playing, Date().timeIntervalSince(lastSave) > 10 {
            lastSave = Date()
            store.savePosition(it, ms: s.positionMs, duration: s.durationMs)
        }
        if let it = item, s.status == .ended, !it.isSlide { store.clearPosition(it) }
        if item?.isSlide == true { return }
        // Look up the next episode in the last 2 minutes, so it starts right away.
        if let it = item, store.settings.autoNextEpisode, playlistIndex == nil, s.status == .playing, !it.isLive,
           s.durationMs > 0, s.durationMs - s.positionMs < 120_000, upNext == nil { findNext() }
        switch s.status {
        case .error:
            guard let it = item else { return }
            if !triedRelayFallback && store.settings.relayMode == 0 && it.url.hasPrefix("http") {
                notice = "Retrying through your iPhone…"
                send(it, 0, forceRelay: true)
            } else if refreshedFor != it.url, let page = it.pageUrl, page.hasPrefix("http") {
                // Saved links from streaming sites expire. Get a fresh one from the same page.
                refreshedFor = it.url
                let resume = store.resumeFor(it)
                notice = "That link expired. Getting a fresh one from the page…"
                resolver.resolve(page) { [weak self] found, _, _ in
                    guard let self = self else { return }
                    guard var fresh = found else { self.notice = s.error ?? "Couldn't play this video."; return }
                    fresh.title = it.title; fresh.subtitleUrl = it.subtitleUrl; fresh.pageUrl = page
                    self.refreshedFor = fresh.url
                    self.send(fresh, resume)
                }
            } else if let e = s.error { notice = e }
        case .ended:
            guard playedCurrent, let it = item, endHandledFor != it.url else { return }
            endHandledFor = it.url
            if sleepAt == .distantFuture { sleepAt = nil; playlistIndex = nil; notice = "Sleep timer: finished"; return }
            if playlistIndex == nil && store.settings.autoNextEpisode && nextPage != nil {
                if upNext != nil { playUpNext() } else { playWhenFound = true; notice = "Finding the next episode…"; findNext() }
                return
            }
            if let i = playlistIndex {
                guard let next = store.playlist[safe: i + 1] else { playlistIndex = nil; return }
                playlistIndex = i + 1
                send(next, 0)
            }
        default: break
        }
    }

    // MARK: next / previous episode

    func setEpisodes(_ next: String?, _ prev: String?) {
        resolver.cancel(); findingNext = false; playWhenFound = false
        upNext = nil; upNextLinks = (nil, nil)
        nextPage = next; prevPage = prev
    }

    private func findNext() {
        guard let page = nextPage, !findingNext else { return }
        findingNext = true
        let from = currentItem?.pageUrl
        resolver.resolve(page) { [weak self] found, after, before in
            guard let self = self else { return }
            self.findingNext = false
            guard let f = found else {
                if self.playWhenFound { self.notice = "Couldn't find the next episode's video. Open it on the site and tap Cast." }
                self.playWhenFound = false; self.nextPage = nil
                return
            }
            self.upNext = f; self.upNextLinks = (after, before ?? from)
            if self.playWhenFound { self.playWhenFound = false; self.playUpNext() }
        }
    }

    private func playUpNext() {
        guard let n = upNext else { return }
        upNext = nil
        nextPage = upNextLinks.0; prevPage = upNextLinks.1; upNextLinks = (nil, nil)
        notice = "Playing next: \(n.title)"
        cast(n, startMs: 0)
    }

    func playNextEpisodeNow() {
        if upNext != nil { playUpNext(); return }
        guard nextPage != nil else { return }
        playWhenFound = true
        notice = "Finding the next episode…"
        findNext()
    }

    func playPreviousEpisodeNow() {
        guard let page = prevPage else { return }
        resolver.cancel(); playWhenFound = false; upNext = nil
        findingNext = true
        notice = "Finding the previous episode…"
        let from = currentItem?.pageUrl
        resolver.resolve(page) { [weak self] found, after, before in
            guard let self = self else { return }
            self.findingNext = false
            guard let f = found else { self.notice = "Couldn't find the previous episode's video."; return }
            self.nextPage = after ?? from; self.prevPage = before
            self.notice = "Playing: \(f.title)"
            self.cast(f, startMs: 0)
        }
    }

    // MARK: playlist

    func playPlaylist(from: Int = 0) {
        guard let item = store.playlist[safe: from] else { return }
        if !cast(item, startMs: 0, fromPlaylist: from) { playlistIndex = from }
    }

    func skipPlaylist(_ delta: Int) {
        guard let i = playlistIndex, let next = store.playlist[safe: i + delta] else { return }
        playlistIndex = i + delta
        send(next, 0)
    }

    /// Re-sends the current video at the same spot (after changing subtitle timing or style).
    func recastHere() {
        guard let item = currentItem else { return }
        send(item, state.positionMs)
    }

    // MARK: sleep timer

    func setSleepTimer(minutes: Int?) {
        sleepTimer?.invalidate(); sleepTimer = nil
        guard let m = minutes else { sleepAt = nil; return }
        if m < 0 { sleepAt = .distantFuture; return }
        let at = Date().addingTimeInterval(Double(m) * 60)
        sleepAt = at
        sleepTimer = Timer.scheduledTimer(withTimeInterval: at.timeIntervalSinceNow, repeats: false) { [weak self] _ in self?.sleepNow() }
    }

    private func sleepNow() {
        sleepAt = nil
        playlistIndex = nil
        if let p = player, let it = currentItem, !it.isSlide { store.savePosition(it, ms: p.state.positionMs, duration: p.state.durationMs); p.stop() }
        notice = "Sleep timer: stopped the TV"
    }

    // MARK: remote buttons

    func togglePlay() { guard let p = player else { return }; state.status == .playing || state.status == .buffering ? p.pause() : p.play() }
    func skip(_ seconds: Int64) {
        guard let p = player else { return }
        let target = max(0, state.positionMs + seconds * 1000)
        p.seek(to: state.durationMs > 0 ? min(target, state.durationMs - 1000) : target)
    }

    /// Slower polling while the app is in the background (saves battery).
    func setBackground(_ bg: Bool) {
        (player as? DlnaPlayer)?.background = bg
        (player as? RokuPlayer)?.background = bg
    }
}
