import Foundation

/// Fallback "next episode" when the page has no usable link: bump the number after "episode"/"ep".
public enum Episodes {
    private static let num = Rx("(episode|episodio|épisode|folge|ep|e|cap(?:itulo)?)([-_/=.]?)(\\d{1,4})(?!\\d)", ignoreCase: true)

    public static func guessNextUrl(_ url: String) -> String? { guess(url, 1) }
    public static func guessPrevUrl(_ url: String) -> String? { guess(url, -1) }

    private static func guess(_ url: String, _ dir: Int) -> String? {
        let ns = url as NSString
        guard let m = num.allMatches(url).last else { return nil }
        let word = ns.substring(with: m.range(at: 1))
        if word.lowercased() == "e" {
            let start = m.range.location
            if start == 0 { return nil }
            let before = ns.substring(with: NSRange(location: start - 1, length: 1))
            guard let ch = before.first, ch.isNumber || "-_/=.".contains(ch) else { return nil }
        }
        let r = m.range(at: 3)
        let n = ns.substring(with: r)
        guard let v = Int(n), v + dir >= 1 else { return nil }
        return ns.replacingCharacters(in: r, with: String(v + dir).padLeft(n.count))
    }

    /// Cleans what the in-page finder returned ("" or a JSON-ish string) into an address.
    private static let watchRx = Rx("^\\s*(watch|ver|regarder|assistir)\\s+", ignoreCase: true)
    private static let tailRx = Rx("\\s+(?:[-|–—:]\\s*)?(?:(?:in\\s+)?(?:english|eng)\\s+)?(?:sub(?:bed|titled|s)?|dub(?:bed|s)?)\\b.*$", ignoreCase: true)
    private static let tailWordsRx = Rx("(?:\\s+(?:online|free|hd|full\\s+episode|stream(?:ing)?))+\\s*$", ignoreCase: true)
    private static let siteRx = Rx("\\s+(?:[-|–—•]|on)\\s+[^-|–—•]{2,40}$", ignoreCase: true)
    private static let epInTitleRx = Rx("[\\s,\\-–:]*\\b(?:episode|ep\\.?|eps)\\s*#?0*(\\d{1,4})\\b", ignoreCase: true)

    /// "Watch Black Clover Season 2 Episode 5 English Subbed on Anichi" → "Ep 5 · Black Clover Season 2".
    /// [current] (read from the page itself) wins over a number in a stale page title.
    public static func niceTitle(_ raw: String, current: Int = 0) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return current > 0 ? "Episode \(current)" : raw }
        let inTitle = epInTitleRx.first(t).flatMap { $0.count > 1 ? Int($0[1]) : nil } ?? 0
        let ep = current > 0 ? current : inTitle
        t = watchRx.replace(t) { _ in "" }
        if inTitle > 0 { t = epInTitleRx.replace(t) { _ in "" } }
        t = tailRx.replace(t) { _ in "" }
        t = tailWordsRx.replace(t) { _ in "" }
        let noSite = siteRx.replace(t) { _ in "" }
        if noSite.count >= 3 { t = noSite }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " -|–:,·"))
        if t.isEmpty { t = raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ep > 0 ? "Ep \(ep) · \(t)" : t
    }

    private static let clickRx = Rx("#lumaclick=(\\d{1,4})$")
    /// "page#lumaclick=6" → (page, 6) for sites whose episode list works by clicking.
    public static func clickTarget(_ url: String) -> (page: String, n: Int)? {
        guard let m = clickRx.allMatches(url).first, let n = Int((url as NSString).substring(with: m.range(at: 1))) else { return nil }
        return ((url as NSString).substring(to: m.range.location), n)
    }

    public static func clean(_ r: Any?) -> String? {
        guard let s = r as? String else { return nil }
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).replacingOccurrences(of: "\\/", with: "/")
        return t.hasPrefix("http") ? t : nil
    }

    /// CSS that hides the boxes you chose to hide on a site.
    public static func hideCssJS(_ selectors: [String]) -> String? {
        if selectors.isEmpty { return nil }
        let css = selectors.joined(separator: ",") + "{display:none !important}"
        guard let data = try? JSONSerialization.data(withJSONObject: [css]), var q = String(data: data, encoding: .utf8) else { return nil }
        q = String(q.dropFirst().dropLast())
        return "(function(){var s=document.getElementById('__lumaHide');if(!s){s=document.createElement('style');s.id='__lumaHide';(document.head||document.documentElement).appendChild(s);}s.textContent=\(q);})();"
    }
}

/// Reads IPTV playlists in the common #EXTM3U / #EXTINF format.
public enum M3uParser {
    private static let attr = Rx("([\\w-]+)=\"([^\"]*)\"")

