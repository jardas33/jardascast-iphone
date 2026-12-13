import SwiftUI
import Combine
import JardasCore

enum Theme {
    static let accent = Color(red: 0x2B / 255, green: 0xD4 / 255, blue: 0xB4 / 255)
    static let amber = Color(red: 1, green: 0xC8 / 255, blue: 0x57 / 255)
    static let bg = Color(red: 0x0F / 255, green: 0x14 / 255, blue: 0x17 / 255)
    static let surface1 = Color(red: 0x17 / 255, green: 0x20 / 255, blue: 0x24 / 255)
    static let surface2 = Color(red: 0x1F / 255, green: 0x2B / 255, blue: 0x30 / 255)
    static let text = Color(red: 0xE3 / 255, green: 0xEC / 255, blue: 0xEA / 255)
    static let muted = Color(red: 0xA9 / 255, green: 0xBA / 255, blue: 0xB6 / 255)
    static let outline = Color(red: 0x3A / 255, green: 0x4A / 255, blue: 0x50 / 255)
}

enum Sheet: Identifiable, Equatable {
    case forLove, videos, devices, remote, tabs, menu, settings, bookmarks, history, recent, playlist, downloads, files, iptv, renew
    var id: String { "\(self)" }
}

struct PhonePlay: Identifiable { let id = UUID(); let item: MediaItem; let startMs: Int64 }

/// The browser's tabs, which sheet is open, and the glue between pages and casting.
final class AppModel: ObservableObject, TabHost {
    static let shared = AppModel()
    let store = Store.shared
    let cast = CastManager.shared

    @Published var tabs: [BrowserTab] = []
    @Published var current = 0
    @Published var sheet: Sheet?
    @Published var phonePlay: PhonePlay?
    @Published var toast: String?
    /// Video waiting for a TV choice (the picker is open for it).
    @Published var castAfterPick: MediaItem?
    @Published var showRestore = false
    private var bag: [AnyCancellable] = []
    private var tabBag: AnyCancellable?

    var tab: BrowserTab { tabs[safe: current] ?? tabs[0] }

    init() {
        let saved = store.settings.savedTabs
        if !saved.isEmpty && !store.settings.alwaysRestoreTabs { showRestore = true }
        if store.settings.alwaysRestoreTabs && !saved.isEmpty {
            tabs = saved.map { BrowserTab(url: $0) }
        } else {
            tabs = [BrowserTab(url: store.settings.homePage ?? HOME_URL)]
        }
        tabs.forEach { $0.host = self }
        cast.$notice.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] n in
            self?.showToast(n); self?.cast.notice = nil
        }.store(in: &bag)
        watchTab()
    }

    /// Re-publish when the visible tab changes something (title, videos…).
    private func watchTab() {
        tabBag = tab.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func select(_ i: Int) { current = max(0, min(i, tabs.count - 1)); watchTab() }

    func saveTabs() {
        store.settings.savedTabs = tabs.filter { !$0.isPrivate && !$0.isHome }.map(\.url)
        store.saveNow()
    }

    func restoreSaved() {
        let saved = store.settings.savedTabs
        showRestore = false
        guard !saved.isEmpty else { return }
        let fresh = saved.map { BrowserTab(url: $0, host: self) }
        if tabs.count == 1 && tabs[0].isHome { tabs = fresh } else { tabs += fresh }
        select(tabs.count - 1)
    }

    func newTab(_ url: String = HOME_URL, privateTab: Bool = false) {
        let t = BrowserTab(url: url, isPrivate: privateTab, host: self)
        tabs.append(t)
        select(tabs.count - 1)
    }

    func closeTab(_ t: BrowserTab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        t.destroy()
        tabs.remove(at: i)
        if tabs.isEmpty { tabs = [BrowserTab(url: HOME_URL, host: self)] }
        select(min(current, tabs.count - 1))
        saveTabs()
    }

    func closeAll() {
        tabs.forEach { $0.destroy() }
        tabs = [BrowserTab(url: HOME_URL, host: self)]
        select(0); saveTabs()
    }

    func open(_ input: String) {
        tab.load(BrowserTab.normalize(input))
        objectWillChange.send()
        saveTabs()
    }

    func showToast(_ s: String) {
        toast = s
        let mine = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in if self?.toast == mine { self?.toast = nil } }
    }

    // MARK: casting

    /// Cast button on a video: play on the connected TV, or open the picker first.
    func castItem(_ item: MediaItem, from t: BrowserTab? = nil) {
        var it = item
        if it.subtitleUrl == nil, let s = (t ?? tab).subtitles.first { it.subtitleUrl = s.0 }
        let source = t ?? tab
        if cast.player != nil {
            startCast(it, source: source)
            sheet = .remote
        } else {
            castAfterPick = it
            pendingSource = source
            sheet = .devices
        }
    }

    private weak var pendingSource: BrowserTab?

    /// After a TV is picked in the device list.
    func connect(_ d: CastDevice) {
        cast.connect(d)
        if let it = castAfterPick {
            castAfterPick = nil
            startCast(it, source: pendingSource)
            sheet = .remote
        } else { sheet = nil }
    }

    private func startCast(_ item: MediaItem, source: BrowserTab?) {
        cast.setEpisodes(nil, nil)
        if store.settings.loveMode, Love.available, let n = Love.castNotes.randomElement() { showToast(n) }
        // Ask the page which episode it shows now (sites that switch episodes in place keep an old
        // title), where the next / previous ones are, and where the intro is.
        if let t = source, !t.isHome, item.pageUrl == t.url || t.videos.contains(where: { $0.url == item.url }) {
            t.findEpisodeInfo { [weak self] n, p, cur in
                guard let self = self else { return }
                self.cast.setEpisodes(n, p)
                var titled = t.withTimes(item)
                titled.title = Episodes.niceTitle(t.title.isEmpty ? item.title : t.title, current: cur)
                titled.pageUrl = t.url
                self.cast.cast(titled)
            }
            return
        }
        if let page = item.pageUrl { cast.setEpisodes(Episodes.guessNextUrl(page), Episodes.guessPrevUrl(page)) }
        var titled = item
        titled.title = Episodes.niceTitle(item.title)
        cast.cast(titled)
    }

    func playOnPhone(_ item: MediaItem) {
        sheet = nil
        let start = item.isLive ? 0 : store.resumeFor(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.phonePlay = PhonePlay(item: item, startMs: start) }
    }

    // MARK: TabHost

    func openInNewTab(_ url: String, privateTab: Bool) { newTab(url, privateTab: privateTab); saveTabs() }

    func videoStartedInPage(_ t: BrowserTab) {
        // A page started playing while a TV is connected: offer to send it there.
        guard cast.player != nil, t === tab, let v = VideoDetector.pickMain(t.videos) else { return }
        if cast.nowPlaying?.url != v.url { showToast("Tap the cast button to play this on \(cast.player?.deviceName ?? "the TV")") }
    }

    func zapResult(_ selector: String?) { showToast(selector == nil ? "That's the video player, so it stays." : "Hidden. It stays hidden on this site.") }

    func castLink(_ url: String, from t: BrowserTab) { castItem(t.item(forLink: url), from: t) }

    func downloadRequested(_ url: String, from t: BrowserTab, suggestedName: String?) {
        let item = MediaItem(url: url, title: suggestedName ?? (t.title.isEmpty ? url.urlPath.afterLast("/") : t.title), headers: t.headers(referer: t.url), pageUrl: t.url)
        Downloads.shared.start(item)
        showToast("Downloading… see Menu > Downloads")
    }
}
