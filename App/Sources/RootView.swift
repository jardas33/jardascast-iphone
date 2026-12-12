import SwiftUI
import WebKit
import JardasCore

/// Hosts the current tab's web page.
struct WebViewHost: UIViewRepresentable {
    @ObservedObject var tab: BrowserTab

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = UIColor(Theme.bg)
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        guard let wv = tab.webView else { v.subviews.forEach { $0.removeFromSuperview() }; return }
        if wv.superview !== v {
            v.subviews.forEach { $0.removeFromSuperview() }
            wv.removeFromSuperview()
            wv.frame = v.bounds
            wv.alpha = 1
            wv.isUserInteractionEnabled = true
            wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.addSubview(wv)
        }
    }
}

struct RootView: View {
    @ObservedObject var model = AppModel.shared
    @ObservedObject var cast = CastManager.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabScreen(tab: model.tab)
            .background(Theme.bg.ignoresSafeArea())
            .sheet(item: $model.sheet) { s in
                SheetContent(sheet: s).preferredColorScheme(.dark).tint(Theme.accent)
            }
            .fullScreenCover(item: $model.phonePlay) { p in
                ZStack(alignment: .topLeading) {
                    PhonePlayerView(item: p.item, startMs: p.startMs).ignoresSafeArea()
                    Button { model.phonePlay = nil } label: {
                        Image(systemName: "xmark").font(.headline).padding(12).background(.black.opacity(0.5)).clipShape(Circle())
                    }.padding(.leading, 16).padding(.top, 8)
                }
                .background(Color.black.ignoresSafeArea())
            }
            .overlay(alignment: .bottom) {
                if let t = model.toast {
                    Text(t).font(.subheadline).foregroundColor(Theme.text).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.surface2).clipShape(Capsule()).padding(.bottom, cast.player != nil ? 90 : 30)
                        .transition(.opacity).onTapGesture { model.toast = nil }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.toast)
            .onChange(of: phase) { p in
                if p == .background { model.saveTabs(); Store.shared.saveNow(); cast.setBackground(true) }
                if p == .active { cast.setBackground(false) }
            }
            .alert("Restore your tabs?", isPresented: $model.showRestore) {
                Button("Restore") { model.restoreSaved() }
                Button("Not now", role: .cancel) { model.showRestore = false }
            } message: { Text("You had \(Store.shared.settings.savedTabs.count) tabs open last time.") }
    }
}

/// The screen for one tab: address bar, page (or home), found-videos button, mini remote.
struct TabScreen: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var model = AppModel.shared
    @ObservedObject var cast = CastManager.shared

    var realVideos: [MediaItem] { tab.videos.filter { !$0.isJunk } }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(tab: tab)
            ZStack(alignment: .top) {
                if tab.isHome { HomeView() } else { WebViewHost(tab: tab).ignoresSafeArea(edges: .bottom) }
                if !tab.isHome && tab.progress < 1 {
                    ProgressView(value: tab.progress).progressViewStyle(.linear).tint(Theme.accent).frame(height: 2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !tab.isHome && !tab.videos.isEmpty {
                    Button { model.sheet = .videos } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.rectangle.fill")
                            Text(realVideos.isEmpty ? "\(tab.videos.count)" : "\(realVideos.count)").bold()
                        }
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .background(realVideos.isEmpty ? Theme.surface2 : Theme.accent)
                        .foregroundColor(realVideos.isEmpty ? Theme.text : Color(red: 0, green: 0.13, blue: 0.1))
                        .clipShape(Capsule()).shadow(radius: 6)
                    }
                    .padding(18)
                    .accessibilityLabel("Videos found")
                }
            }
            if let n = tab.blockedNotice {
                HStack {
                    Image(systemName: "hand.raised.fill").foregroundColor(Theme.amber)
                    Text("Blocked a \(n.kind) to \(hostOf(n.url) ?? n.url)").font(.footnote).lineLimit(1)
                    Spacer()
                    Button("Open") { model.newTab(n.url); tab.blockedNotice = nil }.font(.footnote.bold())
                    Button { tab.blockedNotice = nil } label: { Image(systemName: "xmark").font(.footnote) }
                }
                .padding(.horizontal, 14).padding(.vertical, 8).background(Theme.surface1)
            }
            if cast.player != nil { MiniPlayer() }
        }
        .foregroundColor(Theme.text)
    }
}