    public static func parse(_ text: String) -> [IptvChannel] {
        var out: [IptvChannel] = []
        var name: String?
        var group = ""
        var logo: String?
        text.enumerateLines { raw, _ in
            let line = raw.trimmed()
            if line.isEmpty { return }
            if line.uppercased().hasPrefix("#EXTINF") {
                var attrs: [String: String] = [:]
                for g in attr.all(line) { attrs[g[1].lowercased()] = g[2] }
                var inQ = false, last = -1
                for (i, c) in line.enumerated() { if c == "\"" { inQ.toggle() } else if c == "," && !inQ { last = i } }
                name = String(line.dropFirst(last + 1)).trimmed()
                group = attrs["group-title"] ?? group
                logo = attrs["tvg-logo"]?.nilIfBlank
                if name?.isEmpty ?? true { name = attrs["tvg-name"] }
            } else if line.uppercased().hasPrefix("#EXTGRP") {
                group = line.after(":").trimmed()
            } else if line.hasPrefix("#") {
            } else {
                out.append(IptvChannel(name: name?.nilIfBlank ?? line.afterLast("/"), url: line, group: group.isEmpty ? "Other" : group, logo: logo))
                name = nil; logo = nil
            }
        }
        return out
    }
}

/// Turns SRT (and basic ASS/SSA) subtitles into WebVTT, the format TVs understand.
public enum Subtitles {
    public static func decode(_ data: Data) -> String {
        let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        return s.removingPrefix("\u{FEFF}")
    }

    private static let srtTime = Rx("(\\d{1,2}):(\\d{2}):(\\d{2})[,.](\\d{1,3})")

    public static func toVtt(_ input: String) -> String {
        let text = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmed()
        if text.hasPrefix("WEBVTT") { return text + "\n" }
        if text.contains("[Events]") && text.contains("Dialogue:") { return assToVtt(text) }
        var sb = "WEBVTT\n\n"
        for block in text.components(separatedBy: "\n\n") where !block.trimmed().isEmpty {
            var lines = block.components(separatedBy: "\n")
            if let f = lines.first, !f.trimmed().isEmpty, f.trimmed().allSatisfy(\.isNumber) { lines.removeFirst() }
            guard let first = lines.first, first.contains("-->") else { continue }
            let timing = srtTime.replace(first) { g in
                String(format: "%02ld", Int(g[1]) ?? 0) + ":\(g[2]):\(g[3])." + g[4].padding(toLength: 3, withPad: "0", startingAt: 0)
            }
            sb += timing + "\n"
            for l in lines.dropFirst() { sb += Rx("\\{\\\\[^}]*\\}").replace(l) { _ in "" } + "\n" }
            sb += "\n"
        }
        return sb
    }

    private static func assToVtt(_ text: String) -> String {
        var sb = "WEBVTT\n\n"
        var format = ["Layer", "Start", "End", "Style", "Name", "MarginL", "MarginR", "MarginV", "Effect", "Text"]
        var inEvents = false
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("[Events]") { inEvents = true }
            if inEvents && line.hasPrefix("Format:") { format = line.removingPrefix("Format:").split(separator: ",").map { String($0).trimmed() } }
            guard line.hasPrefix("Dialogue:") else { continue }
            let parts = line.removingPrefix("Dialogue:").split(separator: ",", maxSplits: format.count - 1, omittingEmptySubsequences: false).map(String.init)
            guard let si = format.firstIndex(of: "Start"), let ei = format.firstIndex(of: "End"), let ti = format.firstIndex(of: "Text"),
                  let s = parts[safe: si], let e = parts[safe: ei], let t = parts[safe: ti] else { continue }
            let body = Rx("\\{[^}]*\\}").replace(t) { _ in "" }.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            sb += "\(assTime(s.trimmed())) --> \(assTime(e.trimmed()))\n\(body.trimmed())\n\n"
        }
        return sb
    }

    private static func assTime(_ t: String) -> String {
        let p = t.split(separator: ":").map(String.init)
        guard p.count == 3 else { return "00:00:00.000" }
        let sec = p[2].before(".")
        let cs = (p[2].contains(".") ? p[2].after(".") : "0").padding(toLength: 2, withPad: "0", startingAt: 0)
        return String(format: "%02ld", Int(p[0]) ?? 0) + ":\(p[1]):\(sec).\(cs)0"
    }

    private static let cueTime = Rx("(?:(\\d+):)?(\\d{2}):(\\d{2})\\.(\\d{3})")

    /// Moves every cue by [ms] (+ later, - earlier).
    public static func shift(_ vtt: String, ms: Int64) -> String {
        if ms == 0 { return vtt }
        return vtt.components(separatedBy: "\n").map { line in
            guard line.contains("-->") else { return line }
            return cueTime.replace(line) { g in
                let h = Int64(g[1]) ?? 0, m = Int64(g[2]) ?? 0, s = Int64(g[3]) ?? 0, x = Int64(g[4]) ?? 0
                let t = max(0, (h * 3600 + m * 60 + s) * 1000 + x + ms)
                return String(format: "%02ld:%02ld:%02ld.%03ld", t / 3600000, t / 60000 % 60, t / 1000 % 60, t % 1000)
            }
        }.joined(separator: "\n")
    }
}
