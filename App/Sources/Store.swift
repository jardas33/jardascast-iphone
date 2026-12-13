import Foundation
import Combine
import JardasCore

/// Everything the app remembers: settings, bookmarks, history, recent videos, playlist, IPTV lists,
/// resume positions. Saved as one JSON file in the app's Library folder.
final class Store: ObservableObject {
    static let shared = Store()

    struct Settings: Codable, Equatable {
        var adBlock = true
        var blockPopups = true
        var adAllowedSites: [String] = []
        var adsBlockedTotal = 0
        /// 0 = auto, 1 = always through the phone, 2 = never
        var relayMode = 0
        var subtitleScale: Float = 1.2
        /// 0 = white on dark box, 1 = yellow with outline, 2 = white with outline
        var subtitleStyle = 0
        var searchEngine = "google"
        var autoNextEpisode = true
        var homePage: String?
        /// 0 = no limit
        var maxQuality = 0
        var lastTv: String?
        var manualTvs: [String] = []
        /// "iphone" (default), "android", "desktop"
        var uaMode = "iphone"
        var alwaysRestoreTabs = true
        var savedTabs: [String] = []
        var videosCast = 0
        var hidden: [String: [String]] = [:]
        var adListUpdated: Double = 0
        var adListTried: Double = 0
        /// Hidden love mode (tap the home logo 5 times).
        var loveMode = false
        var loveUnlocked = false
        /// While love mode is on: love notes on the remote and TV during playback.
        var loveNotes = true
        /// Skip intro: OK twice on the TV remote (pause, play) in the first minutes jumps past the opening.
        var skipIntro = false
        /// Jump past the intro by itself when the site's player says where it is.
        var autoSkipIntro = false
        /// Start the next episode when the end credits begin (site must say where they are).
        var skipCredits = false
        var introSeconds = 85
    }

    struct Saved: Codable {
        var settings = Settings()
        var bookmarks: [SiteEntry] = []
        var history: [SiteEntry] = []
        var recent: [MediaItem] = []
        var playlist: [MediaItem] = []
        var iptv: [IptvList] = []
        var positions: [String: Int64] = [:]
        var durations: [String: Int64] = [:]
    }

    @Published var settings: Settings { didSet { if settings != oldValue { scheduleSave() } } }
    @Published private(set) var bookmarks: [SiteEntry] = []
    @Published private(set) var history: [SiteEntry] = []
    @Published private(set) var recent: [MediaItem] = []
    @Published private(set) var playlist: [MediaItem] = []
    @Published private(set) var iptv: [IptvList] = []
    private var positions: [String: Int64] = [:]
    private var durations: [String: Int64] = [:]

    private let file: URL
    private var saveWork: DispatchWorkItem?

    init() {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        file = dir.appendingPathComponent("jardascast.json")
        let d = (try? Data(contentsOf: file)).flatMap { Store.decodeTolerant($0) } ?? Saved()
        settings = d.settings
        apply(d)
    }

