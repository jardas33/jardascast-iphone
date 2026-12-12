import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Streams one upstream response chunk by chunk, holding at most a few MB in memory.
final class StreamFetch: NSObject, URLSessionDataDelegate {
    private let cond = NSCondition()
    private var chunks: [Data] = []
    private var buffered = 0
    private var done = false
    private(set) var error: Error?
    private(set) var response: HTTPURLResponse?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var suspended = false
    private static let maxBuffer = 4 << 20

    func start(_ req: URLRequest) {
        let c = URLSessionConfiguration.default
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        session = s
        task = s.dataTask(with: req)
        task?.resume()
    }

    /// Waits for the status line and headers.
    func waitResponse(timeout: TimeInterval = 30) -> HTTPURLResponse? {
        cond.lock(); defer { cond.unlock() }
        let end = Date().addingTimeInterval(timeout)
        while response == nil && !done { if !cond.wait(until: end) { break } }
        return response
    }

    /// Next piece of the body, or nil at the end.
    func next() -> Data? {
        cond.lock(); defer { cond.unlock() }
        while chunks.isEmpty && !done { if !cond.wait(until: Date().addingTimeInterval(60)) { return nil } }
        if chunks.isEmpty { return nil }
        let d = chunks.removeFirst()
        buffered -= d.count
        if suspended && buffered < StreamFetch.maxBuffer / 2 { suspended = false; task?.resume() }
        return d
    }

    func cancel() {
        task?.cancel()
        session?.invalidateAndCancel()
        cond.lock(); done = true; cond.broadcast(); cond.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        cond.lock(); self.response = response as? HTTPURLResponse; cond.broadcast(); cond.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        cond.lock()
        chunks.append(data); buffered += data.count
        if buffered > StreamFetch.maxBuffer && !suspended { suspended = true; dataTask.suspend() }
        cond.broadcast(); cond.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        cond.lock(); self.error = error; done = true; cond.broadcast(); cond.unlock()
        session.finishTasksAndInvalidate()
    }
}

/// A small web server on the phone, reachable by the TV over Wi-Fi:
///  /c/…  phone files (videos, downloads, photos)
///  /r/…  relays a web video with the headers the site wants, adds CORS, rewrites HLS playlists
///  /h/…  an HLS stream as one continuous video (for smart TVs that can't play HLS)
///  /s/…  subtitles as WebVTT
///  /tv   the Jardascast TV app (Android APK) for a Fire TV's Downloader app
public final class RelayServer {
    public static let shared = RelayServer()

    private lazy var server = HttpServer { [weak self] req, res in self?.handle(req, res) }
    private let lock = NSLock()
    private var content: [String: (path: String, mime: String)] = [:]
    private var headerSets: [String: [String: String]] = [:]
    private var hls: [String: (media: Hls.Media, headers: [String: String])] = [:]
    private var subs: [String: (src: String, headers: [String: String])] = [:]
    private var subCache: [String: String] = [:]
    private let secret: [UInt8] = (0..<32).map { _ in UInt8.random(in: 0...255) }

    /// Highest picture height to offer the TV (0 = no limit).
    public var maxQuality = 0
    /// Subtitle timing fix: + later, - earlier.
    public var subtitleOffsetMs: Int64 = 0
    /// Tests only.
    public var hostOverride: String?
    /// Where the Jardascast TV app's APK is (bundled in the iPhone app).
    public var tvApkPath: String?
    /// Reads phone files the app can't open directly (e.g. security-scoped files). Optional.
    public var log: (String) -> Void = { _ in }

    public init() {}

    public var isRunning: Bool { server.isRunning }
    public var port: UInt16 { server.port }

    @discardableResult public func ensureStarted() -> Bool { server.start() }
    public func stop() { server.stop() }

    private func sign(_ s: String) -> String {
        String(Base64URL.encode(Data(SHA256.hmac(key: secret, message: Array(s.utf8)))).prefix(16))
    }

