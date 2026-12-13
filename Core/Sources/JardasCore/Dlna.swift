import Foundation

/// A UPnP/DLNA MediaRenderer, e.g. an LG, Samsung or Sony smart TV, or the Jardascast TV app.
public struct DlnaRenderer: Hashable, Codable {
    public let location: String
    public let friendlyName: String
    public let manufacturer: String?
    public let avTransportUrl: String
    public let renderingControlUrl: String?
    public let modelNumber: String?

    public init(location: String, friendlyName: String, manufacturer: String?, avTransportUrl: String, renderingControlUrl: String?, modelNumber: String?) {
        self.location = location; self.friendlyName = friendlyName; self.manufacturer = manufacturer
        self.avTransportUrl = avTransportUrl; self.renderingControlUrl = renderingControlUrl; self.modelNumber = modelNumber
    }

    /// Our own Jardascast TV app (Fire TV / Android TV): plays HLS itself, takes the site's headers, changes speed.
    public var isJardascast: Bool { manufacturer == "Jardascast" }
    public var tvAppVersion: Int { isJardascast ? Int(modelNumber ?? "") ?? 0 : 0 }
}

public enum Dlna {
    public static let avService = "urn:schemas-upnp-org:service:AVTransport:1"
    public static let rcService = "urn:schemas-upnp-org:service:RenderingControl:1"
    public static let lost = "Lost the connection to the TV. Trying again… (is it still on and on this Wi-Fi?)"
    public static let lostAfter = 8

    public static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func unesc(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }

    public static func tag(_ xml: String?, _ name: String) -> String? {
        guard let x = xml else { return nil }
        return Rx("<(?:\\w+:)?\(name)[^>]*>([^<]*)</(?:\\w+:)?\(name)>").first(x)?[1]
    }

    public static func parseTime(_ t: String?) -> Int64 {
        guard let t = t, !t.isEmpty, !t.hasPrefix("NOT") else { return 0 }
        let p = t.split(separator: ":").map(String.init)
        guard p.count == 3 else { return 0 }
        return ((Int64(p[0]) ?? 0) * 3600 + (Int64(p[1]) ?? 0) * 60) * 1000 + Int64((Double(p[2]) ?? 0) * 1000)
    }

    public static func fmtTime(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%02ld:%02ld:%02ld", s / 3600, (s % 3600) / 60, s % 60)
    }

