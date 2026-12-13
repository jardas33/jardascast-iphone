import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A TV we are connected to. Chromecast, DLNA and Roku all implement this so the remote is shared.
public protocol RemotePlayer: AnyObject {
    var deviceName: String { get }
    var state: PlaybackState { get }
    /// Called on a background queue whenever [state] changes.
    var onChange: ((PlaybackState) -> Void)? { get set }
    func load(_ item: MediaItem, url: String, startMs: Int64)
    func play()
    func pause()
    func stop()
    func seek(to ms: Int64)
    func setVolume(_ v: Float)
    func setMuted(_ m: Bool)
    var supportsSpeed: Bool { get }
    func setSpeed(_ rate: Float)
    /// False when the TV can only skip a little (Roku).
    var supportsSeek: Bool { get }
    func release()
}

/// Shared polling loop with "lost connection" handling.
class Poller {
    private var timer: DispatchSourceTimer?
    private let q: DispatchQueue
    var slow = false
    init(_ q: DispatchQueue) { self.q = q }
    func start(_ body: @escaping () -> Void) {
        stop()
        let t = DispatchSource.makeTimerSource(queue: q)
        var n = 0
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            n += 1
            if self?.slow == true && n % 4 != 0 { return } // slower polling in the background
            body()
        }
        t.resume()
        timer = t
    }
    func stop() { timer?.cancel(); timer = nil }
}

/// Plays on a DLNA TV (LG, Samsung, Sony…) or the Jardascast TV app.
public final class DlnaPlayer: RemotePlayer {
    public let renderer: DlnaRenderer
    public var deviceName: String { renderer.friendlyName }
    public var onChange: ((PlaybackState) -> Void)?
    public private(set) var state = PlaybackState() { didSet { if state != oldValue { let s = state; onChange?(s) } } }
    public var supportsSpeed: Bool { renderer.isJardascast }
    public var supportsSeek: Bool { true }
    public var subtitleStyle = 0
    public var subtitleScale: Float = 1
    /// Skip intro on our own TV app: OK twice in the first minutes jumps this far (0 = off).
    public var introSeconds = 0
    public var background: Bool { get { poller.slow } set { poller.slow = newValue } }

    /// Set when the phone sends an HLS stream as one continuous video: the TV only knows the time
    /// since [offsetMs] and can't seek in it, so seeking re-sends from the new spot.
    public struct Continuous { public let offsetMs: Int64; public let totalMs: Int64; public let reseek: (Int64) -> Void
        public init(offsetMs: Int64, totalMs: Int64, reseek: @escaping (Int64) -> Void) { self.offsetMs = offsetMs; self.totalMs = totalMs; self.reseek = reseek } }
    public var continuous: Continuous?

    private let q = DispatchQueue(label: "dlna")
    private lazy var poller = Poller(q)
    private var sawPlaying = false
    private var misses = 0

    public init(_ r: DlnaRenderer) { renderer = r }

    private func soap(_ url: String, _ service: String, _ action: String, _ args: String) throws -> String {
        let body = Dlna.envelope(service: service, action: action, args: args)
        let r = try Http.request(url, method: "POST", headers: [
            "Content-Type": "text/xml; charset=\"utf-8\"", "SOAPACTION": "\"\(service)#\(action)\"", "Connection": "close",
        ], body: Data(body.utf8), timeout: 8)
        if r.status >= 400 {
            throw Http.Failure(description: "\(action) failed (\(r.status)) \(Dlna.tag(r.text, "errorDescription") ?? "")".trimmed())
        }
        return r.text
    }
    private func avt(_ a: String, _ args: String = "") throws -> String { try soap(renderer.avTransportUrl, Dlna.avService, a, args) }
    private func rc(_ a: String, _ args: String) throws -> String? {
        guard let u = renderer.renderingControlUrl else { return nil }
        return try soap(u, Dlna.rcService, a, args)
    }

