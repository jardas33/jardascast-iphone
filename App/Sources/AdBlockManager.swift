import Foundation
import WebKit
import JardasCore

/// Loads the ad-server list and turns it into WebKit content-blocking rules.
/// Compiled once (in the background, a few seconds) and then reused from WebKit's cache.
final class AdBlockManager: ObservableObject {
    static let shared = AdBlockManager()

    @Published private(set) var lists: [WKContentRuleList] = []
    @Published private(set) var domainCount = 0
    @Published private(set) var compiling = false
    private var listeners: [() -> Void] = []
    private let store = WKContentRuleListStore.default()!
    private static let week: TimeInterval = 7 * 24 * 3600

    private var docs: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0] }
    private var updatedFile: URL { docs.appendingPathComponent("adhosts-updated.txt") }

    /// Called when new rule lists are ready (tabs attach them).
    func onReady(_ f: @escaping () -> Void) { listeners.append(f) }

    func start() {
        // Tiny list of the biggest ad networks first, so blocking works from the first page.
        compile(id: "jc-builtin", json: AdBlock.ruleLists(domains: Array(AdBlock.builtIn).sorted(), perList: 1000)[0]) { [weak self] l in
            guard let self = self, let l = l else { return }
            if self.lists.isEmpty { self.lists = [l]; self.notify() }
        }
        DispatchQueue.global(qos: .utility).async { self.loadFull() }
    }

    private func notify() { for f in listeners { f() } }

    private func loadFull() {
        let file = FileManager.default.fileExists(atPath: updatedFile.path) ? updatedFile : Bundle.main.url(forResource: "adhosts", withExtension: "txt")
        guard let f = file, let text = try? String(contentsOf: f, encoding: .utf8) else { return }
        let domains = text.split(separator: "\n").map(String.init)
        AdBlock.shared.load(domains: domains)
        DispatchQueue.main.async { self.domainCount = domains.count }
        // The cache key changes whenever the list does.
        let version = "\(domains.count)-\(AdBlock.hash64(domains.prefix(50).joined()) % 1_000_000)"
        let jsons = AdBlock.ruleLists(domains: domains, perList: 50_000)
        DispatchQueue.main.async {
            self.compiling = true
            self.compileAll(jsons, version: version, index: 0, acc: [])
        }
        maybeUpdate()
    }

    private func compileAll(_ jsons: [String], version: String, index: Int, acc: [WKContentRuleList]) {
        if index >= jsons.count {
            compiling = false
            if !acc.isEmpty { lists = acc; notify() }
            cleanup(keepVersion: version)
            return
        }
        compile(id: "jc-\(version)-\(index)", json: jsons[index]) { [weak self] l in
            self?.compileAll(jsons, version: version, index: index + 1, acc: acc + (l.map { [$0] } ?? []))
        }
    }

    /// Looks the list up in WebKit's cache, compiling it only when it isn't there yet.
    private func compile(id: String, json: String, done: @escaping (WKContentRuleList?) -> Void) {
        store.lookUpContentRuleList(forIdentifier: id) { [weak self] found, _ in
            if let f = found { done(f); return }
            self?.store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { l, err in
                if let e = err { NSLog("content rules \(id): \(e)") }
                done(l)
            }
        }
    }

    private func cleanup(keepVersion: String) {
        store.getAvailableContentRuleListIdentifiers { ids in
            for id in ids ?? [] where id.hasPrefix("jc-") && id != "jc-builtin" && !id.hasPrefix("jc-\(keepVersion)-") {
                self.store.removeContentRuleList(forIdentifier: id) { _ in }
            }
        }
    }

    /// Refreshes the list from the internet once a week (at most one try a day).
    private func maybeUpdate() {
        let s = Store.shared.settings
        let now = Date().timeIntervalSince1970
        guard now - s.adListUpdated > AdBlockManager.week, now - s.adListTried > 24 * 3600 else { return }
        DispatchQueue.main.async { Store.shared.settings.adListTried = now }
        var all: [String] = []
        for src in AdBlock.sources {
            guard let r = try? Http.get(src, timeout: 60) else { return }
            all += AdBlock.parseDomains(r.text)
        }
        let fresh = AdBlock.compact(all)
        guard fresh.count > 50_000 else { return }
        try? fresh.joined(separator: "\n").write(to: updatedFile, atomically: true, encoding: .utf8)
        DispatchQueue.main.async { Store.shared.settings.adListUpdated = now }
        // Picked up next launch (compiling again now would cost battery for little gain).
    }
}
