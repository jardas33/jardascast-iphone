import Foundation
import AVKit
import SwiftUI
import JardasCore

/// Plays a video on the phone (with the site's headers), with picture-in-picture and background audio.
struct PhonePlayerView: UIViewControllerRepresentable {
    let item: MediaItem
    let startMs: Int64

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let vc = AVPlayerViewController()
        let url: URL
        if item.url.hasPrefix("/") { url = URL(fileURLWithPath: item.url) } else { url = URL(string: item.url) ?? URL(fileURLWithPath: "/") }
        var opts: [String: Any] = [:]
        if !item.headers.isEmpty { opts["AVURLAssetHTTPHeaderFieldsKey"] = item.headers }
        let asset = AVURLAsset(url: url, options: opts)
        let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        vc.player = p
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.updatesNowPlayingInfoCenter = true
        if startMs > 0 { p.seek(to: CMTime(value: startMs, timescale: 1000)) }
        p.play()
        context.coordinator.attach(p, item: item)
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.save()
        vc.player?.pause()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var player: AVPlayer?
        private var item: MediaItem?
        private var obs: Any?
        func attach(_ p: AVPlayer, item: MediaItem) {
            player = p; self.item = item
            obs = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1), queue: .main) { [weak self] _ in self?.save() }
        }
        func save() {
            guard let p = player, let it = item, let cur = p.currentItem else { return }
            let pos = Int64(cur.currentTime().seconds * 1000)
            let d = cur.duration.seconds
            if pos > 0 { Store.shared.savePosition(it, ms: pos, duration: d.isFinite ? Int64(d * 1000) : 0) }
        }
        deinit { if let o = obs { player?.removeTimeObserver(o) } }
    }
}

/// Saves videos to the phone (Files app > On My iPhone > Jardascast > Downloads).
final class Downloads: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = Downloads()

    struct Job: Identifiable { let id = UUID(); let title: String; var progress: Double; var done: Bool; var error: String?; var file: URL? }
    @Published private(set) var jobs: [Job] = []
    @Published private(set) var files: [URL] = []
    private var tasks: [Int: UUID] = [:]
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)

    static var folder: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    override init() { super.init(); refresh() }

    func refresh() {
        files = ((try? FileManager.default.contentsOfDirectory(at: Downloads.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { ($0.modDate ?? .distantPast) > ($1.modDate ?? .distantPast) }
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let t = s.components(separatedBy: bad).joined(separator: " ").trimmed()
        return String((t.isEmpty ? "video" : t).prefix(80))
    }

    func start(_ item: MediaItem) {
        if item.isHls { startHls(item); return }
        guard let u = URL(string: item.url) else { return }
        var r = URLRequest(url: u)
        for (k, v) in item.headers { r.setValue(v, forHTTPHeaderField: k) }
        let t = session.downloadTask(with: r)
        let ext = Hls.extFor(mime: item.mimeType, url: item.url)
        let job = Job(title: Downloads.safeName(item.title) + "." + ext, progress: 0, done: false)
        jobs.insert(job, at: 0)
        tasks[t.taskIdentifier] = job.id
        t.resume()
    }

    /// HLS: downloads every piece and joins them into one .ts (or .mp4) file.
    private func startHls(_ item: MediaItem) {
        let job = Job(title: Downloads.safeName(item.title) + ".ts", progress: 0, done: false)
        jobs.insert(job, at: 0)
        let id = job.id
        DispatchQueue.global(qos: .utility).async {
            do {
                let m = try HlsRemux.load(item.url, headers: item.headers, maxHeight: Store.shared.settings.maxQuality > 0 ? Store.shared.settings.maxQuality : nil)
                guard m.ended else { throw Http.Failure(description: "live streams can't be downloaded") }
                let name = Downloads.safeName(item.title) + (m.fmp4 ? ".mp4" : ".ts")
                let dest = Downloads.unique(Downloads.folder.appendingPathComponent(name))
                FileManager.default.createFile(atPath: dest.path, contents: nil)
                let fh = try FileHandle(forWritingTo: dest)
                var n = 0
                let total = max(1, m.segs.count)
                HlsRemux.stream(m, headers: item.headers, startMs: 0) { d in
                    fh.write(d); n += 1
                    let p = Double(n) / Double(total)
                    DispatchQueue.main.async { self.update(id) { $0.progress = p } }
                    return true
                }
                fh.closeFile()
                DispatchQueue.main.async { self.update(id) { $0.done = true; $0.file = dest; $0.progress = 1 }; self.refresh() }
            } catch {
                DispatchQueue.main.async { self.update(id) { $0.error = "\(error)" } }
            }
        }
    }

    static func unique(_ u: URL) -> URL {
        var c = u, i = 2
        while FileManager.default.fileExists(atPath: c.path) {
            c = u.deletingLastPathComponent().appendingPathComponent("\(u.deletingPathExtension().lastPathComponent) (\(i)).\(u.pathExtension)")
            i += 1
        }
        return c
    }

    private func update(_ id: UUID, _ f: (inout Job) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { f(&jobs[i]) }
    }

    func delete(_ u: URL) { try? FileManager.default.removeItem(at: u); refresh() }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        guard let id = tasks[downloadTask.taskIdentifier], t > 0 else { return }
        update(id) { $0.progress = Double(w) / Double(t) }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = tasks[downloadTask.taskIdentifier], let job = jobs.first(where: { $0.id == id }) else { return }
        let dest = Downloads.unique(Downloads.folder.appendingPathComponent(job.title))
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            update(id) { $0.done = true; $0.file = dest; $0.progress = 1 }
        } catch { update(id) { $0.error = error.localizedDescription } }
        refresh()
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let e = error, let id = tasks[task.taskIdentifier] else { return }
        update(id) { $0.error = e.localizedDescription }
    }
}

extension URL {
    var modDate: Date? { (try? resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
    var fileSize: Int64 { Int64((try? resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
}

/// Videos and photos picked from the phone, copied into the app so the TV can fetch them.
enum PhoneFiles {
    static var folder: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Picked")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func mime(for u: URL) -> String {
        switch u.pathExtension.lowercased() {
        case "mov": return "video/quicktime"
        case "m4v", "mp4": return "video/mp4"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        default: return MimeGuess.fromUrl(u.lastPathComponent)
        }
    }

    static func item(for u: URL) -> MediaItem {
        MediaItem(url: u.path, title: u.deletingPathExtension().lastPathComponent, mimeType: mime(for: u))
    }

    /// Copies a file from the Files app (security-scoped) into the app.
    static func importFile(_ u: URL) -> URL? {
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let dest = Downloads.unique(folder.appendingPathComponent(u.lastPathComponent))
        do { try FileManager.default.copyItem(at: u, to: dest); return dest } catch { return nil }
    }
}