    public func load(_ item: MediaItem, url: String, startMs: Int64) {
        q.async { [self] in
            sawPlaying = false
            state = PlaybackState(status: .loading, item: item, volume: state.volume)
            do {
                _ = try? avt("Stop")
                let meta = Dlna.didl(item, url: url, renderer: renderer, subtitleStyle: subtitleStyle, subtitleScale: subtitleScale, introSeconds: introSeconds)
                _ = try avt("SetAVTransportURI", "<CurrentURI>\(Dlna.esc(url))</CurrentURI><CurrentURIMetaData>\(Dlna.esc(meta))</CurrentURIMetaData>")
                // Some TVs refuse Play while still opening the video: try again shortly.
                do { _ = try avt("Play", "<Speed>1</Speed>") } catch { Thread.sleep(forTimeInterval: 1.5); _ = try avt("Play", "<Speed>1</Speed>") }
                if startMs > 0 && continuous == nil { Thread.sleep(forTimeInterval: 1.5); _ = try? avt("Seek", "<Unit>REL_TIME</Unit><Target>\(Dlna.fmtTime(startMs))</Target>") }
                startPolling()
            } catch {
                let msg = "\(error)"
                let code = (error as? URLError)?.code
                let unreachable = [URLError.timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost].contains(where: { $0 == code }) || msg.contains("timed out")
                var s = state
                s.status = .error
                if unreachable && renderer.isJardascast { s.error = "The TV isn't answering. Open Jardascast on the TV, then try again." }
                else if unreachable { s.error = "The TV isn't answering. Check it's on and on the same Wi-Fi, then try again." }
                else if renderer.isJardascast { s.error = "The TV couldn't open this video: \(msg)" }
                else { s.error = "The TV refused this video: \(msg). MP4 links work best on TVs over DLNA." }
                state = s
            }
        }
    }

    private func startPolling() {
        poller.start { [weak self] in self?.pollOnce() }
    }

    private func pollOnce() {
        do {
            let info = try avt("GetTransportInfo")
            let pos = try avt("GetPositionInfo")
            let st = Dlna.tag(info, "CurrentTransportState")
            var s = state
            let nearEnd = s.durationMs <= 0 || s.durationMs - s.positionMs < 20_000
            let status = Dlna.status(transport: st, transportStatus: Dlna.tag(info, "CurrentTransportStatus"), sawPlaying: sawPlaying, nearEnd: nearEnd, prev: s.status)
            if status == .playing { sawPlaying = true }
            if status == .error && s.status != .error { s.error = "The TV couldn't play this video." }
            s.status = status
            let stopped = st == "STOPPED" || st == "NO_MEDIA_PRESENT"
            if !stopped {
                s.positionMs = Dlna.parseTime(Dlna.tag(pos, "RelTime")) + (continuous?.offsetMs ?? 0)
                if let c = continuous, c.totalMs > 0 { s.durationMs = c.totalMs } else { s.durationMs = Dlna.parseTime(Dlna.tag(pos, "TrackDuration")) }
            }
            if let v = try? rc("GetVolume", "<Channel>Master</Channel>"), let vol = Int(Dlna.tag(v, "CurrentVolume") ?? "") { s.volume = Float(vol) / 100 }
            if misses >= Dlna.lostAfter && s.error == Dlna.lost { s.error = nil }
            misses = 0
            state = s
        } catch {
            misses += 1
            if misses == Dlna.lostAfter { var s = state; s.error = Dlna.lost; state = s }
        }
    }

