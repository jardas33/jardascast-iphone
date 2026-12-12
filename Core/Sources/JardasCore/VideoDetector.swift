import Foundation

/// Decides which addresses a page uses are videos worth offering to cast.
public enum VideoDetector {
    private static let mediaExt = Rx("\\.(mp4|m4v|webm|mkv|mov|m3u8|m3u|mpd|flv|f4v|avi|wmv|mpg|mpeg|ogv|3gp|mp3|m4a|aac|ogg|oga|opus|flac|wav|ism/manifest)$", ignoreCase: true)
    /// Segment / fragment files that belong to a stream already found; never list these.
    private static let segmentExt = Rx("\\.(ts|m4s|aac|vtt|srt|key|jpg|jpeg|png|gif|webp|js|css|woff2?|json|html?)$", ignoreCase: true)

    public static func classify(_ url: String, accept: String? = nil) -> String? {
        guard url.hasPrefix("http") else { return nil }
        let path = url.urlPath
        let lower = url.lowercased()
        if lower.contains("videoplayback") && lower.contains("mime=video") { return "video/mp4" }
        if lower.contains("mime=video%2f") || lower.contains("mime=video/") { return "video/mp4" }
        if lower.contains("/manifest(format=m3u8") { return "application/x-mpegURL" }
        if lower.contains("/manifest(format=mpd") { return "application/dash+xml" }
        if mediaExt.matches(path) {
            if path.lowercased().hasSuffix(".aac") && lower.contains("seg") { return nil }
            return MimeGuess.fromUrl(path)
        }
        if segmentExt.matches(path) { return nil }
        if lower.contains(".m3u8") || lower.contains("%2em3u8") || lower.contains("type=m3u8") || lower.contains("format=m3u8") ||
            lower.contains("type=hls") || lower.contains("format=hls") { return "application/x-mpegURL" }
        if lower.contains(".mpd?") || lower.contains("format=mpd") { return "application/dash+xml" }
        if lower.contains(".mp4?") || (lower.contains("/mp4/") && lower.contains("token")) { return "video/mp4" }
        if let a = accept, a.hasPrefix("video/") { return "video/mp4" }
        return nil
    }

    /// Words that ad and preview videos carry in their addresses.
    private static let adPath = Rx(
        "(^|[/_.\\-=?&])(vast|vpaid|vmap|preroll|pre-roll|midroll|mid-roll|postroll|adserver|adserve|adtag|ad_tag|adunit|ad-unit|" +
        "advert|adverts|advertising|ads|adv|creatives?|sponsor(ed)?|promo-video|outstream|instream-ad|" +
        "imasdk|ima3|springserve|spotx|teads|tremorhub|vidazoo|aniview|primis|connatix|" +
        "hover-?preview|thumbs?-?preview|preview-?clip|videothumb|animated-?thumb|sprite)([/_.\\-=?&]|$)",
        ignoreCase: true)

    /// Why a found video is probably not the one the person wants, or nil when it looks real.
    public static func junkReason(_ url: String, pageUrl: String?, frameUrl: String? = nil, hint: String = "", isAd: (String) -> Bool = AdBlock.shared.isAd) -> String? {
        let hints = hint.split(separator: ",").map(String.init)
        if hints.contains("ad") { return "Ad" }
        if hints.contains("deco") { return "Background clip" }
        if hints.contains("tiny") { return "Tiny preview" }
        let pageBase = AdBlock.baseDomain(hostOf(pageUrl))
        if let h = hostOf(url), AdBlock.baseDomain(h) != pageBase, isAd(h) { return "From an ad server" }
        if let fh = hostOf(frameUrl), AdBlock.baseDomain(fh) != pageBase, isAd(fh) { return "Inside an ad" }
        let p = url.before("#").lowercased().after("://")
        let rest = p.contains("/") ? p.after("/") : ""
        if adPath.matches(rest) { return "Looks like an ad" }
        return nil
    }

    private static let subExt = Rx("\\.(vtt|srt|ass|ssa)$", ignoreCase: true)
    private static let subSeg = Rx("(seg|segment|chunk|fileSequence)[-_]?\\d+|^\\d+\\.vtt$", ignoreCase: true)

    /// Stand-alone subtitle files (not HLS subtitle segments).
    public static func isSubtitle(_ url: String) -> Bool {
        let path = url.urlPath
        guard subExt.matches(path) else { return false }
        return !subSeg.matches(path.afterLast("/"))
    }

    private static let segPlaylist = Rx("(chunklist|index-[fv]\\d|/\\d{3,4}p?/|_\\d{3,4}\\.m3u8|seg-)", ignoreCase: true)
    /// Per-quality sub-playlists: listed after the master.
    public static func looksLikeSegmentPlaylist(_ url: String) -> Bool { segPlaylist.matches(url) }

    /// Mime for something the page reported, using the page's hint when it had one.
    public static func mime(for src: String, hint: String) -> String {
        switch hint.before(",") {
        case "hls": return "application/x-mpegURL"
        case "dash": return "application/dash+xml"
        default: return classify(src) ?? MimeGuess.fromUrl(src)
        }
    }

    /// Best pick for auto-play (next episode): streams first, then files; never junk or audio.
    public static func pickMain(_ videos: [MediaItem]) -> MediaItem? {
        let vids = videos.filter { !$0.isAudio && !$0.isJunk }
        return vids.first(where: { $0.isStream }) ?? vids.first
    }
}