    public static func envelope(service: String, action: String, args: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(service)"><InstanceID>0</InstanceID>\(args)</u:\(action)></s:Body></s:Envelope>
        """
    }

    /// Reads a device description (desc.xml). Nil when it isn't a media renderer.
    public static func parseDescription(_ xml: String, location: String) -> DlnaRenderer? {
        let base = tag(xml, "URLBase")?.trimmed().nilIfBlank ?? location
        var av: String?, rc: String?
        for g in Rx("(?s)<service>(.*?)</service>", ignoreCase: true).re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            guard let r = Range(g.range(at: 1), in: xml) else { continue }
            let s = String(xml[r])
            guard let type = tag(s, "serviceType"), let ctrl = tag(s, "controlURL")?.trimmed() else { continue }
            let abs = resolveURL(ctrl, base: base)
            if type.contains("AVTransport") { av = abs }
            if type.contains("RenderingControl") { rc = abs }
        }
        guard let a = av else { return nil }
        return DlnaRenderer(location: location, friendlyName: unesc(tag(xml, "friendlyName")?.trimmed() ?? "TV"),
                            manufacturer: tag(xml, "manufacturer")?.trimmed(), avTransportUrl: a, renderingControlUrl: rc,
                            modelNumber: tag(xml, "modelNumber")?.trimmed())
    }

    /// DIDL-Lite metadata sent with SetAVTransportURI.
    public static func didl(_ item: MediaItem, url: String, renderer: DlnaRenderer, subtitleStyle: Int = 0, subtitleScale: Float = 1, introSeconds: Int = 0) -> String {
        let cls = item.isAudio ? "object.item.audioItem.musicTrack" : item.isImage ? "object.item.imageItem.photo" : "object.item.videoItem"
        let mime = item.isHls ? "application/vnd.apple.mpegurl" : item.mimeType
        let flags = mime.hasPrefix("image") ? "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=00900000000000000000000000000000"
            : "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"
        var sub = ""
        if let s = item.subtitleUrl {
            sub = "<sec:CaptionInfoEx sec:type=\"vtt\">\(esc(s))</sec:CaptionInfoEx><res protocolInfo=\"http-get:*:text/vtt:*\">\(esc(s))</res>"
        }
        var extra = ""
        if renderer.isJardascast && !item.headers.isEmpty && url == item.url,
           let json = try? JSONSerialization.data(withJSONObject: item.headers, options: [.sortedKeys]) {
            extra = "<jc:headers xmlns:jc=\"urn:jardascast\">\(json.base64EncodedString())</jc:headers>"
        }
        let love = renderer.isJardascast && item.loveNote != nil ? "<jc:love xmlns:jc=\"urn:jardascast\">\(esc(item.loveNote!))</jc:love>" : ""
        let intro = renderer.isJardascast && introSeconds > 0 && !item.isImage ? "<jc:intro xmlns:jc=\"urn:jardascast\" sec=\"\(introSeconds)\" start=\"\(item.introStartMs)\" end=\"\(item.introEndMs)\"/>" : ""
        let look = renderer.isJardascast && item.subtitleUrl != nil ? "<jc:subtitles xmlns:jc=\"urn:jardascast\" style=\"\(subtitleStyle)\" scale=\"\(subtitleScale)\"/>" : ""
        return "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\" xmlns:sec=\"http://www.sec.co.kr/\"><item id=\"0\" parentID=\"-1\" restricted=\"1\"><dc:title>\(esc(item.title))</dc:title><upnp:class>\(cls)</upnp:class><res protocolInfo=\"http-get:*:\(mime):\(flags)\">\(esc(url))</res>\(sub)\(extra)\(look)\(love)\(intro)</item></DIDL-Lite>"
    }

    /// Maps a TV's transport state to ours. [prev] is what we showed before.
    public static func status(transport st: String?, transportStatus: String?, sawPlaying: Bool, nearEnd: Bool, prev: PlayStatus) -> PlayStatus {
        if transportStatus == "ERROR_OCCURRED" && !sawPlaying && st != "PLAYING" { return .error }
        switch st {
        case "PLAYING": return .playing
        case "PAUSED_PLAYBACK": return .paused
        case "TRANSITIONING": return .buffering
        case "STOPPED", "NO_MEDIA_PRESENT":
            if prev == .ended || prev == .idle { return prev }
            if sawPlaying && nearEnd { return .ended }
            if sawPlaying { return .idle }
            return prev == .loading ? .loading : .idle
        default: return prev
        }
    }
}

public enum Roku {
    /// Roku's built-in "Play on Roku" channel.
    public static let playOnRoku = "15985"

    public static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }

    public static func playQuery(_ item: MediaItem, url: String) -> String {
        let type = item.isAudio ? "a" : item.isImage ? "p" : "v"
        let format: String
        if item.isHls { format = "hls" }
        else if item.mimeType.containsCI("dash") { format = "dash" }
        else if item.mimeType.containsCI("matroska") || url.urlPath.lowercased().hasSuffix(".mkv") { format = "mkv" }
        else if item.isAudio { format = "mp3" }
        else if item.isImage { format = "jpg" }
        else { format = "mp4" }
        var q = "t=\(type)&u=\(enc(url))&videoName=\(enc(item.title))&videoFormat=\(format)"
        if let p = item.poster { q += "&k=\(enc(p))" }
        return q
    }

    public struct PlayerInfo { public let state: String?; public let error: Bool; public let positionMs: Int64; public let durationMs: Int64 }

    public static func parsePlayer(_ xml: String) -> PlayerInfo {
        func ms(_ s: String?) -> Int64 { Int64(s?.trimmed().removingSuffix("ms").trimmed() ?? "") ?? 0 }
        return PlayerInfo(state: Rx("<player[^>]*state=\"(\\w+)\"").first(xml)?[1],
                          error: Rx("<player[^>]*error=\"true\"").matches(xml),
                          positionMs: ms(Rx("<position>([^<]*)</position>").first(xml)?[1]),
                          durationMs: ms(Rx("<duration>([^<]*)</duration>").first(xml)?[1]))
    }

    public static func deviceName(_ xml: String) -> String {
        for n in ["user-device-name", "friendly-device-name", "friendly-model-name"] {
            if let v = Rx("<\(n)>([^<]*)</\(n)>").first(xml)?[1].trimmed(), !v.isEmpty { return Dlna.unesc(v) }
        }
        return "Roku"
    }
}