struct TopBar: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var model = AppModel.shared
    @ObservedObject var cast = CastManager.shared
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { model.sheet = .menu } label: { Image(systemName: "line.3.horizontal").font(.title3) }
            HStack {
                if tab.isPrivate { Image(systemName: "eye.slash").foregroundColor(Theme.muted) }
                TextField("Search or type URL", text: $text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.webSearch)
                    .submitLabel(.go).focused($editing)
                    .onSubmit { model.open(text); editing = false }
                if editing && !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Theme.muted) }
                } else if !tab.isHome {
                    Button { tab.reload() } label: { Image(systemName: "arrow.clockwise").foregroundColor(Theme.muted) }
                } else {
                    Image(systemName: "magnifyingglass").foregroundColor(Theme.muted)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Theme.surface1).clipShape(RoundedRectangle(cornerRadius: 12))
            Button { model.sheet = .tabs } label: {
                Text("\(model.tabs.count)").font(.footnote.bold()).frame(width: 24, height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.text, lineWidth: 2))
            }
            Button { model.sheet = cast.player != nil ? .remote : .devices } label: {
                Image(systemName: cast.player != nil ? "tv.inset.filled" : "tv").font(.title3)
                    .foregroundColor(cast.player != nil ? Theme.accent : Theme.text)
            }
            Menu {
                if !tab.isHome {
                    Button { _ = tab.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    Button { tab.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    Button { Store.shared.toggleBookmark(tab.url, title: tab.title); model.objectWillChange.send() } label: {
                        Label(Store.shared.isBookmarked(tab.url) ? "Remove bookmark" : "Bookmark", systemImage: Store.shared.isBookmarked(tab.url) ? "star.fill" : "star")
                    }
                    Button { tab.toggleSiteAds() } label: {
                        Label(Store.shared.isAdAllowed(site: tab.site) ? "Block ads on this site" : "Allow ads on this site (if it breaks)", systemImage: "shield.lefthalf.filled")
                    }
                    Button { tab.startZap(); model.showToast("Tap the box you want to hide") } label: { Label("Hide something on this page", systemImage: "eye.slash") }
                    if tab.hiddenCount() > 0 { Button { tab.unhideAll() } label: { Label("Show hidden boxes (\(tab.hiddenCount()))", systemImage: "eye") } }
                    Menu {
                        ForEach([("iphone", "iPhone"), ("android", "Android"), ("desktop", "Desktop")], id: \.0) { m in
                            Button(m.1) { Store.shared.settings.uaMode = m.0; tab.setIdentity(m.0) }
                        }
                    } label: { Label("Browse as…", systemImage: "desktopcomputer") }
                    ShareLink(item: tab.url) { Label("Share page", systemImage: "square.and.arrow.up") }
                    Button { UIPasteboard.general.string = tab.url } label: { Label("Copy address", systemImage: "doc.on.doc") }
                    Divider()
                }
                Button { model.newTab() } label: { Label("New tab", systemImage: "plus.square") }
                Button { model.newTab(privateTab: true) } label: { Label("New private tab", systemImage: "eye.slash") }
                if tab.blockedCount > 0 { Text("Blocked on this page: \(tab.blockedCount)") }
            } label: { Image(systemName: "ellipsis").font(.title3).frame(width: 26, height: 30) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.bg)
        .onAppear { text = tab.isHome ? "" : tab.url }
        .onChange(of: tab.url) { u in if !editing { text = u == HOME_URL ? "" : u } }
        .onChange(of: model.current) { _ in text = model.tab.isHome ? "" : model.tab.url }
        .onChange(of: editing) { e in if e && !tab.isHome { DispatchQueue.main.async { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) } } }
    }
}

struct MiniPlayer: View {
    @ObservedObject var cast = CastManager.shared
    @ObservedObject var model = AppModel.shared

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tv.inset.filled").foregroundColor(Theme.accent).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(cast.state.item?.title ?? "Connected").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(statusText(cast.state.status)) · \(cast.player?.deviceName ?? "")").font(.caption).foregroundColor(Theme.muted).lineLimit(1)
            }
            Spacer()
            if cast.state.item != nil {
                Button { cast.togglePlay() } label: {
                    Image(systemName: cast.state.status == .playing || cast.state.status == .buffering ? "pause.fill" : "play.fill").font(.title2)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Theme.surface1)
        .contentShape(Rectangle())
        .onTapGesture { model.sheet = .remote }
    }
}

func statusText(_ s: PlayStatus) -> String {
    switch s {
    case .idle: return "Ready"; case .loading: return "Loading"; case .buffering: return "Buffering"; case .playing: return "Playing"
    case .paused: return "Paused"; case .ended: return "Finished"; case .error: return "Problem"
    }
}

struct SheetContent: View {
    let sheet: Sheet
    var body: some View {
        switch sheet {
        case .videos: VideosSheet()
        case .devices: DevicePicker()
        case .remote: RemoteView()
        case .tabs: TabsView()
        case .menu: MenuView()
        case .settings: NavigationStack { SettingsView() }
        case .bookmarks: NavigationStack { SitesList(kind: .bookmarks) }
        case .history: NavigationStack { SitesList(kind: .history) }
        case .recent: NavigationStack { RecentView() }
        case .playlist: NavigationStack { PlaylistView() }
        case .downloads: NavigationStack { DownloadsView() }
        case .files: NavigationStack { FilesView() }
        case .iptv: NavigationStack { IptvView() }
        case .renew: NavigationStack { RenewView() }
        case .forLove: NavigationStack { LoveAllView() }
        }
    }
}
