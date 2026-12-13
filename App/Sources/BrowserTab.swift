import Foundation
import WebKit
import UIKit
import JardasCore

enum JS {
    static func load(_ name: String) -> String {
        guard let u = Bundle.main.url(forResource: name, withExtension: "js"), let s = try? String(contentsOf: u) else { return "" }
        return s
    }
    static let bridge = load("bridge")
    static let detect = load("detect")
    static let cosmetic = load("cosmetic")
    static let episodes = load("episodes")
    static let zap = load("zap")
    static let autoplay = load("autoplay")
    static let current = load("current")
    static let epclick = load("epclick")
    static func click(_ n: Int) -> String { epclick.replacingOccurrences(of: "__N__", with: String(n)) }
    static var next: String { episodes + "(1)" }
    static var prev: String { episodes + "(-1)" }
}

let HOME_URL = "jardascast:home"

struct BlockedNotice: Equatable { let kind: String; let url: String }

/// What a tab needs from the screen around it.
protocol TabHost: AnyObject {
    func openInNewTab(_ url: String, privateTab: Bool)
    func videoStartedInPage(_ tab: BrowserTab)
    func zapResult(_ selector: String?)
    func castLink(_ url: String, from tab: BrowserTab)
    func downloadRequested(_ url: String, from tab: BrowserTab, suggestedName: String?)
}

/// Weak wrapper: WKUserContentController keeps its handlers alive.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

