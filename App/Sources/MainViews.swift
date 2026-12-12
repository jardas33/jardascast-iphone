import SwiftUI
import JardasCore

struct Logo: View {
    var body: some View {
        ZStack {
            Image(systemName: "play.fill").font(.system(size: 34)).foregroundColor(Theme.accent).offset(x: 8, y: -8)
            Image(systemName: "dot.radiowaves.up.forward").font(.system(size: 18, weight: .bold)).foregroundColor(Theme.amber)
                .rotationEffect(.degrees(-90)).offset(x: -12, y: 12)
        }.frame(width: 64, height: 64)
    }
}

struct Favicon: View {
    let site: String
    var body: some View {
        let letter = String((site.removingPrefix("www.").first ?? "?")).uppercased()
        let hues: [Color] = [Theme.accent, Color(red: 0.55, green: 0.65, blue: 1), Color(red: 0.75, green: 0.6, blue: 1), Theme.amber, Color(red: 1, green: 0.55, blue: 0.55)]
        let c = hues[abs(site.hashValue) % hues.count]
        Text(letter).font(.headline).foregroundColor(c).frame(width: 40, height: 40).background(c.opacity(0.18)).clipShape(Circle())
    }
}

struct HomeView: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var model = AppModel.shared
    @State private var tab = 0
    @State private var logoTaps = 0
    @State private var lastTap = Date.distantPast

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Logo().onTapGesture {
                        // 5 quick taps (at most ~1.2 s apart), same as the Android app.
                        if Date().timeIntervalSince(lastTap) > 1.2 { logoTaps = 0 }
                        lastTap = Date()
                        logoTaps += 1
                        if logoTaps >= 5 && Love.available {
                            logoTaps = 0
                            store.settings.loveUnlocked = true
                            store.settings.loveMode.toggle()
                            model.showToast(store.settings.loveMode ? "\(Love.name) mode on 💕" : "\(Love.name) mode off")
                        }
                    }
                    Text(store.settings.loveMode && Love.available ? "Jardascast 💕" : "Jardascast").font(.system(size: 34, weight: .bold)).foregroundColor(store.settings.loveMode && Love.available ? Love.pink : Theme.accent)
                    Text(store.settings.videosCast > 0 ? "You've played \(store.settings.videosCast) videos. No ads, ever." : "Find a video on any site, then tap Cast. No ads, ever.")
                        .font(.subheadline).foregroundColor(Theme.muted).multilineTextAlignment(.center)
                }.padding(.top, 24)

                if store.settings.loveMode && Love.available { LoveHeader() }

                if let d = Signing.daysLeft, d <= 2 {
                    Button { model.sheet = .renew } label: {
                        HStack { Image(systemName: "clock.badge.exclamationmark"); Text(d == 0 ? "Renew Jardascast today" : "Renew Jardascast within \(d) day\(d == 1 ? "" : "s")"); Spacer(); Image(systemName: "chevron.right") }
                            .padding(14).background(Theme.amber.opacity(0.18)).foregroundColor(Theme.amber).clipShape(RoundedRectangle(cornerRadius: 12))
                    }.padding(.horizontal)
                }

                let cont = store.continueWatching
                if !cont.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Continue watching").font(.headline).foregroundColor(Theme.accent).padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(cont) { it in
                                    Button { model.castItem(it) } label: { ContinueCard(item: it, progress: store.progressOf(it) ?? 0) }
                                        .contextMenu {
                                            Button { model.playOnPhone(it) } label: { Label("Play on iPhone", systemImage: "iphone") }
                                            Button { if let p = it.pageUrl { model.open(p) } } label: { Label("Open page", systemImage: "safari") }
                                            Button(role: .destructive) { store.clearPosition(it) } label: { Label("Remove", systemImage: "trash") }
                                        }
                                }
                            }.padding(.horizontal)
                        }
                    }
                }

                VStack(spacing: 0) {
                    Picker("", selection: $tab) { Text("Most visited").tag(0); Text("Bookmarks").tag(1) }.pickerStyle(.segmented).padding(12)
                    let list = tab == 0 ? store.mostVisited() : store.bookmarks
                    if list.isEmpty {
                        Text(tab == 0 ? "Sites you visit show up here." : "Tap ⋯ > Bookmark on a page to keep it here.")
                            .font(.subheadline).foregroundColor(Theme.muted).padding(24)
                    }
                    ForEach(list) { e in
                        Button { model.open(e.url) } label: {
                            HStack(spacing: 14) {
                                Favicon(site: hostOf(e.url) ?? e.title)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.title.isEmpty ? (hostOf(e.url) ?? e.url) : e.title).lineLimit(1).foregroundColor(Theme.text)
                                    Text(e.url).font(.caption).foregroundColor(Theme.muted).lineLimit(1)
                                }
                                Spacer()
                            }.padding(.horizontal, 16).padding(.vertical, 10)
                        }
                        .contextMenu {
                            Button { model.newTab(e.url) } label: { Label("Open in new tab", systemImage: "plus.square") }
                            if tab == 1 { Button(role: .destructive) { store.removeBookmark(e.url) } label: { Label("Remove bookmark", systemImage: "trash") } }
                            else { Button(role: .destructive) { store.removeHistory(e.url) } label: { Label("Remove", systemImage: "trash") } }
                        }
                    }
                }
                .background(Theme.surface1).clipShape(RoundedRectangle(cornerRadius: 14)).padding(.horizontal)
                Spacer(minLength: 40)
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }
}

