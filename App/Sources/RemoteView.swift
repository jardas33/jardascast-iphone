import SwiftUI
import JardasCore

/// The TV remote.
struct RemoteView: View {
    @ObservedObject var cast = CastManager.shared
    @ObservedObject var model = AppModel.shared
    @ObservedObject var store = Store.shared
    @State private var dragging: Double?
    @State private var showSubs = false

    var body: some View {
        let s = cast.state
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        LinearGradient(colors: [Theme.accent.opacity(0.25), Theme.surface2, Theme.amber.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        if let p = s.item?.poster, let u = URL(string: p) {
                            AsyncImage(url: u) { i in i.resizable().scaledToFill() } placeholder: { Color.clear }
                        }
                        Image(systemName: s.status == .playing ? "play.fill" : "tv").font(.system(size: 44)).foregroundColor(Theme.accent.opacity(0.8))
                    }
                    .frame(height: 190).clipShape(RoundedRectangle(cornerRadius: 18))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(cast.player?.deviceName ?? "").font(.subheadline.bold()).foregroundColor(Theme.accent)
                        Text(s.item?.title ?? "Nothing playing yet").font(.title3.weight(.semibold))
                        if let site = s.item?.siteName, !site.isEmpty { Text(site).font(.caption).foregroundColor(Theme.muted) }
                        if store.settings.loveMode && store.settings.loveNotes && Love.available { LoveStrip().padding(.vertical, 4) }
                        Text(statusText(s.status) + (cast.findingNext ? " · finding next episode…" : "")).font(.subheadline).foregroundColor(Theme.amber)
                        if let e = s.error { Text(e).font(.footnote).foregroundColor(.red.opacity(0.85)) }
                    }

                    if s.item != nil {
                        if cast.player?.supportsSeek ?? true, s.durationMs > 0 {
                            Slider(value: Binding(get: { dragging ?? Double(s.positionMs) }, set: { dragging = $0 }),
                                   in: 0...Double(max(s.durationMs, 1)), onEditingChanged: { editing in
                                if !editing, let d = dragging { cast.player?.seek(to: Int64(d)); dragging = nil }
                            }).tint(Theme.accent)
                            HStack { Text(formatTime(Int64(dragging ?? Double(s.positionMs)))); Spacer(); Text(formatTime(s.durationMs)) }
                                .font(.caption.monospacedDigit()).foregroundColor(Theme.muted)
                        } else if s.positionMs > 0 {
                            Text(formatTime(s.positionMs) + (s.item?.isLive == true ? " · live" : "")).font(.caption.monospacedDigit()).foregroundColor(Theme.muted)
                        }

                        HStack(spacing: 28) {
                            Spacer()
                            if cast.prevPage != nil || cast.inPlaylist {
                                Button { cast.inPlaylist ? cast.skipPlaylist(-1) : cast.playPreviousEpisodeNow() } label: { Image(systemName: "backward.end.fill").font(.title2) }
                            }
                            Button { cast.skip(-10) } label: { Image(systemName: "gobackward.10").font(.title) }
                            Button { cast.togglePlay() } label: {
                                Image(systemName: s.status == .playing || s.status == .buffering ? "pause.fill" : "play.fill")
                                    .font(.system(size: 30)).foregroundColor(Color(red: 0, green: 0.13, blue: 0.1))
                                    .frame(width: 76, height: 76).background(Theme.accent).clipShape(Circle())
                            }
                            Button { cast.skip(30) } label: { Image(systemName: "goforward.30").font(.title) }.disabled(!(cast.player?.supportsSeek ?? true))
                            if cast.nextPage != nil || cast.upNext != nil || cast.inPlaylist {
                                Button { cast.inPlaylist ? cast.skipPlaylist(1) : cast.playNextEpisodeNow() } label: { Image(systemName: "forward.end.fill").font(.title2) }
                            }
                            Spacer()
                        }.foregroundColor(Theme.text)

                        if let n = cast.upNext { Label("Up next: \(n.title)", systemImage: "forward").font(.footnote).foregroundColor(Theme.muted) }
                    }

                    HStack {
                        Button { cast.player?.setMuted(!s.muted) } label: { Image(systemName: s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
                        Slider(value: Binding(get: { Double(s.volume) }, set: { cast.player?.setVolume(Float($0)) }), in: 0...1).tint(Theme.amber)
                    }

                    FlowButtons {
                        if cast.introWindow(s) {
                            Button { cast.skipIntro() } label: { Chip(icon: "forward.end.fill", text: "Skip intro") }
                        }
                        if cast.player?.supportsSpeed == true {
                            Menu {
                                ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { r in Button("\(fmtRate(r))x") { cast.player?.setSpeed(Float(r)) } }
                            } label: { Chip(icon: "speedometer", text: "\(fmtRate(Double(s.speed)))x") }
                        }
                        Menu {
                            Button("Off") { cast.setSleepTimer(minutes: nil) }
                            Button("End of this video") { cast.setSleepTimer(minutes: -1) }
                            ForEach([15, 30, 45, 60, 90], id: \.self) { m in Button("\(m) minutes") { cast.setSleepTimer(minutes: m) } }
                        } label: { Chip(icon: "moon.fill", text: sleepText) }
                        if s.item != nil {
                            Button { showSubs = true } label: { Chip(icon: "captions.bubble", text: "Subtitles") }
                        }
                    }

                    HStack(spacing: 12) {
                        Button { cast.player?.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.bordered)
                        Button(role: .destructive) { cast.disconnect(); model.sheet = nil } label: { Label("Disconnect", systemImage: "tv.slash") }.buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .navigationTitle("Remote").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.sheet = nil } } }
            .sheet(isPresented: $showSubs) { SubtitleSheet().presentationDetents([.medium]) }
        }
    }

    var sleepText: String {
        guard let at = cast.sleepAt else { return "Sleep" }
        if at == .distantFuture { return "End of video" }
        return "\(max(1, Int(at.timeIntervalSinceNow / 60))) min"
    }

    func fmtRate(_ r: Double) -> String { r == r.rounded() ? String(Int(r)) : String(format: "%g", r) }
}

