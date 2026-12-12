import Foundation

/// HLS playlist reading: pick a quality, list the pieces, rewrite addresses for the relay.
public enum Hls {
    public struct Seg {
        public let url: String
        public let durationMs: Int64
        public let keyUrl: String?
        public let iv: [UInt8]?
        public let seq: Int64
    }

    public struct Media {
        public let segs: [Seg]
        public let initUrl: String?
        public let ended: Bool
        public let targetMs: Int64
        public let url: String
        public var totalMs: Int64 { segs.reduce(0) { $0 + $1.durationMs } }
        public var fmp4: Bool {
            if initUrl != nil { return true }
            let p = segs.first?.url.urlPath.lowercased() ?? ""
            return p.hasSuffix(".m4s") || p.hasSuffix(".mp4")
        }
    }

    public struct DrmError: Error {}

    private static let attrRx = Rx("([A-Z0-9-]+)=(\"[^\"]*\"|[^,]*)")

    public static func attrs(_ line: String) -> [String: String] {
        var out: [String: String] = [:]
        for g in attrRx.all(line.after(":")) { out[g[1]] = g[2].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        return out
    }

    public static func lines(_ s: String) -> [String] {
        s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    public struct Variant { public let url: String; public let bandwidth: Int64; public let height: Int }

    public static func variants(_ master: String, base: String) -> [Variant] {
        let ls = lines(master)
        var out: [Variant] = []
        for (i, l) in ls.enumerated() where l.hasPrefix("#EXT-X-STREAM-INF") {
            let a = attrs(l)
            guard let next = ls[(i + 1)...].first(where: { !$0.trimmed().isEmpty && !$0.hasPrefix("#") }) else { continue }
            let h = Int(a["RESOLUTION"]?.after("x") ?? "") ?? 0
            out.append(Variant(url: resolveURL(next.trimmed(), base: base), bandwidth: Int64(a["BANDWIDTH"] ?? "") ?? 0, height: h))
        }
        return out
    }

    /// Best quality, or the best one not taller than [maxHeight].
    public static func pickVariant(_ master: String, base: String, maxHeight: Int? = nil) -> String? {
        let vs = variants(master, base: base)
        if vs.isEmpty { return nil }
        var pool = vs
        if let m = maxHeight { let f = vs.filter { $0.height > 0 && $0.height <= m }; if !f.isEmpty { pool = f } }
        return pool.max { ($0.height, $0.bandwidth) < ($1.height, $1.bandwidth) }?.url
    }

    public static func parseMedia(_ pl: String, base: String) throws -> Media {
        var keyUrl: String?, iv: [UInt8]?, seq: Int64 = 0, initUrl: String?
        var dur: Int64 = 0, target: Int64 = 6000
        var segs: [Seg] = []
        for raw in lines(pl) {
            let l = raw.trimmed()
            if l.hasPrefix("#EXT-X-MEDIA-SEQUENCE") { seq = Int64(l.after(":").trimmed()) ?? 0 }
            else if l.hasPrefix("#EXT-X-TARGETDURATION") { target = Int64((Double(l.after(":").trimmed()) ?? 6) * 1000) }
            else if l.hasPrefix("#EXTINF") { dur = Int64((Double(l.after(":").before(",").trimmed()) ?? 0) * 1000) }
            else if l.hasPrefix("#EXT-X-KEY") {
                let a = attrs(l)
                if a["METHOD"] == "AES-128" {
                    keyUrl = resolveURL(a["URI"] ?? "", base: base)
                    iv = a["IV"].map { hexIV($0) }
                } else if a["METHOD"] == "NONE" { keyUrl = nil; iv = nil }
                else { throw DrmError() }
            }
            else if l.hasPrefix("#EXT-X-MAP") { initUrl = resolveURL(attrs(l)["URI"] ?? "", base: base) }
            else if l.isEmpty || l.hasPrefix("#") { continue }
            else { segs.append(Seg(url: resolveURL(l, base: base), durationMs: dur, keyUrl: keyUrl, iv: iv, seq: seq)); seq += 1; dur = 0 }
        }
        return Media(segs: segs, initUrl: initUrl, ended: pl.contains("#EXT-X-ENDLIST"), targetMs: target, url: base)
    }

    static func hexIV(_ s: String) -> [UInt8] {
        let hex = s.removingPrefix("0x").removingPrefix("0X").padLeft(32)
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex, out.count < 16 {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16) ?? 0)
            i = j
        }
        return out
    }

    /// IV for a segment without an explicit one: its sequence number, big-endian.
    public static func iv(for s: Seg) -> [UInt8] {
        if let v = s.iv { return v }
        var b = [UInt8](repeating: 0, count: 16)
        var n = UInt64(bitPattern: s.seq)
        for i in stride(from: 15, through: 8, by: -1) { b[i] = UInt8(n & 0xff); n >>= 8 }
        return b
    }

