import Foundation

/// Something playable: a web video, a phone file, an IPTV channel, a download.
public struct MediaItem: Codable, Hashable, Identifiable {
    public var id: String { url }
    public var url: String
    public var title: String
    public var mimeType: String
    /// Headers the site expects (Referer, Cookie, User-Agent). Used by the relay and phone player.
    public var headers: [String: String]
    public var pageUrl: String?
    public var poster: String?
    public var isLive: Bool
    public var subtitleUrl: String?
    /// Length (0 = unknown) and best picture height (0 = unknown).
    public var durationMs: Int64
    public var height: Int
    /// Why this looks like an ad, preview or decoration rather than the real video (nil = looks real).
    public var junk: String?
    /// Love-mode note shown on the TV (not saved anywhere).
    public var loveNote: String? = nil
    /// Part of a photo slideshow: never kept in Recent or Continue watching.
    public var isSlide: Bool = false
    /// Where the intro and the end credits are, when the site's player says (0 = unknown). Not saved.
    public var introStartMs: Int64 = 0
    public var introEndMs: Int64 = 0
    public var outroStartMs: Int64 = 0

    public init(url: String, title: String, mimeType: String? = nil, headers: [String: String] = [:], pageUrl: String? = nil,
                poster: String? = nil, isLive: Bool = false, subtitleUrl: String? = nil, durationMs: Int64 = 0,
                height: Int = 0, junk: String? = nil) {
        self.url = url; self.title = title; self.mimeType = mimeType ?? MimeGuess.fromUrl(url); self.headers = headers
        self.pageUrl = pageUrl; self.poster = poster; self.isLive = isLive; self.subtitleUrl = subtitleUrl
        self.durationMs = durationMs; self.height = height; self.junk = junk
    }

    enum CodingKeys: String, CodingKey { case url, title, mimeType = "mime", headers, pageUrl = "page", poster, isLive = "live", subtitleUrl = "sub", durationMs = "dur", height = "h", junk }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        mimeType = (try? c.decode(String.self, forKey: .mimeType))?.nilIfBlank ?? MimeGuess.fromUrl(url)
        headers = (try? c.decode([String: String].self, forKey: .headers)) ?? [:]
        pageUrl = (try? c.decode(String.self, forKey: .pageUrl))?.nilIfBlank
        poster = (try? c.decode(String.self, forKey: .poster))?.nilIfBlank
        isLive = (try? c.decode(Bool.self, forKey: .isLive)) ?? false
        subtitleUrl = (try? c.decode(String.self, forKey: .subtitleUrl))?.nilIfBlank
        durationMs = (try? c.decode(Int64.self, forKey: .durationMs)) ?? 0
        height = (try? c.decode(Int.self, forKey: .height)) ?? 0
        junk = try? c.decode(String.self, forKey: .junk)
    }

    /// Very short videos on a page are almost always ads or previews.
    public var isShortClip: Bool { durationMs > 0 && durationMs < 45_000 && !isLive }
    /// Ads, previews, background loops: kept out of the main list and never auto-picked.
    public var isJunk: Bool { junk != nil || isShortClip }
    public var junkLabel: String? { junk ?? (isShortClip ? "Short clip, probably an ad" : nil) }

    public var isStream: Bool { mimeType.containsCI("mpegurl") || mimeType.containsCI("dash") }
    public var isHls: Bool { mimeType.containsCI("mpegurl") }
    public var isAudio: Bool { mimeType.hasPrefix("audio") }
    public var isImage: Bool { mimeType.hasPrefix("image") }

    public var kindLabel: String {
        if mimeType.containsCI("mpegurl") { return "HLS" }
        if mimeType.containsCI("dash") { return "DASH" }
        if mimeType.hasPrefix("audio") { return "Audio" }
        return String(mimeType.after("/").uppercased().prefix(6))
    }

    /// "1080p", "Auto quality" (HLS master) or nil.
    public var qualityHint: String? {
        if height > 0 { return "\(height)p" }
        if let m = Rx("(?<![0-9])(2160|1440|1080|720|480|360|240)p?(?![0-9])").first(url.before("?")) { return "\(m[1])p" }
        if isHls && Rx("master|playlist\\.m3u8", ignoreCase: true).matches(url) { return "Auto quality" }
        return nil
    }

    public var siteName: String { hostOf(pageUrl ?? url) ?? "" }
}

public struct SiteEntry: Codable, Hashable, Identifiable {
    public var id: String { url }
    public var url: String
    public var title: String
    public var visits: Int
    public var lastVisit: Int64
    public init(url: String, title: String, visits: Int = 1, lastVisit: Int64 = nowMs()) {
        self.url = url; self.title = title; self.visits = visits; self.lastVisit = lastVisit
    }
}

public struct IptvChannel: Hashable, Identifiable {
    public var id: String { url + name }
    public let name: String
    public let url: String
    public let group: String
    public let logo: String?
    public init(name: String, url: String, group: String, logo: String?) { self.name = name; self.url = url; self.group = group; self.logo = logo }
}

public struct IptvList: Codable, Hashable, Identifiable {
    public var id: String { url }
    public var name: String
    public var url: String
    public init(name: String, url: String) { self.name = name; self.url = url }
}

public enum MimeGuess {
    public static func fromUrl(_ url: String) -> String {
        let path = url.urlPath.lowercased()
        if path.hasSuffix(".m3u8") || url.containsCI("m3u8") { return "application/x-mpegURL" }
        if path.hasSuffix(".mpd") { return "application/dash+xml" }
        if path.hasSuffix(".webm") { return "video/webm" }
        if path.hasSuffix(".mkv") { return "video/x-matroska" }
        if path.hasSuffix(".mov") { return "video/quicktime" }
        if path.hasSuffix(".avi") { return "video/x-msvideo" }
        if path.hasSuffix(".flv") { return "video/x-flv" }
        if path.hasSuffix(".ts") { return "video/mp2t" }
        if path.hasSuffix(".mp3") { return "audio/mpeg" }
        if path.hasSuffix(".m4a") || path.hasSuffix(".aac") { return "audio/mp4" }
        if path.hasSuffix(".ogg") || path.hasSuffix(".oga") { return "audio/ogg" }
        if path.hasSuffix(".flac") { return "audio/flac" }
        if path.hasSuffix(".wav") { return "audio/wav" }
        if path.hasSuffix(".jpg") || path.hasSuffix(".jpeg") { return "image/jpeg" }
        if path.hasSuffix(".png") { return "image/png" }
        if path.hasSuffix(".heic") { return "image/heic" }
        return "video/mp4"
    }
}

public enum PlayStatus: String { case idle, loading, buffering, playing, paused, ended, error }

public struct PlaybackState: Equatable {
    public var status: PlayStatus = .idle
    public var positionMs: Int64 = 0
    public var durationMs: Int64 = 0
    /// 0...1
    public var volume: Float = 1
    public var muted = false
    public var item: MediaItem?
    public var error: String?
    public var speed: Float = 1
    public init(status: PlayStatus = .idle, item: MediaItem? = nil, volume: Float = 1) { self.status = status; self.item = item; self.volume = volume }
}