    public func play() { q.async { [self] in _ = try? avt("Play", "<Speed>\(renderer.isJardascast ? state.speed : 1)</Speed>") } }
    public func pause() { q.async { [self] in _ = try? avt("Pause") } }
    public func stop() { q.async { [self] in _ = try? avt("Stop"); sawPlaying = false; var s = state; s.status = .idle; state = s } }
    public func seek(to ms: Int64) {
        q.async { [self] in
            var s = state; s.positionMs = ms; state = s
            if let c = continuous { c.reseek(min(max(0, ms), max(0, c.totalMs - 5000))); return }
            _ = try? avt("Seek", "<Unit>REL_TIME</Unit><Target>\(Dlna.fmtTime(ms))</Target>")
        }
    }
    public func setVolume(_ v: Float) { q.async { [self] in var s = state; s.volume = v; state = s; _ = try? rc("SetVolume", "<Channel>Master</Channel><DesiredVolume>\(Int(v * 100))</DesiredVolume>") } }
    public func setMuted(_ m: Bool) { q.async { [self] in var s = state; s.muted = m; state = s; _ = try? rc("SetMute", "<Channel>Master</Channel><DesiredMute>\(m ? 1 : 0)</DesiredMute>") } }
    public func setSpeed(_ rate: Float) { q.async { [self] in var s = state; s.speed = rate; state = s; _ = try? avt("Play", "<Speed>\(rate)</Speed>") } }
    public func release() { poller.stop(); q.async { [self] in _ = try? avt("Stop") } }

    /// Our TV app's log, for "Report a problem".
    public func fetchTvLog() -> String? { try? Http.get(resolveURL("/log", base: renderer.location), timeout: 8).text }
}

/// Plays on a Roku with Roku's built-in "Play on Roku" (no install needed). Roku only allows
/// play/pause, a short jump back and stop from phones.
public final class RokuPlayer: RemotePlayer {
    public let base: String
    public let deviceName: String
    public var onChange: ((PlaybackState) -> Void)?
    public private(set) var state = PlaybackState(volume: 0.5) { didSet { if state != oldValue { let s = state; onChange?(s) } } }
    public var supportsSpeed: Bool { false }
    public var supportsSeek: Bool { false }
    public var background: Bool { get { poller.slow } set { poller.slow = newValue } }
    private let q = DispatchQueue(label: "roku")
    private lazy var poller = Poller(q)
    private var sawPlaying = false
    private var misses = 0
    private var lastVolume: Float = 0.5

    public init(base: String, name: String) { self.base = base; deviceName = name }

    private func post(_ path: String) throws {
        let r = try Http.request(base + path, method: "POST", body: Data(), timeout: 6)
        if r.status >= 300 { throw Http.Failure(description: "HTTP \(r.status)") }
    }

    public func load(_ item: MediaItem, url: String, startMs: Int64) {
        q.async { [self] in
            sawPlaying = false
            state = PlaybackState(status: .loading, item: item, volume: lastVolume)
            let qs = Roku.playQuery(item, url: url)
            let ok = (try? post("/input/\(Roku.playOnRoku)?\(qs)")) != nil || (try? post("/launch/\(Roku.playOnRoku)?\(qs)")) != nil
            if ok { poller.start { [weak self] in self?.pollOnce() } }
            else {
                var s = state; s.status = .error
                s.error = "The Roku refused this video. On the Roku: Settings > System > Advanced system settings > Control by mobile apps > Enabled."
                state = s
            }
        }
    }

    private func pollOnce() {
        guard let xml = try? Http.get(base + "/query/media-player", timeout: 4).text else {
            misses += 1
            if misses == Dlna.lostAfter { var s = state; s.error = Dlna.lost; state = s }
            return
        }
        let p = Roku.parsePlayer(xml)
        var s = state
        let stopped = p.state == "stop" || p.state == "close"
        switch p.state {
        case _ where p.error && !sawPlaying: s.status = .error; s.error = "The Roku couldn't play this video."
        case "play": s.status = .playing; sawPlaying = true
        case "pause": s.status = .paused
        case "buffer", "startup", "open": s.status = sawPlaying ? .buffering : .loading
        case "stop", "close":
            if s.status == .ended || s.status == .idle {}
            else if sawPlaying && (s.durationMs <= 0 || s.durationMs - s.positionMs < 20_000) { s.status = .ended }
            else if sawPlaying { s.status = .idle }
        default: break
        }
        if !stopped { s.positionMs = p.positionMs; if p.durationMs > 0 { s.durationMs = p.durationMs } }
        if misses >= Dlna.lostAfter && s.error == Dlna.lost { s.error = nil }
        misses = 0
        state = s
    }

