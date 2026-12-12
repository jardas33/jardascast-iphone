import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import JardasCore

struct DoneButton: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { AppModel.shared.sheet = nil } }
    }
}

enum SitesKind { case bookmarks, history }

struct SitesList: View {
    let kind: SitesKind
    @ObservedObject var store = Store.shared
    @ObservedObject var model = AppModel.shared
    @State private var query = ""
    @State private var confirmClear = false

    var body: some View {
        let all = kind == .bookmarks ? store.bookmarks : store.history
        let list = query.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query) }
        List {
            if list.isEmpty { Text(kind == .bookmarks ? "No bookmarks yet." : "Nothing here yet.").foregroundColor(Theme.muted) }
            ForEach(list) { e in
                Button { model.sheet = nil; model.open(e.url) } label: {
                    HStack(spacing: 12) {
                        Favicon(site: hostOf(e.url) ?? "")
                        VStack(alignment: .leading) {
                            Text(e.title.isEmpty ? e.url : e.title).lineLimit(1).foregroundColor(Theme.text)
                            Text(e.url).font(.caption).foregroundColor(Theme.muted).lineLimit(1)
                        }
                    }
                }
                .swipeActions {
                    Button(role: .destructive) { kind == .bookmarks ? store.removeBookmark(e.url) : store.removeHistory(e.url) } label: { Label("Delete", systemImage: "trash") }
                }
                .contextMenu { Button { model.sheet = nil; model.newTab(e.url) } label: { Label("Open in new tab", systemImage: "plus.square") } }
            }
        }
        .searchable(text: $query)
        .navigationTitle(kind == .bookmarks ? "Bookmarks" : "History")
        .toolbar {
            DoneButton()
            if kind == .history && !all.isEmpty { ToolbarItem(placement: .cancellationAction) { Button("Clear", role: .destructive) { confirmClear = true } } }
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmClear) { Button("Clear history", role: .destructive) { store.clearHistory() } }
    }
}

/// A row for something playable, with Cast / Phone actions.
struct MediaRow: View {
    let item: MediaItem
    var onCast: (() -> Void)?
    @ObservedObject var model = AppModel.shared
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.isAudio ? "music.note" : item.isImage ? "photo" : item.isLive ? "dot.radiowaves.left.and.right" : "play.rectangle")
                .foregroundColor(Theme.accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(2).foregroundColor(Theme.text)
                HStack(spacing: 6) {
                    Tag(item.kindLabel, Theme.accent)
                    Text(item.siteName).font(.caption).foregroundColor(Theme.muted).lineLimit(1)
                }
                if let p = Store.shared.progressOf(item) { ProgressView(value: p).tint(Theme.accent) }
            }
            Spacer()
            Button { if let c = onCast { c() } else { model.castItem(item) } } label: { Image(systemName: "tv").font(.title3) }.buttonStyle(.borderless)
            if !item.isImage { Button { model.playOnPhone(item) } label: { Image(systemName: "iphone").font(.title3) }.buttonStyle(.borderless) }
        }
    }
}

struct RecentView: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var model = AppModel.shared
    var body: some View {
        List {
            if store.recent.isEmpty { Text("Videos you play show up here.").foregroundColor(Theme.muted) }
            ForEach(store.recent) { it in
                MediaRow(item: it)
                    .swipeActions {
                        Button(role: .destructive) { store.removeRecent(it) } label: { Label("Remove", systemImage: "trash") }
                        Button { store.addToPlaylist(it) } label: { Label("Playlist", systemImage: "text.badge.plus") }.tint(Theme.accent)
                    }
                    .contextMenu {
                        if let p = it.pageUrl { Button { model.sheet = nil; model.open(p) } label: { Label("Open page", systemImage: "safari") } }
                        Button { store.addToPlaylist(it) } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
                    }
            }
        }
        .navigationTitle("Recent media")
        .toolbar { DoneButton(); ToolbarItem(placement: .cancellationAction) { Button("Clear", role: .destructive) { store.clearRecent() }.disabled(store.recent.isEmpty) } }
    }
}