    public func base(local: Bool = false) -> String? {
        guard let ip = local ? "127.0.0.1" : (hostOverride ?? Sock.localIPv4()) else { return nil }
        guard ensureStarted() else { return nil }
        return "http://\(ip):\(server.port)"
    }

    public func tvAppUrl() -> String? { base().map { "\($0)/tv" } }

    public func urlForFile(_ path: String, mime: String) -> String? {
        guard let b = base() else { return nil }
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        lock.lock(); content[token] = (path, mime); lock.unlock()
        return "\(b)/c/\(token).\(Hls.extFor(mime: mime, url: path))"
    }

    private func headerToken(_ headers: [String: String]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: headers, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let key = String(sign("h:" + json).prefix(12))
        lock.lock(); headerSets[key] = headers; lock.unlock()
        return key
    }

    private func relayPath(_ b: String, _ h: String, _ url: String, _ ext: String) -> String {
        let e = Base64URL.encode(url)
        return "\(b)/r/\(h)/\(sign(h + e))/\(e).\(ext)"
    }

    public func relayUrl(_ url: String, headers: [String: String], local: Bool = false) -> String? {
        guard let b = base(local: local) else { return nil }
        return relayPath(b, headerToken(headers), url, Hls.extFor(mime: nil, url: url))
    }

    public func continuousUrl(_ media: Hls.Media, headers: [String: String], startMs: Int64) -> String? {
        guard let b = base() else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock(); if hls.count > 10 { hls.removeAll() }; hls[token] = (media, headers); lock.unlock()
        return "\(b)/h/\(token)/\(startMs).\(media.fmp4 ? "mp4" : "ts")"
    }

    public func subtitleUrl(_ source: String, headers: [String: String], local: Bool = false) -> String? {
        guard let b = base(local: local) else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock(); subs[token] = (source, headers); lock.unlock()
        return "\(b)/s/\(token).vtt"
    }

    public func loadSubtitleAsVtt(_ source: String, headers: [String: String]) throws -> String {
        let raw: Data
        if source.hasPrefix("http") { raw = try Http.get(source, headers: headers.filter { $0.key.lowercased() != "range" }).data }
        else if let u = URL(string: source), u.isFileURL { raw = try Data(contentsOf: u) }
        else { raw = try Data(contentsOf: URL(fileURLWithPath: source)) }
        return Subtitles.toVtt(Subtitles.decode(raw))
    }

    // MARK: serving

    private static let cors = [
        "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*",
        "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS", "Access-Control-Expose-Headers": "Content-Length, Content-Range, Accept-Ranges",
    ]

    static func dlnaHeaders(_ mime: String) -> [String: String] {
        let photo = mime.hasPrefix("image")
        return ["transferMode.dlna.org": photo ? "Interactive" : "Streaming",
                "contentFeatures.dlna.org": photo ? "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=00900000000000000000000000000000"
                    : "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"]
    }

