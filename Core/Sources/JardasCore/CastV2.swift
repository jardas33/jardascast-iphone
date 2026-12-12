import Foundation

/// Google Cast (Chromecast) protocol, spoken directly: TLS to port 8009, protobuf-framed messages
/// carrying JSON. Uses Google's Default Media Receiver, like the Android app.
public enum CastProto {
    public struct Message: Equatable {
        public var source: String
        public var destination: String
        public var namespace: String
        public var payload: String
        public init(source: String, destination: String, namespace: String, payload: String) {
            self.source = source; self.destination = destination; self.namespace = namespace; self.payload = payload
        }
    }

    static func varint(_ v: UInt64) -> [UInt8] {
        var out: [UInt8] = [], x = v
        repeat { var b = UInt8(x & 0x7f); x >>= 7; if x != 0 { b |= 0x80 }; out.append(b) } while x != 0
        return out
    }

    static func field(_ n: UInt64, _ s: String) -> [UInt8] {
        let b = Array(s.utf8)
        return varint(n << 3 | 2) + varint(UInt64(b.count)) + b
    }

    /// One framed message (4-byte big-endian length + protobuf CastMessage).
    public static func encode(_ m: Message) -> Data {
        var body: [UInt8] = []
        body += varint(1 << 3) + varint(0)          // protocol_version = CASTV2_1_0
        body += field(2, m.source)
        body += field(3, m.destination)
        body += field(4, m.namespace)
        body += varint(5 << 3) + varint(0)          // payload_type = STRING
        body += field(6, m.payload)
        let n = UInt32(body.count)
        return Data([UInt8(n >> 24), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] + body)
    }