    /// Reads saved data even when it was written by an older version (missing fields get defaults).
    static func decodeTolerant(_ data: Data) -> Saved? {
        guard let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(Saved()),
              var merged = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any] else { return nil }
        for (k, v) in stored where k != "settings" { merged[k] = v }
        if var ds = merged["settings"] as? [String: Any], let ss = stored["settings"] as? [String: Any] {
            for (k, v) in ss { ds[k] = v }
            merged["settings"] = ds
        }
        guard let m = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: m)
    }

    private func apply(_ d: Saved) {
        settings = d.settings; bookmarks = d.bookmarks; history = d.history; recent = d.recent
        playlist = d.playlist; iptv = d.iptv; positions = d.positions; durations = d.durations
    }

    private var snapshot: Saved {
        Saved(settings: settings, bookmarks: bookmarks, history: history, recent: recent, playlist: playlist, iptv: iptv, positions: positions, durations: durations)
    }

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    func saveNow() {
        let snap = snapshot
        let f = file
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: f, options: .atomic) }
        }
    }

    // MARK: backup

    func exportBackup() -> Data {
        var s = snapshot
        s.positions = [:]; s.durations = [:]
        let o: [String: Any] = ["app": "jardascast-ios", "version": 1]
        var out = (try? JSONEncoder().encode(s)) ?? Data()
        if var obj = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any] {
            for (k, v) in o { obj[k] = v }
            out = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted])) ?? out
        }
        return out
    }

    func importBackup(_ data: Data) -> Bool {
        guard let d = Store.decodeTolerant(data) else { return false }
        apply(d); saveNow(); return true
    }

    // MARK: sites

    func searchUrl(_ q: String) -> String {
        let e = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+="))) ?? q
        switch settings.searchEngine {
        case "duckduckgo": return "https://duckduckgo.com/?q=\(e)"
        case "bing": return "https://www.bing.com/search?q=\(e)"
        case "brave": return "https://search.brave.com/search?q=\(e)"
        default: return "https://www.google.com/search?q=\(e)"
        }
    }

    func isBookmarked(_ url: String) -> Bool { bookmarks.contains { $0.url == url } }

    func toggleBookmark(_ url: String, title: String) {
        if isBookmarked(url) { bookmarks.removeAll { $0.url == url } }
        else { bookmarks.insert(SiteEntry(url: url, title: title.isEmpty ? (hostOf(url) ?? url) : title), at: 0) }
        scheduleSave()
    }

    func removeBookmark(_ url: String) { bookmarks.removeAll { $0.url == url }; scheduleSave() }

    func recordVisit(_ url: String, title: String) {
        guard url.hasPrefix("http") else { return }
        if let i = history.firstIndex(where: { $0.url == url }) {
            var e = history.remove(at: i)
            if !title.isEmpty { e.title = title }
            e.visits += 1; e.lastVisit = nowMs()
            history.insert(e, at: 0)
        } else { history.insert(SiteEntry(url: url, title: title), at: 0) }
        if history.count > 500 { history.removeLast(history.count - 500) }
        scheduleSave()
    }

    func updateTitle(_ url: String, _ title: String) {
        guard !title.isEmpty, let i = history.firstIndex(where: { $0.url == url }), history[i].title != title else { return }
        history[i].title = title
        scheduleSave()
    }

    /// One entry per site, most visits first.
    func mostVisited(_ limit: Int = 12) -> [SiteEntry] {
        var bySite: [String: SiteEntry] = [:]
        for e in history {
            guard let h = hostOf(e.url) else { continue }
            if var cur = bySite[h] { cur.visits += e.visits; bySite[h] = cur }
            else { bySite[h] = SiteEntry(url: "https://\(h)", title: h, visits: e.visits, lastVisit: e.lastVisit) }
        }
        return Array(bySite.values.sorted { ($0.visits, $0.lastVisit) > ($1.visits, $1.lastVisit) }.prefix(limit))
    }

    func removeHistory(_ url: String) {
        let h = hostOf(url)
        let siteOnly = URLComponents(string: url)?.path.isEmpty ?? false
        history.removeAll { $0.url == url || (siteOnly && hostOf($0.url) == h) }
        scheduleSave()
    }

    func clearHistory() { history = []; scheduleSave() }

    // MARK: media

    func addRecent(_ item: MediaItem) {
        recent.removeAll { $0.url == item.url }
        recent.insert(item, at: 0)
        if recent.count > 100 { recent.removeLast(recent.count - 100) }
        settings.videosCast += 1
        scheduleSave()
    }

    func clearRecent() { recent = []; scheduleSave() }
    func removeRecent(_ item: MediaItem) { recent.removeAll { $0.url == item.url }; scheduleSave() }

    func addToPlaylist(_ item: MediaItem) { playlist.append(item); scheduleSave() }
    func removeFromPlaylist(at i: IndexSet) { playlist.remove(atOffsets: i); scheduleSave() }
    func movePlaylist(from: IndexSet, to: Int) { playlist.move(fromOffsets: from, toOffset: to); scheduleSave() }
    func clearPlaylist() { playlist = []; scheduleSave() }

    func addIptv(_ l: IptvList) { iptv.removeAll { $0.url == l.url }; iptv.append(l); scheduleSave() }
    func removeIptv(_ l: IptvList) { iptv.removeAll { $0.url == l.url }; scheduleSave() }

    // MARK: resume positions (by video address and by page, since video links expire)

    func savePosition(_ item: MediaItem, ms: Int64, duration: Int64) {
        guard !item.isLive else { return }
        let nearEnd = duration > 0 && duration - ms < 30_000
        for k in [item.url, item.pageUrl].compactMap({ $0 }) {
            if nearEnd || ms < 5000 { positions[k] = nil } else { positions[k] = ms }
            if duration > 0 { durations[k] = duration }
        }
        scheduleSave()
    }

    func resumeFor(_ item: MediaItem) -> Int64 {
        positions[item.url] ?? item.pageUrl.flatMap { positions[$0] } ?? 0
    }

    func progressOf(_ item: MediaItem) -> Double? {
        let pos = resumeFor(item)
        let d = durations[item.url] ?? item.pageUrl.flatMap { durations[$0] } ?? 0
        guard pos > 0, d > 0 else { return nil }
        return min(1, Double(pos) / Double(d))
    }

    func clearPosition(_ item: MediaItem) {
        positions[item.url] = nil
        if let p = item.pageUrl { positions[p] = nil }
        scheduleSave()
    }

    /// Videos stopped part-way, newest first.
    var continueWatching: [MediaItem] { recent.filter { progressOf($0) != nil }.prefix(10).map { $0 } }

    // MARK: per-site

    func hiddenOn(_ site: String) -> [String] { settings.hidden[site] ?? [] }
    func setHiddenOn(_ site: String, _ sel: [String]) { settings.hidden[site] = sel.isEmpty ? nil : sel }

    func isAdAllowed(site: String) -> Bool { settings.adAllowedSites.contains(site) }
    func toggleAdAllowed(site: String) {
        if let i = settings.adAllowedSites.firstIndex(of: site) { settings.adAllowedSites.remove(at: i) } else { settings.adAllowedSites.append(site) }
    }
}