    private func handle(_ req: HttpRequest, _ res: HttpResponder) {
        // Only devices on your own network (the TV) may use the phone's server.
        guard Sock.isLocalAddress(req.remoteIP) else { res.text(403, "no"); return }
        if req.method == "OPTIONS" { res.text(200, "", RelayServer.cors); return }
        let p = req.path
        if p == "/tv" || p == "/tv.apk" { serveFile(req, res, path: tvApkPath ?? "", mime: "application/vnd.android.package-archive", extra: ["Content-Disposition": "attachment; filename=\"Jardascast.apk\""]); return }
        if p.hasPrefix("/c/") {
            let token = String(p.dropFirst(3)).before(".")
            lock.lock(); let c = content[token]; lock.unlock()
            guard let c = c else { res.text(404, "gone"); return }
            serveFile(req, res, path: c.path, mime: c.mime, extra: RelayServer.dlnaHeaders(c.mime))
            return
        }
        if p.hasPrefix("/r/") { serveRelay(req, res); return }
        if p.hasPrefix("/h/") { serveContinuous(req, res); return }
        if p.hasPrefix("/s/") {
            let token = String(p.dropFirst(3)).before(".")
            lock.lock(); let s = subs[token]; lock.unlock()
            guard let s = s else { res.text(404, "gone"); return }
            let key = s.src + "\(s.headers.hashValue)"
            lock.lock(); var vtt = subCache[key]; lock.unlock()
            if vtt == nil {
                vtt = try? loadSubtitleAsVtt(s.src, headers: s.headers)
                if let v = vtt { lock.lock(); if subCache.count > 20 { subCache.removeAll() }; subCache[key] = v; lock.unlock() }
            }
            guard let v = vtt else { res.text(502, "couldn't load subtitles", RelayServer.cors); return }
            res.send(200, "text/vtt; charset=utf-8", Data(Subtitles.shift(v, ms: subtitleOffsetMs).utf8), RelayServer.cors)
            return
        }
        res.text(404, "not found")
    }

    public static func parseRange(_ header: String?, total: Int64) -> (Int64, Int64)? {
        guard let h = header, h.hasPrefix("bytes="), total > 0 else { return nil }
        let spec = h.removingPrefix("bytes=").before(",")
        let s = spec.before("-"), e = spec.after("-")
        if s.isEmpty {
            guard let n = Int64(e) else { return nil }
            return (max(0, total - n), total - 1)
        }
        guard let start = Int64(s) else { return nil }
        let end = min(Int64(e) ?? (total - 1), total - 1)
        return start > end ? nil : (start, end)
    }

    private func serveFile(_ req: HttpRequest, _ res: HttpResponder, path: String, mime: String, extra: [String: String]) {
        guard let fh = FileHandle(forReadingAtPath: path),
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else { res.text(404, "gone"); return }
        defer { fh.closeFile() }
        let total = size.int64Value
        var h = RelayServer.cors.merging(extra) { $1 }
        h["Content-Type"] = mime
        h["Accept-Ranges"] = "bytes"
        var start: Int64 = 0, end = total - 1, code = 200
        if let r = RelayServer.parseRange(req.header("range"), total: total) {
            (start, end) = r; code = 206
            h["Content-Range"] = "bytes \(start)-\(end)/\(total)"
        }
        guard res.head(code, h, length: max(0, end - start + 1)) else { return }
        if req.method == "HEAD" { return }
        fh.seek(toFileOffset: UInt64(start))
        var left = end - start + 1
        while left > 0 {
            let d = fh.readData(ofLength: Int(min(left, 256 * 1024)))
            if d.isEmpty || !res.write(d) { return }
            left -= Int64(d.count)
        }
    }