struct ContinueCard: View {
    let item: MediaItem
    let progress: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(colors: [Theme.accent.opacity(0.25), Theme.surface2, Theme.amber.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let p = item.poster, let u = URL(string: p) {
                    AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                }
                Image(systemName: "play.fill").font(.system(size: 34)).foregroundColor(Theme.accent.opacity(0.8))
            }
            .frame(width: 200, height: 112).clipped()
            ProgressView(value: progress).tint(Theme.accent)
            Text(item.title).font(.subheadline).foregroundColor(Theme.text).lineLimit(2).multilineTextAlignment(.leading).padding(10)
                .frame(width: 200, alignment: .leading)
        }
        .background(Theme.surface1).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// Videos found on the page.
struct VideosSheet: View {
    @ObservedObject var model = AppModel.shared
    @State private var showJunk = false

    var body: some View {
        let tab = model.tab
        let real = tab.videos.filter { !$0.isJunk }, junk = tab.videos.filter { $0.isJunk }
        NavigationStack {
            List {
                if real.isEmpty {
                    Text("Only ads or previews so far. Press play on the page's video, and it shows up here.").foregroundColor(Theme.muted)
                }
                ForEach(real) { v in VideoRow(item: v) }
                if !junk.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showJunk) {
                            ForEach(junk) { v in VideoRow(item: v) }
                        } label: { Text("Probably ads or previews (\(junk.count))").foregroundColor(Theme.muted) }
                    }
                }
                if !tab.subtitles.isEmpty {
                    Section("Subtitles on this page") {
                        ForEach(tab.subtitles.indices, id: \.self) { i in Text(tab.subtitles[i].0.urlPath.afterLast("/")).font(.footnote).foregroundColor(Theme.muted) }
                    }
                }
            }
            .navigationTitle("Videos found").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.sheet = nil } } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct VideoRow: View {
    let item: MediaItem
    @ObservedObject var model = AppModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Tag(item.kindLabel, Theme.accent)
                if let q = item.qualityHint { Tag(q, Theme.amber) }
                if item.isLive { Tag("LIVE", .red) }
                if item.durationMs > 0 { Text(formatTime(item.durationMs)).font(.caption).foregroundColor(Theme.muted) }
                if let j = item.junkLabel { Text(j).font(.caption).foregroundColor(Theme.amber) }
            }
            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text(item.url).font(.caption2).foregroundColor(Theme.muted).lineLimit(1)
            HStack(spacing: 10) {
                Button { model.castItem(item) } label: { Label("Cast", systemImage: "tv").font(.subheadline.bold()) }.buttonStyle(.borderedProminent)
                Button { model.playOnPhone(item) } label: { Label("Phone", systemImage: "iphone") }.buttonStyle(.bordered)
                Menu {
                    Button { Store.shared.addToPlaylist(item); model.showToast("Added to playlist") } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
                    Button { Downloads.shared.start(item); model.showToast("Downloading… see Menu > Downloads") } label: { Label("Download", systemImage: "arrow.down.circle") }
                    Button { UIPasteboard.general.string = item.url } label: { Label("Copy video address", systemImage: "doc.on.doc") }
                    ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            }
        }
        .padding(.vertical, 4)
    }
}