struct PlaylistView: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var cast = CastManager.shared
    @ObservedObject var model = AppModel.shared
    var body: some View {
        List {
            if store.playlist.isEmpty { Text("Add videos with ⋯ > Add to playlist. They play one after another on the TV.").foregroundColor(Theme.muted) }
            else {
                Button { playFrom(0) } label: { Label("Play all on TV", systemImage: "play.fill").font(.headline) }
            }
            ForEach(Array(store.playlist.enumerated()), id: \.offset) { i, it in
                MediaRow(item: it, onCast: { playFrom(i) })
            }
            .onDelete { store.removeFromPlaylist(at: $0) }
            .onMove { store.movePlaylist(from: $0, to: $1) }
        }
        .navigationTitle("Playlist")
        .toolbar { DoneButton(); ToolbarItem(placement: .cancellationAction) { EditButton() } }
    }

    func playFrom(_ i: Int) {
        if cast.player == nil { model.sheet = .devices; model.showToast("Pick a TV, then tap Play all again") }
        else { cast.playPlaylist(from: i); model.sheet = .remote }
    }
}

struct DownloadsView: View {
    @ObservedObject var d = Downloads.shared
    var body: some View {
        List {
            if !d.jobs.isEmpty {
                Section("In progress") {
                    ForEach(d.jobs) { j in
                        VStack(alignment: .leading) {
                            Text(j.title).lineLimit(1)
                            if let e = j.error { Text(e).font(.caption).foregroundColor(.red) }
                            else if j.done { Text("Done").font(.caption).foregroundColor(Theme.accent) }
                            else { ProgressView(value: j.progress).tint(Theme.accent) }
                        }
                    }
                }
            }
            Section {
                if d.files.isEmpty { Text("Nothing downloaded yet.").foregroundColor(Theme.muted) }
                ForEach(d.files, id: \.self) { f in
                    MediaRow(item: PhoneFiles.item(for: f))
                        .swipeActions { Button(role: .destructive) { d.delete(f) } label: { Label("Delete", systemImage: "trash") } }
                }
            } header: { Text("On this iPhone") } footer: { Text("Also in the Files app: On My iPhone > Jardascast > Downloads.") }
        }
        .navigationTitle("Downloads")
        .toolbar { DoneButton() }
        .onAppear { d.refresh() }
    }
}

struct FilesView: View {
    @ObservedObject var model = AppModel.shared
    @State private var picks: [PhotosPickerItem] = []
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var busy = false

    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $picks, maxSelectionCount: 20, matching: .any(of: [.videos, .images])) {
                    Label("Pick videos or photos", systemImage: "photo.on.rectangle")
                }
                Button { importing = true } label: { Label("Pick from the Files app", systemImage: "folder") }
                if busy { HStack { ProgressView(); Text("Copying…").foregroundColor(Theme.muted) } }
            } footer: { Text("Picked files are copied into Jardascast so the TV can play them.") }
            Section("Ready to cast") {
                if files.isEmpty { Text("Nothing picked yet.").foregroundColor(Theme.muted) }
                ForEach(files, id: \.self) { f in
                    MediaRow(item: PhoneFiles.item(for: f))
                        .swipeActions { Button(role: .destructive) { try? FileManager.default.removeItem(at: f); reload() } label: { Label("Remove", systemImage: "trash") } }
                }
            }
        }
        .navigationTitle("Phone files")
        .toolbar { DoneButton() }
        .onAppear(perform: reload)
        .onChange(of: picks) { items in
            guard !items.isEmpty else { return }
            busy = true
            Task {
                for it in items {
                    if let m = try? await it.loadTransferable(type: PickedFile.self) { _ = m }
                }
                await MainActor.run { picks = []; busy = false; reload() }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .audio, .image], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { busy = true; DispatchQueue.global().async { urls.forEach { _ = PhoneFiles.importFile($0) }; DispatchQueue.main.async { busy = false; reload() } } }
        }
    }

    func reload() {
        files = ((try? FileManager.default.contentsOfDirectory(at: PhoneFiles.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .sorted { ($0.modDate ?? .distantPast) > ($1.modDate ?? .distantPast) }
    }
}

/// A photo or video from the Photos picker, copied into the app's "Picked" folder.
struct PickedFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { f in SentTransferredFile(f.url) } importing: { r in PickedFile(url: copy(r.file)) }
        FileRepresentation(contentType: .image) { f in SentTransferredFile(f.url) } importing: { r in PickedFile(url: copy(r.file)) }
    }
    static func copy(_ src: URL) -> URL {
        let dest = Downloads.unique(PhoneFiles.folder.appendingPathComponent(src.lastPathComponent))
        try? FileManager.default.copyItem(at: src, to: dest)
        return dest
    }
}