    private func serveRelay(_ req: HttpRequest, _ res: HttpResponder) {
        let segs = String(req.path.dropFirst(3)).split(separator: "/", maxSplits: 2).map(String.init)
        guard segs.count == 3 else { res.text(403, "no"); return }
        let e = segs[2].beforeLast(".")
        guard sign(segs[0] + e) == segs[1] else { res.text(403, "bad signature"); return }
        lock.lock(); let headers = headerSets[segs[0]]; lock.unlock()
        guard let hs = headers else { res.text(403, "expired"); return }
        guard let target = Base64URL.decode(e), target.hasPrefix("http://") || target.hasPrefix("https://"), let u = URL(string: target) else { res.text(403, "no"); return }
        let ext = segs[2].afterLast(".").lowercased()

        var r = URLRequest(url: u, timeoutInterval: 30)
        r.httpShouldHandleCookies = false
        r.httpMethod = req.method == "HEAD" ? "HEAD" : "GET"
        for (k, v) in hs where k.lowercased() != "range" { r.setValue(v, forHTTPHeaderField: k) }
        if let range = req.header("range") { r.setValue(range, forHTTPHeaderField: "Range") }
        let f = StreamFetch()
        f.start(r)
        defer { f.cancel() }
        guard let resp = f.waitResponse() else { res.text(502, "the site didn't answer", RelayServer.cors); return }
        let code = resp.statusCode
        let type = (resp.value(forHTTPHeaderField: "Content-Type") ?? "")
        let finalUrl = resp.url?.absoluteString ?? target
        let isPlaylist = type.containsCI("mpegurl") || ext == "m3u8" || finalUrl.urlPath.lowercased().hasSuffix(".m3u8") ||
            (target.containsCI("m3u8") && !type.hasPrefix("video"))

        if isPlaylist && code < 400 {
            var body = Data()
            while let d = f.next() { body.append(d); if body.count > 20 << 20 { break } }
            let text = String(decoding: body, as: UTF8.self)
            let out = rewritePlaylist(text, baseUrl: finalUrl, headerKey: segs[0])
            res.send(200, "application/vnd.apple.mpegurl", Data(out.utf8), RelayServer.cors)
            return
        }
        let mime: String
        if ext == "ts" && !type.hasPrefix("video") && !type.hasPrefix("audio") { mime = "video/mp2t" }
        else if type.isEmpty || type.contains("octet-stream") || type.hasPrefix("text/html") { mime = MimeGuess.fromUrl(target) }
        else { mime = type.before(";") }
        var h = RelayServer.cors.merging(RelayServer.dlnaHeaders(mime)) { $1 }
        h["Content-Type"] = mime
        if let cr = resp.value(forHTTPHeaderField: "Content-Range") { h["Content-Range"] = cr }
        h["Accept-Ranges"] = resp.value(forHTTPHeaderField: "Accept-Ranges") ?? "bytes"
        let len = resp.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
        // URLSession unzips gzip bodies, so a gzip Content-Length would be wrong: stream those instead.
        let gz = (resp.value(forHTTPHeaderField: "Content-Encoding") ?? "").containsCI("gzip")
        guard res.head(code, h, length: gz ? nil : len) else { return }
        if req.method == "HEAD" { return }
        while let d = f.next() { if !res.write(d) { return } }
        res.end()
    }

    func rewritePlaylist(_ text: String, baseUrl: String, headerKey: String) -> String {
        guard let b = base() else { return text }
        let capped = Hls.capQuality(text, maxHeight: maxQuality)
        return Hls.rewrite(capped, base: baseUrl) { abs, ext in relayPath(b, headerKey, abs, ext) }
    }

    private func serveContinuous(_ req: HttpRequest, _ res: HttpResponder) {
        let parts = String(req.path.dropFirst(3)).split(separator: "/").map(String.init)
        lock.lock(); let src = parts.first.flatMap { hls[$0] }; lock.unlock()
        guard let s = src else { res.text(404, "gone"); return }
        let start = Int64(parts[safe: 1]?.before(".") ?? "") ?? 0
        let mime = s.media.fmp4 ? "video/mp4" : "video/mp2t"
        var h = RelayServer.cors
        h["Content-Type"] = mime
        h["transferMode.dlna.org"] = "Streaming"
        h["contentFeatures.dlna.org"] = "DLNA.ORG_OP=00;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"
        guard res.head(200, h, length: nil) else { return }
        if req.method == "HEAD" { return }
        HlsRemux.stream(s.media, headers: s.headers, startMs: start) { res.write($0) }
        res.end()
    }
}

/// Turns an HLS stream into ONE continuous video (most smart TVs, LG included, play continuous
/// MPEG-TS over DLNA but not HLS). Handles AES-128, fMP4 and live streams.
public enum HlsRemux {
    public struct Info { public let durationMs: Int64; public let height: Int; public let live: Bool; public let segmentFormat: String }