struct Tag: View {
    let text: String, color: Color
    init(_ t: String, _ c: Color) { text = t; color = c }
    var body: some View { Text(text).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.18)).foregroundColor(color).clipShape(Capsule()) }
}

/// Pick a TV.
struct DevicePicker: View {
    @ObservedObject var cast = CastManager.shared
    @ObservedObject var model = AppModel.shared
    @State private var address = ""
    @State private var adding = false
    @State private var showFireTv = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if cast.devices.isEmpty {
                        HStack { ProgressView(); Text(cast.scanning ? "Looking for TVs on your Wi-Fi…" : "No TVs found yet.").foregroundColor(Theme.muted) }
                    }
                    ForEach(cast.devices) { d in
                        Button { model.connect(d) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: d.icon).font(.title2).foregroundColor(Theme.accent).frame(width: 34)
                                VStack(alignment: .leading) {
                                    Text(d.name).foregroundColor(Theme.text)
                                    Text(d.kind + (cast.isLastTv(d) ? " · last used" : "")).font(.caption).foregroundColor(Theme.muted)
                                }
                                Spacer()
                                if cast.connecting == d.name { ProgressView() }
                            }
                        }
                    }
                } header: { Text("TVs on your Wi-Fi") } footer: {
                    Text("Works with Chromecast and Google TV, LG, Samsung, Sony and other smart TVs, Roku, and Fire TV with the free Jardascast TV app. Your iPhone and TV must be on the same Wi-Fi. If iOS asks about the local network, tap Allow.")
                }
                Section("Don't see your TV?") {
                    Button { cast.startDiscovery() } label: { Label("Search again", systemImage: "arrow.clockwise") }
                    HStack {
                        TextField("TV address, e.g. 192.168.1.40", text: $address).keyboardType(.decimalPad)
                        Button(adding ? "…" : "Add") {
                            adding = true
                            cast.addTv(address: address) { name in
                                adding = false
                                model.showToast(name.map { "Added \($0)" } ?? "Nothing answered at that address")
                            }
                        }.disabled(address.isEmpty || adding)
                    }
                    Button { showFireTv = true } label: { Label("Fire TV or Android TV: install Jardascast TV", systemImage: "flame") }
                }
            }
            .navigationTitle("Cast to").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { cast.cancelPending(); model.castAfterPick = nil; model.sheet = nil } } }
            .sheet(isPresented: $showFireTv) { FireTvHelp().presentationDetents([.medium, .large]) }
        }
        .onAppear { cast.startDiscovery() }
    }
}

