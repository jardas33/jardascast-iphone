import SwiftUI
import UIKit
import JardasCore

/// Hidden love mode: tap the logo on the home page 5 times to turn it on or off.
/// All personal content (name, phrases, pictures) lives in love files that are
/// decrypted into the bundle at build time. Without them the feature stays hidden.
enum Love {
    struct Config: Decodable {
        var name: String?
        var pink: String?
        var phrases: [String]?
        var castNotes: [String]?
        var pictures: [String]?
        var captions: [String: String]?
        var rotateSeconds: Double?
    }

    static let config: Config = {
        guard let url = Bundle.main.url(forResource: "love", withExtension: "json")
                ?? Bundle.main.url(forResource: "love", withExtension: "json", subdirectory: "love"),
              let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(Config.self, from: data) else { return Config() }
        return c
    }()

    static var available: Bool { !(config.phrases ?? []).isEmpty }
    static var name: String { config.name ?? "Love" }
    static var phrases: [String] { config.phrases ?? [] }
    static var castNotes: [String] { config.castNotes ?? [] }
    static var pictures: [String] { (config.pictures ?? []).filter { image($0) != nil } }
    static func caption(_ file: String) -> String? { config.captions?[file] }
    static var rotate: Double { max(2, config.rotateSeconds ?? 6) }

    static let pink: Color = {
        let hex = (config.pink ?? "#FF8FB1").replacingOccurrences(of: "#", with: "")
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else {
            return Color(red: 1, green: 0x8F / 255, blue: 0xB1 / 255)
        }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }()

    private static var cache: [String: UIImage] = [:]
    static func image(_ file: String) -> UIImage? {
        if let i = cache[file] { return i }
        let base = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        let url = Bundle.main.url(forResource: base, withExtension: ext.isEmpty ? nil : ext)
            ?? Bundle.main.url(forResource: base, withExtension: ext.isEmpty ? nil : ext, subdirectory: "love")
        guard let u = url, let d = try? Data(contentsOf: u), let img = UIImage(data: d) else { return nil }
        cache[file] = img
        return img
    }
}

struct LoveHeader: View {
    @State private var page = 0
    @State private var phrase = Int.random(in: 0..<max(1, Love.phrases.count))
    private let timer = Timer.publish(every: Love.rotate, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 10) {
            let pics = Love.pictures
            if !pics.isEmpty {
                TabView(selection: $page) {
                    ForEach(pics.indices, id: \.self) { i in
                        ZStack(alignment: .bottom) {
                            if let img = Love.image(pics[i]) {
                                Image(uiImage: img).resizable().scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: 320)
                                    .clipShape(RoundedRectangle(cornerRadius: 18))
                            }
                            if let c = Love.caption(pics[i]) {
                                Text(c).font(.footnote.weight(.semibold)).foregroundColor(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Capsule().fill(Color.black.opacity(0.55)))
                                    .padding(.bottom, 10)
                            }
                        }
                        .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .frame(height: 345)
            }
            if !Love.phrases.isEmpty {
                Text(Love.phrases[phrase % Love.phrases.count])
                    .font(.headline).foregroundColor(Love.pink)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
                    .onTapGesture { next() }
                    .animation(.easeInOut, value: phrase)
            }
            Button { AppModel.shared.sheet = .forLove } label: {
                Label("See everything for \(Love.name) 💕", systemImage: "heart.text.square")
                    .font(.subheadline.weight(.semibold)).foregroundColor(Love.pink)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().stroke(Love.pink.opacity(0.6)))
            }
        }
        .padding(.vertical, 6)
        .onReceive(timer) { _ in next() }
    }

    private func next() {
        guard Love.phrases.count > 1 else { return }
        var n = phrase
        while n == phrase { n = Int.random(in: 0..<Love.phrases.count) }
        phrase = n
    }
}

/// Every picture with its caption, each followed by its share of the phrases (each phrase once).
struct LoveAllView: View {
    @ObservedObject var cast = CastManager.shared
    @ObservedObject var show = LoveShow.shared

