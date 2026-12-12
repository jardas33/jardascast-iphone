import SwiftUI
import WebKit
import UniformTypeIdentifiers
import JardasCore

struct BackupDoc: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SettingsView: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var ads = AdBlockManager.shared
    @ObservedObject var model = AppModel.shared
    @State private var exporting = false
    @State private var importing = false
    @State private var confirmClear = false
    @State private var homeText = Store.shared.settings.homePage ?? ""

    var body: some View {
        Form {
            if store.settings.loveUnlocked && Love.available {
                Section {
                    Toggle(isOn: $store.settings.loveMode) { Label("\(Love.name) mode", systemImage: "heart.fill").foregroundColor(Love.pink) }
                    if store.settings.loveMode {
                        Toggle("Love notes while videos play", isOn: $store.settings.loveNotes)
                    }
                }
            }
            Section {
                Toggle("Block ads and trackers", isOn: $store.settings.adBlock)
                Toggle("Block pop-ups and redirects", isOn: $store.settings.blockPopups)
                if !store.settings.adAllowedSites.isEmpty {
                    NavigationLink("Sites allowed to show ads (\(store.settings.adAllowedSites.count))") { AllowedSites() }
                }
            } header: { Text("Ad blocking") } footer: {
                Text(ads.compiling ? "Preparing the ad list (\(ads.domainCount) servers)… this happens once." :
                     "\(ads.domainCount) ad servers blocked. \(store.settings.adsBlockedTotal) pop-ups and ads stopped so far. Videos are never blocked. If a site breaks, use ⋯ > Allow ads on this site.")
            }
            Section("Casting") {
                Picker("Send through iPhone", selection: $store.settings.relayMode) {
                    Text("Automatic").tag(0); Text("Always").tag(1); Text("Never").tag(2)
                }
                Picker("Best quality on TV", selection: $store.settings.maxQuality) {
                    Text("No limit").tag(0); Text("1080p").tag(1080); Text("720p").tag(720); Text("480p").tag(480)
                }
                Toggle("Play next episode automatically", isOn: $store.settings.autoNextEpisode)
                NavigationLink("Fire TV / Android TV app") { FireTvHelp() }
            }
            Section("Browser") {
                Picker("Search with", selection: $store.settings.searchEngine) {
                    Text("Google").tag("google"); Text("DuckDuckGo").tag("duckduckgo"); Text("Bing").tag("bing"); Text("Brave").tag("brave")
                }
                Picker("Browse as", selection: $store.settings.uaMode) {
                    Text("iPhone").tag("iphone"); Text("Android").tag("android"); Text("Desktop").tag("desktop")
                }
                HStack {
                    TextField("Home page (empty = Jardascast home)", text: $homeText).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Save") { store.settings.homePage = homeText.trimmed().isEmpty ? nil : BrowserTab.normalize(homeText) }
                }
                Toggle("Always reopen my tabs", isOn: $store.settings.alwaysRestoreTabs)
                Button("Clear browsing data", role: .destructive) { confirmClear = true }
            }
            Section("Backup") {
                Button("Save a backup (bookmarks, playlist, settings)") { exporting = true }
                Button("Restore a backup") { importing = true }
            }
            Section("App") {
                if let d = Signing.daysLeft { NavigationLink("Renew (\(d) day\(d == 1 ? "" : "s") left)") { RenewView() } }
                LabeledContent("Version", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "")
            }
        }
        .navigationTitle("Settings")
        .toolbar { DoneButton() }
        .confirmationDialog("Clear cookies, cache and history?", isPresented: $confirmClear) {
            Button("Clear everything", role: .destructive) {
                WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
                store.clearHistory()
                model.showToast("Browsing data cleared")
            }
        }
        .fileExporter(isPresented: $exporting, document: BackupDoc(data: store.exportBackup()), contentType: .json, defaultFilename: "jardascast-backup") { _ in }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            guard case .success(let u) = r else { return }
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let good = (try? Data(contentsOf: u)).map { store.importBackup($0) } ?? false
            model.showToast(good ? "Backup restored" : "That file isn't a Jardascast backup")
        }
    }
}

struct AllowedSites: View {
    @ObservedObject var store = Store.shared
    var body: some View {
        List {
            ForEach(store.settings.adAllowedSites, id: \.self) { Text($0) }
                .onDelete { store.settings.adAllowedSites.remove(atOffsets: $0) }
        }
        .navigationTitle("Ads allowed on")
    }
}