/// One browser tab. The home page is drawn natively; any other address lives in a WKWebView.
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    private static var nextId = 1
    let id: Int
    let isPrivate: Bool
    /// Hidden tab used to find the next episode's video: autoplays muted, never shown.
    let background: Bool
    weak var host: TabHost?
    private let store = Store.shared

    @Published var url: String
    @Published var title = ""
    @Published var progress: Double = 1
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var videos: [MediaItem] = []
    @Published var subtitles: [(String, [String: String])] = []
    @Published var blockedCount = 0
    @Published var blockedNotice: BlockedNotice?
    @Published var zapping = false
    @Published private(set) var webView: WKWebView?

    var isHome: Bool { url == HOME_URL }
    private var adActive = true
    private var appliedAd: Bool?
    private var lastPopupAttempt = Date.distantPast
    private var lastUserNav = Date.distantPast
    private var userAgent = ""
    private var probes = 0
    private var observers: [NSKeyValueObservation] = []
    private var navigatingTo: String?

    init(url: String = HOME_URL, isPrivate: Bool = false, background: Bool = false, host: TabHost? = nil) {
        BrowserTab.nextId += 1
        id = BrowserTab.nextId
        self.url = url
        self.isPrivate = isPrivate
        self.background = background
        self.host = host
        super.init()
        if url != HOME_URL { load(url) }
    }

    deinit { observers.removeAll() }

    // MARK: navigation

    func load(_ target: String) {
        if target == HOME_URL {
            url = HOME_URL; title = ""; videos = []; subtitles = []; webView?.stopLoading(); return
        }
        let wv = webView ?? makeWebView()
        if webView == nil { webView = wv }
        url = target
        videos = []; subtitles = []
        lastUserNav = Date()
        refreshAdState(for: target)
        if let u = URL(string: target) { wv.load(URLRequest(url: u)) }
    }

    func goBack() -> Bool {
        if !isHome, let wv = webView, wv.canGoBack { wv.goBack(); return true }
        if !isHome { load(HOME_URL); return true }
        return false
    }

    func goForward() {
        if let wv = webView, wv.canGoForward { wv.goForward() }
        else if isHome, let u = webView?.url?.absoluteString { url = u }
    }

    func reload() { if !isHome { webView?.reload() } }

    func destroy() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.removeFromSuperview()
        webView = nil
    }

    static func normalize(_ input: String) -> String {
        let t = input.trimmed()
        if t.isEmpty { return HOME_URL }
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }
        if !t.contains(" ") && t.contains("."), let h = URLComponents(string: "https://\(t)")?.host, h.contains(".") { return "https://\(t)" }
        return Store.shared.searchUrl(t)
    }

    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"
    static let androidUA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    func setIdentity(_ mode: String) {
        guard let wv = webView else { return }
        wv.customUserAgent = mode == "desktop" ? BrowserTab.desktopUA : mode == "android" ? BrowserTab.androidUA : nil
        readUserAgent()
        reload()
    }

    // MARK: web view

    private static let pool = WKProcessPool()

    private func makeWebView() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.processPool = BrowserTab.pool
        if isPrivate { c.websiteDataStore = .nonPersistent() }
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = background ? [] : .all
        c.applicationNameForUserAgent = "Version/18.1 Mobile/15E148 Safari/604.1"
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        if #available(iOS 15.4, *) { c.preferences.isElementFullscreenEnabled = true }
        c.defaultWebpagePreferences.preferredContentMode = .mobile
        let ucc = c.userContentController
        ucc.add(WeakHandler(self), name: "luma")
        installScripts(ucc, ads: adActive)
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: c)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.isOpaque = false
        wv.backgroundColor = UIColor(Theme.bg)
        if #available(iOS 16.4, *) { wv.isInspectable = false }
        switch store.settings.uaMode {
        case "desktop": wv.customUserAgent = BrowserTab.desktopUA
        case "android": wv.customUserAgent = BrowserTab.androidUA
        default: break
        }
        observers = [
            wv.observe(\.estimatedProgress) { [weak self] w, _ in DispatchQueue.main.async { self?.progress = w.estimatedProgress } },
            wv.observe(\.title) { [weak self] w, _ in DispatchQueue.main.async { self?.titleChanged(w.title ?? "") } },
            wv.observe(\.url) { [weak self] w, _ in DispatchQueue.main.async { self?.urlChanged(w) } },
            wv.observe(\.canGoBack) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoBack = w.canGoBack } },
            wv.observe(\.canGoForward) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoForward = w.canGoForward } },
        ]
        if !adRulesAttached { attachRules(wv) }
        AdBlockManager.shared.onReady { [weak self, weak wv] in if let w = wv { self?.attachRules(w) } }
        DispatchQueue.main.async { self.readUserAgent() }
        return wv
    }

    private var adRulesAttached = false

    private func installScripts(_ ucc: WKUserContentController, ads: Bool) {
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: JS.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: JS.detect, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if ads { ucc.addUserScript(WKUserScript(source: JS.cosmetic, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        if background { ucc.addUserScript(WKUserScript(source: JS.autoplay, injectionTime: .atDocumentEnd, forMainFrameOnly: false)) }
        appliedAd = ads
    }

    private func attachRules(_ wv: WKWebView) {
        let ucc = wv.configuration.userContentController
        ucc.removeAllContentRuleLists()
        if adActive { for l in AdBlockManager.shared.lists { ucc.add(l) } }
        adRulesAttached = adActive
    }

    private func readUserAgent() {
        webView?.evaluateJavaScript("navigator.userAgent") { [weak self] r, _ in if let s = r as? String { self?.userAgent = s } }
    }

    /// Whether ad blocking applies to [pageUrl] (on, and the site isn't exempted).
    func adBlockingFor(_ pageUrl: String) -> Bool {
        store.settings.adBlock && !store.isAdAllowed(site: AdBlock.baseDomain(hostOf(pageUrl)))
    }

    /// Re-evaluates ad blocking for the site about to be shown.
    func refreshAdState(for pageUrl: String) {
        guard pageUrl != HOME_URL else { return }
        let on = adBlockingFor(pageUrl)
        adActive = on
        guard let wv = webView else { return }
        if appliedAd != on {
            installScripts(wv.configuration.userContentController, ads: on)
            attachRules(wv)
        }
    }

    var site: String { AdBlock.baseDomain(hostOf(url)) }

    func toggleSiteAds() {
        store.toggleAdAllowed(site: site)
        refreshAdState(for: url)
        reload()
    }

    private func titleChanged(_ t: String) {
        title = t
        if !isPrivate && !background { store.updateTitle(url, t) }
        // Videos found before the title arrived get the page's name.
        if !t.isEmpty {
            for i in videos.indices where videos[i].title == (hostOf(url) ?? "") { videos[i].title = t }
        }
    }

    private func urlChanged(_ w: WKWebView) {
        guard let u = w.url?.absoluteString, u.hasPrefix("http") else { return }
        if u != url {
            let old = url
            let oldPath = old.before("#").before("?"), newPath = u.before("#").before("?")
            let epChanged = Episodes.guessNextUrl(old) != Episodes.guessNextUrl(u)
            url = u
            if oldPath != newPath || epChanged {
                // A new page, or a site that switched episodes in place: forget the old episode's videos
                // (keep what the new one loaded in the last 3 s).
                let cutoff = Date().addingTimeInterval(-3)
                videos.removeAll { (foundAt[$0.url] ?? .distantPast) < cutoff }
                for i in videos.indices { videos[i].pageUrl = u }
                subtitles = []; blockedCount = 0; blockedNotice = nil; probes = 0
                if Date().timeIntervalSince(introAt) > 3 { introStartMs = 0; introEndMs = 0; outroStartMs = 0 }
            }
            if !isPrivate && !background { store.recordVisit(u, title: w.title ?? "") }
        }
    }

    // MARK: videos

    /// When each video was found (a page that switches episodes in place drops the old ones).
    private var foundAt: [String: Date] = [:]
    private var introAt = Date.distantPast
    /// Where the intro and end credits are, when the site's player says (reset for each episode).
    private(set) var introStartMs: Int64 = 0
    private(set) var introEndMs: Int64 = 0
    private(set) var outroStartMs: Int64 = 0

    private func addVideo(_ src: String, mime: String, headers: [String: String], poster: String?, junk: String?) {
        if foundAt[src] == nil { foundAt[src] = Date() }
        if let i = videos.firstIndex(where: { $0.url == src }) {
            if junk == "Ad" && videos[i].junk == nil { videos[i].junk = junk }
            return
        }
        let item = MediaItem(url: src, title: title.isEmpty ? (hostOf(url) ?? url) : title, mimeType: mime, headers: headers, pageUrl: url, poster: poster, junk: junk)
        if mime.containsCI("mpegurl") && VideoDetector.looksLikeSegmentPlaylist(src) { videos.append(item) } else { videos.insert(item, at: 0) }
        addCookies(to: src)
        if mime.containsCI("mpegurl") && probes < 6 {
            probes += 1
            let page = url
            DispatchQueue.global(qos: .utility).async {
                guard let info = HlsRemux.probe(src, headers: headers) else { return }
                DispatchQueue.main.async {
                    guard self.url == page, let i = self.videos.firstIndex(where: { $0.url == src }) else { return }
                    self.videos[i].durationMs = info.durationMs
                    self.videos[i].height = info.height
                    self.videos[i].isLive = info.live || self.videos[i].isLive
                }
            }
        }
    }

    /// Sites often check cookies on the video too (including HttpOnly ones the page can't see).
    private func addCookies(to src: String) {
        guard let wv = webView, let host = hostOf(src)?.lowercased() else { return }
        wv.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            let match = cookies.filter { c in
                let d = c.domain.lowercased().removingPrefix(".")
                return host == d || host.hasSuffix("." + d)
            }
            guard !match.isEmpty, let self = self, let i = self.videos.firstIndex(where: { $0.url == src }) else { return }
            self.videos[i].headers["Cookie"] = match.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }

    func headers(referer: String) -> [String: String] {
        var h = ["Referer": referer]
        if !userAgent.isEmpty { h["User-Agent"] = userAgent }
        return h
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let o = m.body as? [String: Any], let t = o["t"] as? String else { return }
        switch t {
        case "media":
            guard let src = o["src"] as? String, src.hasPrefix("http") else { return }
            let hint = o["hint"] as? String ?? ""
            let frame = (o["frame"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil } ?? url
            let junk = VideoDetector.junkReason(src, pageUrl: url, frameUrl: frame, hint: hint)
            let poster = (o["poster"] as? String)?.nilIfBlank
            addVideo(src, mime: VideoDetector.mime(for: src, hint: hint), headers: headers(referer: frame), poster: poster, junk: junk)
        case "sub":
            guard let src = o["src"] as? String, VideoDetector.isSubtitle(src), !subtitles.contains(where: { $0.0 == src }), subtitles.count < 30 else { return }
            let frame = (o["frame"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil } ?? url
            subtitles.append((src, headers(referer: frame)))
        case "dur":
            guard let src = o["src"] as? String, let d = o["d"] as? Double, d.isFinite, d > 0 else { return }
            let abs = resolveURL(src, base: url)
            if let i = videos.firstIndex(where: { $0.url == abs || $0.url == src }), videos[i].durationMs == 0 { videos[i].durationMs = Int64(d * 1000) }
        case "popup":
            lastPopupAttempt = Date()
            blockedCount += 1; store.settings.adsBlockedTotal += 1
            let target = resolveURL(o["url"] as? String ?? "", base: url)
            if (o["trusted"] as? Bool) == true, target.hasPrefix("http"), !AdBlock.shared.isAd(hostOf(target)) {
                if AdBlock.baseDomain(hostOf(target)) == site { host?.openInNewTab(target, privateTab: isPrivate) }
                else { blockedNotice = BlockedNotice(kind: "pop-up", url: target) }
            }
        case "play":
            host?.videoStartedInPage(self)
        case "intro":
            guard let a = o["a"] as? Double, let b = o["b"] as? Double, b > a else { return }
            introStartMs = Int64(a * 1000); introEndMs = Int64(b * 1000); introAt = Date()
        case "outro":
            guard let a = o["a"] as? Double else { return }
            outroStartMs = Int64(a * 1000); introAt = Date()
        case "zap":
            zapping = false
            let sel = o["sel"] as? String ?? ""
            if sel.isEmpty { host?.zapResult(nil); return }
            store.setHiddenOn(site, store.hiddenOn(site) + [sel])
            host?.zapResult(sel)
        default: break
        }
    }

    /// Asks the page for its next and previous episode links.
    func findEpisodes(_ cb: @escaping (String?, String?) -> Void) { findEpisodeInfo { n, p, _ in cb(n, p) } }

    /// Next and previous episode, plus the episode number the page shows now (0 = unknown).
    func findEpisodeInfo(_ cb: @escaping (String?, String?, Int) -> Void) {
        let here = url
        guard let wv = webView else { cb(Episodes.guessNextUrl(here), Episodes.guessPrevUrl(here), 0); return }
        wv.evaluateJavaScript(JS.next) { n, _ in
            wv.evaluateJavaScript(JS.prev) { p, _ in
                wv.evaluateJavaScript(JS.current) { c, _ in
                    let cur = (c as? Int) ?? (c as? NSNumber)?.intValue ?? Int("\(c ?? "")") ?? 0
                    cb(Episodes.clean(n) ?? Episodes.guessNextUrl(here), Episodes.clean(p) ?? Episodes.guessPrevUrl(here), cur)
                }
            }
        }
    }

    /// The intro/credits times the site gave, copied onto [item].
    func withTimes(_ item: MediaItem) -> MediaItem {
        var it = item
        it.introStartMs = introStartMs; it.introEndMs = introEndMs; it.outroStartMs = outroStartMs
        return it
    }

    func startZap() { webView?.evaluateJavaScript(JS.zap); zapping = true }
    func hiddenCount() -> Int { store.hiddenOn(site).count }
    func unhideAll() { store.setHiddenOn(site, []); reload() }

    private func applyHidden(_ w: WKWebView) {
        if let js = Episodes.hideCssJS(store.hiddenOn(site)) { w.evaluateJavaScript(js) }
    }

    // MARK: WKNavigationDelegate

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = a.request.url else { decisionHandler(.cancel); return }
        let scheme = target.scheme?.lowercased() ?? ""
        let mainFrame = a.targetFrame?.isMainFrame ?? true
        if !["http", "https", "about", "blob", "data", "file"].contains(scheme) {
            // App-store / app links are what ad scripts fire. Only tel/mail links you tap are opened.
            if a.navigationType == .linkActivated && ["tel", "mailto", "sms"].contains(scheme) { UIApplication.shared.open(target) }
            else if mainFrame { noteBlocked() }
            decisionHandler(.cancel); return
        }
        if a.navigationType == .linkActivated || a.navigationType == .formSubmitted || a.navigationType == .backForward { lastUserNav = Date() }
        guard mainFrame, scheme.hasPrefix("http") else { decisionHandler(.allow); return }
        let dest = target.absoluteString
        if a.navigationType != .backForward { refreshAdState(for: dest) }
        guard adActive, !isHome else { decisionHandler(.allow); return }
        let cur = site, destSite = AdBlock.baseDomain(target.host)
        if destSite == cur { decisionHandler(.allow); return }
        let userDriven = a.navigationType == .linkActivated || a.navigationType == .formSubmitted || a.navigationType == .backForward || a.navigationType == .reload
        // A redirect chain right after you tapped something is normal; a page jumping elsewhere by itself isn't.
        let recentTap = Date().timeIntervalSince(lastUserNav) < 8
        let hijack = AdBlock.shared.isAd(target.host) ||
            (!userDriven && !recentTap) ||
            (Date().timeIntervalSince(lastPopupAttempt) < 2.5 && a.navigationType != .backForward) // "tab-under"
        if hijack {
            noteBlocked()
            if !AdBlock.shared.isAd(target.host) { blockedNotice = BlockedNotice(kind: "redirect", url: dest) }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !r.canShowMIMEType, let u = r.response.url?.absoluteString {
            let mime = r.response.mimeType ?? ""
            if mime.hasPrefix("video") || mime.hasPrefix("audio") || mime.containsCI("mpegurl") || VideoDetector.classify(u) != nil {
                addVideo(u, mime: mime.isEmpty ? MimeGuess.fromUrl(u) : mime, headers: headers(referer: url), poster: nil, junk: nil)
            } else if r.isForMainFrame {
                host?.downloadRequested(u, from: self, suggestedName: r.response.suggestedFilename)
            }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) {
        progress = 0.05
    }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        applyHidden(w)
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        progress = 1
        applyHidden(w)
        w.evaluateJavaScript("window.__lumaScan && window.__lumaScan()")
        canGoBack = w.canGoBack; canGoForward = w.canGoForward
    }

    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { progress = 1 }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { progress = 1 }

    /// The page engine crashed: reload once, then give up to the home page.
    private var crashes: [Date] = []
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        crashes = crashes.filter { Date().timeIntervalSince($0) < 30 } + [Date()]
        if crashes.count <= 2 { w.reload() } else { load(HOME_URL) }
    }

    private func noteBlocked() { blockedCount += 1; store.settings.adsBlockedTotal += 1 }

    // MARK: WKUIDelegate

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        lastPopupAttempt = Date()
        guard let target = a.request.url?.absoluteString, target.hasPrefix("http") else { noteBlocked(); return nil }
        let blocking = adActive || store.settings.blockPopups
        let tapped = a.navigationType == .linkActivated
        if !blocking { host?.openInNewTab(target, privateTab: isPrivate); return nil }
        if AdBlock.shared.isAd(hostOf(target)) || !tapped { noteBlocked(); return nil }
        if AdBlock.baseDomain(hostOf(target)) == site { host?.openInNewTab(target, privateTab: isPrivate) }
        else { noteBlocked(); blockedNotice = BlockedNotice(kind: "pop-up", url: target) }
        return nil
    }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        // Pages' alert() boxes are mostly ad bait; show them only on the page you're looking at, and quietly.
        completionHandler()
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(false)
    }

    @available(iOS 15.0, *)
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    /// Long-press a link: new tab, private tab, cast, copy, share.
    func webView(_ w: WKWebView, contextMenuConfigurationForElement info: WKContextMenuElementInfo, completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        guard let link = info.linkURL?.absoluteString, link.hasPrefix("http") else { completionHandler(nil); return }
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var items: [UIMenuElement] = [
                UIAction(title: "Open in new tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.host?.openInNewTab(link, privateTab: false) },
                UIAction(title: "Open in private tab", image: UIImage(systemName: "eye.slash")) { [weak self] _ in self?.host?.openInNewTab(link, privateTab: true) },
            ]
            if VideoDetector.classify(link) != nil {
                items.insert(UIAction(title: "Cast this video", image: UIImage(systemName: "tv")) { [weak self] _ in
                    guard let self = self else { return }
                    self.host?.castLink(link, from: self)
                }, at: 0)
            }
            items.append(UIAction(title: "Copy link", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = link })
            items.append(UIAction(title: "Download", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
                guard let self = self else { return }
                self.host?.downloadRequested(link, from: self, suggestedName: nil)
            })
            return UIMenu(title: link, children: items)
        })
    }

    /// A media item for a link (long-press "Cast this video").
    func item(forLink link: String) -> MediaItem {
        MediaItem(url: link, title: title.isEmpty ? (hostOf(link) ?? link) : title, mimeType: VideoDetector.classify(link), headers: headers(referer: url), pageUrl: url)
    }
}