    var body: some View {
        let pics = Love.pictures
        let groups = Self.split(Love.phrases, into: max(1, pics.count))
        ScrollView {
            VStack(spacing: 18) {
                Text("For \(Love.name) 💕").font(.largeTitle.bold()).foregroundColor(Love.pink)
                Text("Everything I love about you, all in one place.").font(.subheadline).foregroundColor(Theme.muted)
                    .multilineTextAlignment(.center)
                Button {
                    if show.running { show.stop() } else { show.start() }
                } label: {
                    Label(show.running ? "Stop the TV show" : "Show it all on the TV 📺💕", systemImage: show.running ? "stop.fill" : "tv")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Love.pink.opacity(0.2)))
                        .foregroundColor(Love.pink)
                }
                ForEach(0..<max(pics.count, groups.count), id: \.self) { i in
                    VStack(spacing: 10) {
                        if i < pics.count, let img = Love.image(pics[i]) {
                            Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 18))
                            if let c = Love.caption(pics[i]) { Text(c).font(.headline).foregroundColor(.white) }
                        }
                        if i < groups.count {
                            ForEach(groups[i], id: \.self) { p in
                                Text(p).font(.body).foregroundColor(Love.pink).multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
                Text("💕").font(.system(size: 44)).padding(.vertical, 12)
            }
            .padding()
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { AppModel.shared.sheet = nil } } }
    }

    static func split(_ items: [String], into n: Int) -> [[String]] {
        guard !items.isEmpty else { return [] }
        var out: [[String]] = Array(repeating: [], count: n)
        let per = Int((Double(items.count) / Double(n)).rounded(.up))
        for (i, p) in items.enumerated() { out[min(n - 1, i / max(1, per))].append(p) }
        return out
    }
}

/// Small strip on the remote while a video plays: round picture + phrase, changing every 8 s.
struct LoveStrip: View {
    @State private var i = Int.random(in: 0..<1000)
    private let timer = Timer.publish(every: 8, on: .main, in: .common).autoconnect()

    var body: some View {
        let pics = Love.pictures, ph = Love.phrases
        HStack(spacing: 10) {
            if !pics.isEmpty, let img = Love.image(pics[i % pics.count]) {
                Image(uiImage: img).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(Circle())
                    .overlay(Circle().stroke(Love.pink, lineWidth: 2))
            }
            if !ph.isEmpty {
                Text(ph[i % ph.count]).font(.footnote.weight(.semibold)).foregroundColor(Love.pink).lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Love.pink.opacity(0.12)))
        .animation(.easeInOut, value: i)
        .onReceive(timer) { _ in i += 1 }
    }
}

/// Casts the love pictures to the TV as a photo slideshow, one every 10 s, each with a phrase.
final class LoveShow: ObservableObject {
    static let shared = LoveShow()
    @Published private(set) var running = false
    private var timer: Timer?
    private var index = 0
    private var files: [String] = []

    func start() {
        files = jpegs()
        guard !files.isEmpty else { return }
        index = 0
        running = true
        if CastManager.shared.player == nil {
            AppModel.shared.sheet = .devices
        }
        next()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.next() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        running = false
    }

    private func next() {
        guard running, !files.isEmpty else { return }
        let path = files[index % files.count]
        let name = Love.pictures[safe: index % files.count] ?? ""
        index += 1
        var item = MediaItem(url: URL(fileURLWithPath: path).absoluteString, title: Love.caption(name) ?? "For \(Love.name) 💕",
                             mimeType: "image/jpeg")
        item.isSlide = true
        item.loveNote = Love.phrases.randomElement()
        CastManager.shared.cast(item)
    }

    /// Pictures as JPEG (every TV understands it), cached on the phone.
    private func jpegs() -> [String] {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("loveshow")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Love.pictures.compactMap { name in
            let out = dir.appendingPathComponent((name as NSString).deletingPathExtension + ".jpg")
            if !FileManager.default.fileExists(atPath: out.path) {
                guard let d = Love.image(name)?.jpegData(compressionQuality: 0.9) else { return nil }
                try? d.write(to: out)
            }
            return out.path
        }
    }
}