    /// Loads the media playlist for [url] (following a master list).
    public static func load(_ url: String, headers: [String: String], maxHeight: Int? = nil) throws -> Hls.Media {
        var r = try Http.get(url, headers: headers)
        if r.text.contains("#EXT-X-STREAM-INF") {
            guard let v = Hls.pickVariant(r.text, base: r.finalUrl, maxHeight: maxHeight) else { throw Http.Failure(description: "no stream in playlist") }
            r = try Http.get(v, headers: headers)
        }
        return try Hls.parseMedia(r.text, base: r.finalUrl)
    }

    /// Quick look at a stream: length, best height, live or not, segment format.
    public static func probe(_ url: String, headers: [String: String]) -> Info? {
        guard var r = try? Http.get(url, headers: headers, timeout: 10) else { return nil }
        var height = 0
        if r.text.contains("#EXT-X-STREAM-INF") {
            height = Hls.variants(r.text, base: r.finalUrl).map(\.height).max() ?? 0
            guard let v = Hls.pickVariant(r.text, base: r.finalUrl), let r2 = try? Http.get(v, headers: headers, timeout: 10) else { return nil }
            r = r2
        }
        guard let m = try? Hls.parseMedia(r.text, base: r.finalUrl) else { return nil }
        return Info(durationMs: m.ended ? m.totalMs : 0, height: height, live: !m.ended, segmentFormat: Hls.segmentFormat(r.text))
    }

    static func decrypt(_ data: Data, _ s: Hls.Seg, keys: inout [String: Data], headers: [String: String]) throws -> Data {
        guard let k = s.keyUrl else { return data }
        let key: Data
        if let cached = keys[k] { key = cached } else { key = try Http.bytes(k, headers: headers); keys[k] = key }
        guard let f = AES128.decryptCBC, let out = f(key, Data(Hls.iv(for: s)), data) else { throw Http.Failure(description: "can't decrypt") }
        return out
    }

    /// Writes the stream from [startMs] to [write] until it ends or [write] returns false.
    /// The next piece downloads while the current one is being sent.
    public static func stream(_ m0: Hls.Media, headers: [String: String], startMs: Int64, write: (Data) -> Bool) {
        var keys: [String: Data] = [:]
        var m = m0
        if let i = m.initUrl, let d = try? Http.bytes(i, headers: headers) { if !write(d) { return } }
        var i = Hls.indexAt(m, startMs)
        var nextSeq = m.segs[safe: i]?.seq ?? 0
        var reloadFails = 0
        var prefetch: (Int64, DispatchGroup, Box)?

        final class Box { var data: Data?; var error: Error? }
        func fetch(_ s: Hls.Seg) -> (Int64, DispatchGroup, Box) {
            let g = DispatchGroup(), b = Box()
            g.enter()
            DispatchQueue.global(qos: .userInitiated).async { do { b.data = try Http.bytes(s.url, headers: headers) } catch { b.error = error }; g.leave() }
            return (s.seq, g, b)
        }

        while true {
            if i < m.segs.count {
                let s = m.segs[i]; i += 1
                nextSeq = s.seq + 1
                let job = (prefetch?.0 == s.seq) ? prefetch! : fetch(s)
                prefetch = m.segs[safe: i].map(fetch)
                job.1.wait()
                guard let raw = job.2.data, let data = try? decrypt(raw, s, keys: &keys, headers: headers) else { return }
                if !write(data) { return }
            } else if m.ended {
                return
            } else {
                // Live: wait, reload the list, continue after the last piece we sent.
                Thread.sleep(forTimeInterval: Double(min(6000, max(1000, m.targetMs / 2))) / 1000)
                if let r = try? Http.get(m.url, headers: headers), let fresh = try? Hls.parseMedia(r.text, base: r.finalUrl) {
                    reloadFails = 0
                    m = fresh
                    i = m.segs.firstIndex { $0.seq >= nextSeq } ?? m.segs.count
                } else {
                    reloadFails += 1
                    if reloadFails >= 5 { return }
                }
            }
        }
    }
}