    /// Index of the piece that contains [startMs].
    public static func indexAt(_ m: Media, _ startMs: Int64) -> Int {
        var t: Int64 = 0
        for (i, s) in m.segs.enumerated() { if t + s.durationMs > startMs { return i }; t += s.durationMs }
        return max(0, m.segs.count - 1)
    }

    /// Drops variants taller than [maxHeight] from a master list (keeps at least one).
    public static func capQuality(_ master: String, maxHeight: Int) -> String {
        if maxHeight <= 0 || !master.contains("#EXT-X-STREAM-INF") { return master }
        let ls = lines(master)
        func height(_ l: String) -> Int { Int(Rx("RESOLUTION=\\d+x(\\d+)").first(l)?[1] ?? "") ?? 0 }
        let tooBig = Set(ls.indices.filter { ls[$0].hasPrefix("#EXT-X-STREAM-INF") && height(ls[$0]) > maxHeight })
        let count = ls.filter { $0.hasPrefix("#EXT-X-STREAM-INF") }.count
        if tooBig.isEmpty || tooBig.count == count { return master }
        var out: [String] = []
        var skip = false
        for (i, l) in ls.enumerated() {
            if tooBig.contains(i) { skip = true }
            else if skip && !l.trimmed().isEmpty && !l.hasPrefix("#") { skip = false }
            else { out.append(l) }
        }
        return out.joined(separator: "\n")
    }

    static let mediaExts: Set<String> = ["ts", "m4s", "mp4", "m4v", "m4a", "aac", "mp3", "webm", "m3u8", "vtt", "cmfv", "cmfa", "fmp4", "key", "mpd"]

    public static func extFor(mime: String?, url: String, defaultExt: String = "mp4") -> String {
        let name = url.urlPath.afterLast("/")
        if name.contains(".") {
            let ext = name.afterLast(".").lowercased()
            if (2...4).contains(ext.count) && ext.allSatisfy({ $0.isLetter || $0.isNumber }) { return ext }
        }
        guard let m = mime else { return url.containsCI("m3u8") ? "m3u8" : defaultExt }
        if m.containsCI("mpegurl") { return "m3u8" }
        if m.contains("dash") { return "mpd" }
        if m.contains("webm") { return "webm" }
        if m.contains("matroska") { return "mkv" }
        if m.hasPrefix("audio/mpeg") { return "mp3" }
        if m.hasPrefix("audio") { return "m4a" }
        if m.hasPrefix("image/png") { return "png" }
        if m.hasPrefix("image") { return "jpg" }
        return defaultExt
    }

    /// Rewrites every address in a playlist with [proxied] (address, extension to give it).
    public static func rewrite(_ text: String, base: String, proxied: (String, String) -> String) -> String {
        func segExt(_ ref: String) -> String {
            let e = extFor(mime: nil, url: ref, defaultExt: "ts")
            // Disguised segments (".jpg", ".html", ".txt"…) are almost always MPEG-TS.
            return mediaExts.contains(e) ? e : "ts"
        }
        let uriRx = Rx("URI=\"([^\"]+)\"")
        var nextIsVariant = false
        return lines(text).map { line -> String in
            let t = line.trimmed()
            if t.isEmpty { return line }
            if t.hasPrefix("#") {
                if t.hasPrefix("#EXT-X-STREAM-INF") { nextIsVariant = true }
                let kind: String
                if t.hasPrefix("#EXT-X-KEY") || t.hasPrefix("#EXT-X-SESSION-KEY") { kind = "key" }
                else if t.hasPrefix("#EXT-X-MAP") { kind = "map" }
                else { kind = "m3u8" }
                return uriRx.replace(line) { g in
                    let abs = resolveURL(g[1], base: base)
                    let ext = kind == "map" ? { let e = segExt(g[1]); return e == "ts" ? "mp4" : e }() : kind
                    return "URI=\"\(proxied(abs, ext))\""
                }
            }
            let abs = resolveURL(t, base: base)
            if nextIsVariant { nextIsVariant = false; return proxied(abs, "m3u8") }
            return proxied(abs, segExt(t))
        }.joined(separator: "\n")
    }

    /// Chromecast needs to be told about fMP4 / AAC segments ("ts", "fmp4" or "aac").
    public static func segmentFormat(_ mediaPlaylist: String) -> String {
        let first = lines(mediaPlaylist).first { !$0.trimmed().isEmpty && !$0.hasPrefix("#") }?.urlPath.lowercased() ?? ""
        if mediaPlaylist.contains("#EXT-X-MAP") || first.hasSuffix(".m4s") || first.hasSuffix(".mp4") || first.hasSuffix(".cmfv") { return "fmp4" }
        if first.hasSuffix(".aac") { return "aac" }
        return "ts"
    }
}
