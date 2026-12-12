import Foundation

/// The ad/tracker/pop-up domain list (HaGeZi Pro + StevenBlack), used two ways:
///  1. turned into WebKit content-blocking rules, so pages never contact those servers
///     (video and audio loads are never blocked);
///  2. looked up directly (hashed, binary search) to judge pop-ups, redirects and junk videos.
public final class AdBlock {
    public static let shared = AdBlock()

    public static let sources = [
        "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro-onlydomains.txt",
        "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts",
    ]

    private let lock = NSLock()
    private var hashes: [UInt64] = []
    public private(set) var count = 0

    public init() {}

    /// Always-blocked big ad networks (also used before the full list has loaded).
    public static let builtIn: Set<String> = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "google-analytics.com", "googletagmanager.com", "googletagservices.com", "pagead2.googlesyndication.com",
        "popads.net", "popcash.net", "propellerads.com", "propellerclick.com", "adsterra.com", "adsterratools.com",
        "exoclick.com", "exosrv.com", "juicyads.com", "trafficjunky.net", "trafficstars.com", "tsyndicate.com",
        "hilltopads.net", "hilltopads.com", "adcash.com", "clickadu.com", "onclickads.net", "onclkds.com",
        "mgid.com", "taboola.com", "outbrain.com", "revcontent.com", "zedo.com", "adnxs.com", "criteo.com",
        "criteo.net", "pubmatic.com", "rubiconproject.com", "openx.net", "amazon-adsystem.com", "adform.net",
        "yieldmo.com", "media.net", "moatads.com", "scorecardresearch.com", "quantserve.com", "hotjar.com",
        "a-ads.com", "coinzilla.com", "bidgear.com", "galaksion.com", "admaven.com", "ad-maven.com",
        "richpush.co", "pushame.com", "monetag.com", "acint.net", "dtscout.com", "histats.com",
        "highperformanceformat.com", "profitabledisplaynetwork.com", "effectiveratecpm.com", "displayvertising.com",
        "realsrv.com", "magsrv.com", "ad.plus", "adskeeper.com", "pemsrv.com", "whos.amung.us",
        "disqusads.com", "rtmark.net", "adspyglass.com", "clickaine.com", "dolohen.com", "unblockia.com",
    ]

    /// FNV-1a 64-bit (same as the Android app).
    public static func hash64(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }

    /// One domain per line, from a hosts file, a domains list or an adblock-style list.
    public static func parseDomains(_ text: String) -> [String] {
        var out: [String] = []
        out.reserveCapacity(350_000)
        text.enumerateLines { raw, _ in
            var l = raw.before("#").trimmed()
            if l.isEmpty { return }
            if l.hasPrefix("0.0.0.0 ") || l.hasPrefix("127.0.0.1 ") { l = l.after(" ").trimmed() }
            l = l.removingPrefix("*.").removingPrefix("||").removingSuffix("^").lowercased()
            if !l.contains(".") || l.contains(" ") || l == "0.0.0.0" || l.contains("/") { return }
            out.append(l)
        }
        return out
    }

    /// Drops duplicates and any domain whose parent is also listed (the rules cover subdomains anyway).
    public static func compact(_ domains: [String]) -> [String] {
        let set = Set(domains)
        var out: [String] = []
        out.reserveCapacity(set.count)
        for d in set {
            var parent = d
            var covered = false
            while let dot = parent.firstIndex(of: ".") {
                parent = String(parent[parent.index(after: dot)...])
                if !parent.contains(".") { break }
                if set.contains(parent) { covered = true; break }
            }
            if !covered { out.append(d) }
        }
        return out.sorted()
    }

    public func load(domains: [String]) {
        var h = domains.map(AdBlock.hash64)
        h.sort()
        lock.lock(); hashes = h; count = h.count; lock.unlock()
    }

    private func inList(_ host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if hashes.isEmpty { return false }
        let x = AdBlock.hash64(host)
        var lo = 0, hi = hashes.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let v = hashes[mid]
            if v == x { return true }
            if v < x { lo = mid + 1 } else { hi = mid - 1 }
        }
        return false
    }

    /// True when the host or any parent domain is a known ad server.
    public func isAd(_ host: String?) -> Bool {
        guard var h = host?.lowercased(), !h.isEmpty else { return false }
        while true {
            if AdBlock.builtIn.contains(h) || inList(h) { return true }
            guard let dot = h.firstIndex(of: ".") else { return false }
            let rest = String(h[h.index(after: dot)...])
            if !rest.contains(".") { return false }
            h = rest
        }
    }

    /// "video.cdn.example.co.uk" -> "example.co.uk". Good enough to tell sites apart.
    public static func baseDomain(_ host: String?) -> String {
        guard var h = host?.lowercased() else { return "" }
        h = h.removingPrefix("www.")
        let p = h.split(separator: ".").map(String.init)
        if p.count <= 2 { return h }
        let sld = p[p.count - 2]
        if p.last!.count == 2 && ["co", "com", "net", "org", "gov", "edu", "ac", "ne", "or"].contains(sld) {
            return p.suffix(3).joined(separator: ".")
        }
        return p.suffix(2).joined(separator: ".")
    }

    // MARK: - WebKit content rules

    /// Kinds of loads we block. "media" (video/audio) is never in here.
    static let blockTypes = ["document", "image", "style-sheet", "script", "font", "raw", "svg-document", "popup"]

    private static func escape(_ d: String) -> String {
        var s = ""
        for c in d {
            if c == "." { s += "\\\\." } else if c.isLetter || c.isNumber || c == "-" || c == "_" { s.append(c) } else { return "" }
        }
        return s
    }

    /// Splits the domains into WebKit content-rule-list JSON documents of at most [perList] rules.
    /// Every list ends with "never block video pieces" exceptions.
    public static func ruleLists(domains: [String], perList: Int = 50_000) -> [String] {
        let types = "[" + blockTypes.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        let exceptions = ["\\\\.m3u8", "\\\\.mpd", "\\\\.ts$", "\\\\.ts\\\\?", "\\\\.m4s", "\\\\.mp4", "\\\\.m4a", "\\\\.webm", "videoplayback"].map {
            "{\"trigger\":{\"url-filter\":\"\($0)\"},\"action\":{\"type\":\"ignore-previous-rules\"}}"
        }
        var lists: [String] = []
        var cur: [String] = []
        func flush() {
            if cur.isEmpty { return }
            lists.append("[" + (cur + exceptions).joined(separator: ",") + "]")
            cur = []
        }
        for d in domains {
            let e = escape(d)
            if e.isEmpty { continue }
            cur.append("{\"trigger\":{\"url-filter\":\"^[^:]+://+([^:/]+\\\\.)?\(e)[:/]\",\"load-type\":[\"third-party\"],\"resource-type\":\(types)},\"action\":{\"type\":\"block\"}}")
            if cur.count >= perList { flush() }
        }
        flush()
        return lists
    }
}