    public static func decodeBody(_ b: [UInt8]) -> Message? {
        var i = 0
        func readVarint() -> UInt64? {
            var r: UInt64 = 0, shift: UInt64 = 0
            while i < b.count {
                let x = b[i]; i += 1
                r |= UInt64(x & 0x7f) << shift
                if x & 0x80 == 0 { return r }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        var m = Message(source: "", destination: "", namespace: "", payload: "")
        while i < b.count {
            guard let key = readVarint() else { return nil }
            let field = key >> 3, wire = key & 7
            switch wire {
            case 0: guard readVarint() != nil else { return nil }
            case 2:
                guard let len = readVarint(), i + Int(len) <= b.count else { return nil }
                let s = String(decoding: b[i..<i + Int(len)], as: UTF8.self)
                i += Int(len)
                switch field { case 2: m.source = s; case 3: m.destination = s; case 4: m.namespace = s; case 6: m.payload = s; default: break }
            case 5: i += 4
            case 1: i += 8
            default: return nil
            }
        }
        return m
    }

    /// Splits a byte stream into messages; leaves an unfinished tail in [buffer].
    public static func drain(_ buffer: inout Data) -> [Message] {
        var out: [Message] = []
        while buffer.count >= 4 {
            let b = [UInt8](buffer.prefix(4))
            let n = Int(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
            if n > 1 << 20 { buffer.removeAll(); break }
            guard buffer.count >= 4 + n else { break }
            let body = [UInt8](buffer.dropFirst(4).prefix(n))
            buffer = Data(buffer.dropFirst(4 + n))
            if let m = decodeBody(body) { out.append(m) }
        }
        return out
    }

    public static let nsConnection = "urn:x-cast:com.google.cast.tp.connection"
    public static let nsHeartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
    public static let nsReceiver = "urn:x-cast:com.google.cast.receiver"
    public static let nsMedia = "urn:x-cast:com.google.cast.media"
    public static let defaultReceiver = "CC1AD845"

    public static func json(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    public static func parse(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    /// The LOAD request for the Default Media Receiver.
    public static func loadRequest(_ item: MediaItem, url: String, startMs: Int64, requestId: Int, segmentFormat: String?,
                                   subtitleStyle: Int, subtitleScale: Float) -> [String: Any] {
        var meta: [String: Any] = ["metadataType": item.isAudio ? 3 : item.isImage ? 4 : 1, "title": item.title]
        if let n = item.loveNote { meta["subtitle"] = n } else if let p = item.pageUrl { meta["subtitle"] = hostOf(p) ?? p }
        if let poster = item.poster { meta["images"] = [["url": poster]] }
        var media: [String: Any] = [
            "contentId": url, "contentUrl": url, "contentType": item.mimeType,
            "streamType": item.isImage ? "NONE" : item.isLive ? "LIVE" : "BUFFERED", "metadata": meta,
        ]
        switch segmentFormat {
        case "fmp4": media["hlsSegmentFormat"] = "fmp4"; media["hlsVideoSegmentFormat"] = "fmp4"
        case "aac": media["hlsSegmentFormat"] = "aac"
        case "ts": media["hlsSegmentFormat"] = "ts"; media["hlsVideoSegmentFormat"] = "mpeg2_ts"
        default: break
        }
        var req: [String: Any] = ["type": "LOAD", "requestId": requestId, "autoplay": true, "currentTime": Double(startMs) / 1000]
        if let sub = item.subtitleUrl {
            media["tracks"] = [["trackId": 1, "type": "TEXT", "subtype": "SUBTITLES", "trackContentId": sub, "trackContentType": "text/vtt", "name": "Subtitles", "language": "en"]]
            media["textTrackStyle"] = [
                "fontScale": subtitleScale, "foregroundColor": subtitleStyle == 1 ? "#FFE14DFF" : "#FFFFFFFF",
                "backgroundColor": subtitleStyle == 0 ? "#00000099" : "#00000000", "edgeType": "OUTLINE", "edgeColor": "#000000FF",
            ]
            req["activeTrackIds"] = [1]
        }
        req["media"] = media
        return req
    }
}

/// Sends bytes over TLS to a Chromecast. The iPhone app provides one built on Network.framework.
public protocol CastTransport: AnyObject {
    var onData: ((Data) -> Void)? { get set }
    var onState: ((Bool, String?) -> Void)? { get set } // connected?, error
    func connect()
    func send(_ d: Data)
    func close()
}

/// One connection to a Chromecast, running the Default Media Receiver.
public final class CastV2Player: RemotePlayer {
    public let deviceName: String
    public var onChange: ((PlaybackState) -> Void)?
    public private(set) var state = PlaybackState() { didSet { if state != oldValue { let s = state; onChange?(s) } } }
    public var supportsSpeed: Bool { true }
    public var supportsSeek: Bool { true }
    public var subtitleStyle = 0
    public var subtitleScale: Float = 1.2
    public var hlsSegmentFormat: String?

    private let transport: CastTransport
    private let q = DispatchQueue(label: "cast")
    private var buffer = Data()
    private var requestId = 1
    private var transportId: String?
    private var mediaSessionId: Int?
    private var pendingLoad: [String: Any]?
    private var heartbeat: DispatchSourceTimer?
    private var current: MediaItem?
    private var sawPlaying = false
    private var lastTime: Double = 0, lastTimeAt = Date()
    private var connected = false
    private let sender = "sender-jc\(Int.random(in: 1000...9999))"

    public init(name: String, transport: CastTransport) {
        deviceName = name
        self.transport = transport
        transport.onData = { [weak self] d in self?.q.async { self?.receive(d) } }
        transport.onState = { [weak self] ok, err in self?.q.async { self?.transportState(ok, err) } }
    }

    public func start() { transport.connect() }

    private func transportState(_ ok: Bool, _ err: String?) {
        if ok {
            connected = true
            send(CastProto.nsConnection, "receiver-0", ["type": "CONNECT"])
            send(CastProto.nsReceiver, "receiver-0", ["type": "GET_STATUS", "requestId": nextId()])
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 1, repeating: 1)
            var tick = 0
            t.setEventHandler { [weak self] in
                guard let self = self else { return }
                tick += 1
                if tick % 5 == 0 { self.send(CastProto.nsHeartbeat, "receiver-0", ["type": "PING"]) }
                if let tid = self.transportId, self.mediaSessionId != nil { self.send(CastProto.nsMedia, tid, ["type": "GET_STATUS", "requestId": self.nextId()]) }
                self.tickPosition()
            }
            t.resume()
            heartbeat = t
        } else {
            connected = false
            heartbeat?.cancel(); heartbeat = nil
            var s = state
            if s.status != .idle || err != nil { s.error = "Lost the connection to the Chromecast." + (err.map { " (\($0))" } ?? ""); s.status = .error }
            state = s
        }
    }

    private func nextId() -> Int { requestId += 1; return requestId }

    private func send(_ ns: String, _ dest: String, _ payload: [String: Any]) {
        transport.send(CastProto.encode(.init(source: sender, destination: dest, namespace: ns, payload: CastProto.json(payload))))
    }

    private func receive(_ d: Data) {
        buffer.append(d)
        for m in CastProto.drain(&buffer) { handle(m) }
    }

    private func handle(_ m: CastProto.Message) {
        let o = CastProto.parse(m.payload)
        let type = o["type"] as? String ?? ""
        switch (m.namespace, type) {
        case (CastProto.nsHeartbeat, "PING"): send(CastProto.nsHeartbeat, m.source, ["type": "PONG"])
        case (CastProto.nsConnection, "CLOSE"):
            if m.source == transportId { transportId = nil; mediaSessionId = nil; var s = state; s.status = .idle; state = s }
        case (CastProto.nsReceiver, "RECEIVER_STATUS"):
            let st = o["status"] as? [String: Any] ?? [:]
            if let v = st["volume"] as? [String: Any] {
                var s = state
                if let l = v["level"] as? Double { s.volume = Float(l) }
                if let mu = v["muted"] as? Bool { s.muted = mu }
                state = s
            }
            let apps = st["applications"] as? [[String: Any]] ?? []
            if let app = apps.first(where: { ($0["appId"] as? String) == CastProto.defaultReceiver }), let tid = app["transportId"] as? String {
                if tid != transportId {
                    transportId = tid
                    send(CastProto.nsConnection, tid, ["type": "CONNECT"])
                    send(CastProto.nsMedia, tid, ["type": "GET_STATUS", "requestId": nextId()])
                }
                if var load = pendingLoad { pendingLoad = nil; load["requestId"] = nextId(); send(CastProto.nsMedia, tid, load) }
            } else if pendingLoad != nil {
                send(CastProto.nsReceiver, "receiver-0", ["type": "LAUNCH", "appId": CastProto.defaultReceiver, "requestId": nextId()])
            } else if transportId != nil && !apps.contains(where: { ($0["appId"] as? String) == CastProto.defaultReceiver }) {
                transportId = nil; mediaSessionId = nil
            }
        case (CastProto.nsReceiver, "LAUNCH_ERROR"):
            var s = state; s.status = .error; s.error = "The Chromecast couldn't start its video player."; state = s
        case (CastProto.nsMedia, "MEDIA_STATUS"):
            guard let list = o["status"] as? [[String: Any]] else { return }
            if list.isEmpty {
                // No media: finished or stopped.
                if state.status == .playing || state.status == .buffering || state.status == .paused {
                    var s = state
                    s.status = (sawPlaying && (s.durationMs <= 0 || s.durationMs - s.positionMs < 20_000)) ? .ended : .idle
                    state = s
                }
                return
            }
            mediaStatus(list[0])
        case (CastProto.nsMedia, "LOAD_FAILED"), (CastProto.nsMedia, "LOAD_CANCELLED"), (CastProto.nsMedia, "INVALID_REQUEST"):
            var s = state; s.status = .error
            s.error = "Chromecast refused this video (\(o["reason"] as? String ?? type)). Try \"Relay through phone\" in Settings."
            state = s
        default: break
        }
    }

    private func mediaStatus(_ ms: [String: Any]) {
        if let id = ms["mediaSessionId"] as? Int { mediaSessionId = id }
        var s = state
        let ps = ms["playerState"] as? String ?? ""
        switch ps {
        case "PLAYING": s.status = .playing; sawPlaying = true
        case "PAUSED": s.status = .paused
        case "BUFFERING", "LOADING": s.status = .buffering
        case "IDLE":
            switch ms["idleReason"] as? String {
            case "FINISHED": s.status = sawPlaying ? .ended : .idle
            case "ERROR": s.status = .error; s.error = "The TV couldn't play this video. Try turning on \"Relay through phone\" in Settings."
            default: s.status = .idle
            }
        default: break
        }
        if let t = ms["currentTime"] as? Double { lastTime = t; lastTimeAt = Date(); s.positionMs = Int64(t * 1000) }
        if let media = ms["media"] as? [String: Any], let d = media["duration"] as? Double, d > 0 { s.durationMs = Int64(d * 1000) }
        if let rate = ms["playbackRate"] as? Double { s.speed = Float(rate) }
        if let v = ms["volume"] as? [String: Any] {
            if let l = v["level"] as? Double { s.volume = Float(l) }
            if let mu = v["muted"] as? Bool { s.muted = mu }
        }
        s.item = current
        if s.status != .error { s.error = nil }
        state = s
    }

    private func tickPosition() {
        guard state.status == .playing else { return }
        var s = state
        s.positionMs = Int64((lastTime + Date().timeIntervalSince(lastTimeAt) * Double(s.speed)) * 1000)
        if s.durationMs > 0 { s.positionMs = min(s.positionMs, s.durationMs) }
        state = s
    }

    // MARK: RemotePlayer

    public func load(_ item: MediaItem, url: String, startMs: Int64) {
        q.async { [self] in
            current = item; sawPlaying = false
            var s = PlaybackState(status: .loading, item: item, volume: state.volume)
            s.muted = state.muted
            state = s
            let req = CastProto.loadRequest(item, url: url, startMs: startMs, requestId: 0, segmentFormat: item.isHls ? hlsSegmentFormat : nil,
                                            subtitleStyle: subtitleStyle, subtitleScale: subtitleScale)
            if let tid = transportId {
                var r = req; r["requestId"] = nextId()
                send(CastProto.nsMedia, tid, r)
            } else {
                pendingLoad = req
                if connected { send(CastProto.nsReceiver, "receiver-0", ["type": "LAUNCH", "appId": CastProto.defaultReceiver, "requestId": nextId()]) }
                else { transport.connect() }
            }
        }
    }

    private func mediaCmd(_ type: String, _ extra: [String: Any] = [:]) {
        q.async { [self] in
            guard let tid = transportId, let id = mediaSessionId else { return }
            var p: [String: Any] = ["type": type, "requestId": nextId(), "mediaSessionId": id]
            for (k, v) in extra { p[k] = v }
            send(CastProto.nsMedia, tid, p)
        }
    }

    public func play() { mediaCmd("PLAY") }
    public func pause() { mediaCmd("PAUSE") }
    public func stop() { mediaCmd("STOP"); q.async { [self] in var s = state; s.status = .idle; state = s } }
    public func seek(to ms: Int64) {
        q.async { [self] in lastTime = Double(ms) / 1000; lastTimeAt = Date(); var s = state; s.positionMs = ms; state = s }
        mediaCmd("SEEK", ["currentTime": Double(ms) / 1000])
    }
    public func setSpeed(_ rate: Float) {
        mediaCmd("SET_PLAYBACK_RATE", ["playbackRate": Double(min(2, max(0.5, rate)))])
        q.async { [self] in var s = state; s.speed = rate; state = s }
    }
    public func setVolume(_ v: Float) {
        q.async { [self] in
            send(CastProto.nsReceiver, "receiver-0", ["type": "SET_VOLUME", "requestId": nextId(), "volume": ["level": Double(min(1, max(0, v)))]])
            var s = state; s.volume = v; state = s
        }
    }
    public func setMuted(_ m: Bool) {
        q.async { [self] in
            send(CastProto.nsReceiver, "receiver-0", ["type": "SET_VOLUME", "requestId": nextId(), "volume": ["muted": m]])
            var s = state; s.muted = m; state = s
        }
    }
    public func release() {
        q.async { [self] in
            heartbeat?.cancel(); heartbeat = nil
            if let tid = transportId { send(CastProto.nsConnection, tid, ["type": "CLOSE"]) }
            transport.close()
        }
    }
    /// Disconnect and close the TV's player app too.
    public func stopApp() {
        q.async { [self] in
            send(CastProto.nsReceiver, "receiver-0", ["type": "STOP", "requestId": nextId()])
        }
    }
}