struct Chip: View {
    let icon: String, text: String
    var body: some View {
        Label(text, systemImage: icon).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 8)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.outline)).foregroundColor(Theme.text)
    }
}

/// Wraps buttons onto new lines on small screens / big text.
struct FlowButtons<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { content; Spacer() }
            VStack(alignment: .leading, spacing: 10) { content }
        }
    }
}

struct SubtitleSheet: View {
    @ObservedObject var cast = CastManager.shared
    @ObservedObject var store = Store.shared
    @ObservedObject var model = AppModel.shared
    @State private var link = ""
    @State private var offset: Double = Double(RelayServer.shared.subtitleOffsetMs) / 1000

    var body: some View {
        NavigationStack {
            Form {
                Section("Subtitle file") {
                    let subs = model.tab.subtitles
                    ForEach(subs.indices, id: \.self) { i in
                        Button(subs[i].0.urlPath.afterLast("/")) { use(subs[i].0) }
                    }
                    HStack {
                        TextField("Paste a .srt or .vtt link", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Use") { use(link) }.disabled(!link.hasPrefix("http"))
                    }
                    if cast.nowPlaying?.subtitleUrl != nil { Button("Turn subtitles off", role: .destructive) { use(nil) } }
                }
                Section("Timing: \(String(format: "%+.1f", offset)) s") {
                    Stepper("Later / earlier", value: $offset, in: -30...30, step: 0.5)
                    Button("Apply timing") { RelayServer.shared.subtitleOffsetMs = Int64(offset * 1000); cast.recastHere() }
                }
                Section("Look (Chromecast and Jardascast TV)") {
                    Picker("Style", selection: $store.settings.subtitleStyle) {
                        Text("White on dark box").tag(0); Text("Yellow with outline").tag(1); Text("White with outline").tag(2)
                    }
                    Picker("Size", selection: $store.settings.subtitleScale) {
                        Text("Small").tag(Float(1.0)); Text("Medium").tag(Float(1.2)); Text("Large").tag(Float(1.5)); Text("Huge").tag(Float(1.9))
                    }
                    Button("Apply look") { cast.recastHere() }
                }
            }
            .navigationTitle("Subtitles").navigationBarTitleDisplayMode(.inline)
        }
    }

    func use(_ s: String?) {
        guard var item = cast.nowPlaying else { return }
        item.subtitleUrl = s
        cast.cast(item, startMs: cast.state.positionMs)
    }
}