struct IptvView: View {
    @ObservedObject var store = Store.shared
    @State private var name = ""
    @State private var url = ""
    var body: some View {
        List {
            Section("Your lists") {
                if store.iptv.isEmpty { Text("Add an M3U playlist link from your IPTV provider.").foregroundColor(Theme.muted) }
                ForEach(store.iptv) { l in
                    NavigationLink { ChannelsView(list: l) } label: { VStack(alignment: .leading) { Text(l.name); Text(l.url).font(.caption).foregroundColor(Theme.muted).lineLimit(1) } }
                        .swipeActions { Button(role: .destructive) { store.removeIptv(l) } label: { Label("Delete", systemImage: "trash") } }
                }
            }
            Section("Add a list") {
                TextField("Name", text: $name)
                TextField("M3U link (http…)", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Button("Add") { store.addIptv(IptvList(name: name.isEmpty ? (hostOf(url) ?? "IPTV") : name, url: url.trimmed())); name = ""; url = "" }
                    .disabled(!url.trimmed().hasPrefix("http"))
            }
        }
        .navigationTitle("IPTV")
        .toolbar { DoneButton() }
    }
}

struct ChannelsView: View {
    let list: IptvList
    @State private var channels: [IptvChannel] = []
    @State private var loading = true
    @State private var error: String?
    @State private var query = ""
    @State private var group = "All"

    var body: some View {
        let groups = ["All"] + Array(Set(channels.map(\.group))).sorted()
        let shown = channels.filter { (group == "All" || $0.group == group) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
        List {
            if loading { HStack { ProgressView(); Text("Loading channels…") } }
            if let e = error { Text(e).foregroundColor(.red) }
            if groups.count > 2 {
                Picker("Group", selection: $group) { ForEach(groups, id: \.self) { Text($0).tag($0) } }
            }
            ForEach(shown.prefix(1500)) { c in
                MediaRow(item: MediaItem(url: c.url, title: c.name, poster: c.logo, isLive: true))
            }
        }
        .searchable(text: $query)
        .navigationTitle(list.name)
        .task {
            let u = list.url
            let r: Result<[IptvChannel], Error> = await Task.detached {
                do { return .success(M3uParser.parse(try Http.get(u, headers: ["User-Agent": "Jardascast/1.0"], timeout: 30).text)) } catch { return .failure(error) }
            }.value
            loading = false
            switch r {
            case .success(let c): channels = c; if c.isEmpty { error = "No channels in this list." }
            case .failure(let e): error = "Couldn't load the list: \(e)"
            }
        }
    }
}

struct RenewView: View {
    @State private var noSideStore = false
    var body: some View {
        List {
            Section {
                if let d = Signing.daysLeft, let e = Signing.expiry {
                    Text(d == 0 ? "Jardascast needs renewing today." : "Jardascast works for \(d) more day\(d == 1 ? "" : "s").").font(.headline)
                    Text("Until \(e.formatted(date: .abbreviated, time: .shortened))").foregroundColor(Theme.muted)
                } else {
                    Text("This copy of Jardascast doesn't expire.").font(.headline)
                }
            }
            Section {
                Button { Signing.openSideStore { ok in noSideStore = !ok } } label: { Label("Renew now in SideStore", systemImage: "arrow.triangle.2.circlepath") }
            } footer: {
                Text("Apps installed with a free Apple ID run for 7 days. SideStore renews them on the iPhone: open it, make sure LocalDevVPN is connected, and tap the days counter next to Jardascast. SideStore can also do this by itself in the background.")
            }
        }
        .navigationTitle("Renew")
        .toolbar { DoneButton() }
        .alert("SideStore isn't installed", isPresented: $noSideStore) { Button("OK") {} } message: { Text("Install SideStore once from a computer (see the install guide), and it renews Jardascast from then on.") }
    }
}