    private func key(_ k: String) { q.async { [self] in try? post("/keypress/\(k)") } }
    public func play() { if state.status == .paused { key("Play") } }
    public func pause() { if state.status == .playing || state.status == .buffering { key("Play") } }
    public func stop() { poller.stop(); key("Back"); q.async { [self] in sawPlaying = false; var s = state; s.status = .idle; state = s } }
    public func seek(to ms: Int64) { let d = ms - state.positionMs; if d < 0 && d >= -30_000 { key("InstantReplay") } }
    public func setVolume(_ v: Float) {
        if v > lastVolume { key("VolumeUp") } else if v < lastVolume { key("VolumeDown") }
        lastVolume = v
        q.async { [self] in var s = state; s.volume = v; state = s }
    }
    public func setMuted(_ m: Bool) { key("VolumeMute"); q.async { [self] in var s = state; s.muted = m; state = s } }
    public func setSpeed(_ rate: Float) {}
    public func release() { poller.stop() }
}

/// Finding TVs without multicast: a unicast "M-SEARCH" to every address on the Wi-Fi.
public enum Discovery {
    /// DLNA renderers and Rokus that answered. Blocking (a few seconds).
    public static func sweep(localIP: String, seconds: Double = 3, onDlna: @escaping (DlnaRenderer) -> Void, onRoku: @escaping (String, String) -> Void) {
        let hosts = Udp.subnetHosts(of: localIP)
        var seen = Set<String>()
        let lock = NSLock()
        let group = DispatchGroup()
        let msgs = [Udp.mSearch("urn:schemas-upnp-org:device:MediaRenderer:1"), Udp.mSearch("roku:ecp")]
        for msg in msgs {
            group.enter()
            DispatchQueue.global().async {
                Udp.sweep(hosts: hosts, port: 1900, message: msg, seconds: seconds) { ip, reply in
                    guard let loc = Udp.location(reply) else { return }
                    lock.lock(); let fresh = seen.insert(loc).inserted; lock.unlock()
                    guard fresh else { return }
                    group.enter()
                    DispatchQueue.global().async {
                        defer { group.leave() }
                        if reply.containsCI("roku:ecp") {
                            let b = loc.removingSuffix("/")
                            let name = (try? Http.get(b + "/query/device-info", timeout: 3)).map { Roku.deviceName($0.text) } ?? "Roku"
                            onRoku(b, name)
                        } else if let r = describe(loc) { onDlna(r) }
                    }
                }
                group.leave()
            }
        }
        group.wait()
    }

    public static func describe(_ location: String) -> DlnaRenderer? {
        guard let r = try? Http.get(location, timeout: 4) else { return nil }
        return Dlna.parseDescription(r.text, location: location)
    }

    /// "Add TV by address": the Jardascast TV app, a Roku, or a DLNA TV on a common port.
    public static func probe(_ input: String) -> (dlna: DlnaRenderer?, roku: (String, String)?) {
        let host = input.trimmed().removingPrefix("http://").before("/").before(":")
        if host.isEmpty { return (nil, nil) }
        if let r = describe("http://\(host):49494/desc.xml") { return (r, nil) }
        let roku = "http://\(host):8060"
        if let r = try? Http.get(roku + "/query/device-info", timeout: 3) { return (nil, (roku, Roku.deviceName(r.text))) }
        // A unicast search straight at that address finds any other DLNA TV.
        var found: DlnaRenderer?
        Udp.sweep(hosts: [host], port: 1900, message: Udp.mSearch("urn:schemas-upnp-org:device:MediaRenderer:1"), seconds: 2) { _, reply in
            if found == nil, let loc = Udp.location(reply) { found = describe(loc) }
        }
        return (found, nil)
    }
}