struct FireTvHelp: View {
    var body: some View {
        let url = RelayServer.shared.tvAppUrl()
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Jardascast TV for Fire TV").font(.title2.bold())
                Text("Fire TV (and your Toshiba Fire TV) can't receive casts by themselves. The free Jardascast TV app fixes that and also plays sites that need special headers.")
                Text("1. On the Fire TV, install the free **Downloader** app from the Amazon store.")
                Text("2. Fire TV Settings > My Fire TV > Developer options > Install unknown apps > Downloader: On.")
                Text("3. Keep this screen open, then type this address into Downloader:")
                Text(url ?? "Connect your iPhone to Wi-Fi first").font(.title3.monospaced().bold()).foregroundColor(Theme.accent).textSelection(.enabled)
                Text("4. Install, open Jardascast on the TV once, and it shows up in the Cast list.")
            }.padding()
        }
    }
}

struct TabsView: View {
    @ObservedObject var model = AppModel.shared
    let cols = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: cols, spacing: 12) {
                    ForEach(Array(model.tabs.enumerated()), id: \.element.id) { i, t in
                        Button { model.select(i); model.sheet = nil } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    if t.isPrivate { Image(systemName: "eye.slash").font(.caption) }
                                    Text(t.isHome ? "Home" : (t.title.isEmpty ? (hostOf(t.url) ?? t.url) : t.title)).font(.subheadline.bold()).lineLimit(2)
                                    Spacer()
                                    Button { model.closeTab(t) } label: { Image(systemName: "xmark").font(.caption.bold()).padding(6) }
                                }
                                Text(t.isHome ? "" : (hostOf(t.url) ?? "")).font(.caption).foregroundColor(Theme.muted).lineLimit(1)
                                Spacer()
                                if !t.videos.isEmpty { Label("\(t.videos.filter { !$0.isJunk }.count)", systemImage: "play.rectangle").font(.caption).foregroundColor(Theme.accent) }
                            }
                            .padding(12).frame(height: 120)
                            .background(i == model.current ? Theme.accent.opacity(0.15) : Theme.surface1)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(i == model.current ? Theme.accent : .clear, lineWidth: 2))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .foregroundColor(Theme.text)
                        }
                    }
                }.padding()
            }
            .navigationTitle("\(model.tabs.count) tabs").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close all", role: .destructive) { model.closeAll(); model.sheet = nil } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { model.newTab(privateTab: true); model.sheet = nil } label: { Image(systemName: "eye.slash") }
                    Button { model.newTab(); model.sheet = nil } label: { Image(systemName: "plus") }
                }
            }
        }
    }
}

struct MenuView: View {
    @ObservedObject var model = AppModel.shared
    @ObservedObject var downloads = Downloads.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Home", "house") { model.open(Store.shared.settings.homePage ?? HOME_URL); if Store.shared.settings.homePage == nil { model.tab.load(HOME_URL) } }
                    row("Bookmarks", "star") { model.sheet = .bookmarks }
                    row("History", "clock") { model.sheet = .history }
                }
                Section {
                    row("Recent media", "play.circle") { model.sheet = .recent }
                    row("Playlist", "music.note.list") { model.sheet = .playlist }
                    row("IPTV", "antenna.radiowaves.left.and.right") { model.sheet = .iptv }
                    row("Phone files", "photo.on.rectangle") { model.sheet = .files }
                    row("Downloads" + (downloads.jobs.contains { !$0.done && $0.error == nil } ? " (working)" : ""), "arrow.down.circle") { model.sheet = .downloads }
                }
                if Store.shared.settings.loveMode && Love.available {
                    Section { row("For \(Love.name) 💕", "heart.fill") { model.sheet = .forLove } }
                }
                Section {
                    row("Settings", "gearshape") { model.sheet = .settings }
                    if let d = Signing.daysLeft { row("Renew app (\(d) day\(d == 1 ? "" : "s") left)", "arrow.triangle.2.circlepath") { model.sheet = .renew } }
                }
            }
            .navigationTitle("Jardascast").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.sheet = nil } } }
        }
        .presentationDetents([.medium, .large])
    }

    func row(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button {
            model.sheet = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { action() }
        } label: { Label(title, systemImage: icon).foregroundColor(Theme.text) }
    }
}
