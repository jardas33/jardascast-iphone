import XCTest
@testable import JardasCore

final class LogicTests: XCTestCase {
    func testClassify() {
        XCTAssertEqual(VideoDetector.classify("https://x.com/a/master.m3u8?t=1"), "application/x-mpegURL")
        XCTAssertEqual(VideoDetector.classify("https://x.com/v.mp4"), "video/mp4")
        XCTAssertNil(VideoDetector.classify("https://x.com/seg-1.ts"))
        XCTAssertNil(VideoDetector.classify("https://x.com/app.js"))
        XCTAssertEqual(VideoDetector.classify("https://x.com/play?type=hls&id=3"), "application/x-mpegURL")
        XCTAssertEqual(VideoDetector.classify("https://r1.googlevideo.com/videoplayback?mime=video%2Fmp4"), "video/mp4")
        XCTAssertTrue(VideoDetector.isSubtitle("https://x.com/subs/en.vtt"))
        XCTAssertFalse(VideoDetector.isSubtitle("https://x.com/subs/segment12.vtt"))
    }

    func testJunk() {
        let isAd: (String) -> Bool = { AdBlock.baseDomain($0) == "adnet.com" }
        XCTAssertEqual(VideoDetector.junkReason("https://cdn.adnet.com/v.mp4", pageUrl: "https://site.to/ep1", isAd: isAd), "From an ad server")
        XCTAssertEqual(VideoDetector.junkReason("https://site.to/vast/clip.mp4", pageUrl: "https://site.to/ep1", isAd: isAd), "Looks like an ad")
        XCTAssertEqual(VideoDetector.junkReason("https://cdn.site.to/v.m3u8", pageUrl: "https://site.to/ep1", hint: "hls,deco", isAd: isAd), "Background clip")
        XCTAssertNil(VideoDetector.junkReason("https://cdn.site.to/hls/master.m3u8", pageUrl: "https://site.to/ep1", isAd: isAd))
        let short = MediaItem(url: "https://a.b/c.mp4", title: "x", durationMs: 20_000)
        XCTAssertTrue(short.isJunk)
        let picked = VideoDetector.pickMain([short, MediaItem(url: "https://a.b/m.m3u8", title: "m"), MediaItem(url: "https://a.b/f.mp4", title: "f")])
        XCTAssertEqual(picked?.url, "https://a.b/m.m3u8")
    }

    func testAdList() {
        let d = AdBlock.parseDomains("# c\n0.0.0.0 ads.foo.com\n||bar.net^\n*.baz.org\nfoo.com\nlocalhost\n")
        XCTAssertEqual(Set(d), ["ads.foo.com", "bar.net", "baz.org", "foo.com"])
        XCTAssertEqual(AdBlock.compact(d), ["bar.net", "baz.org", "foo.com"])
        let ab = AdBlock()
        ab.load(domains: d)
        XCTAssertTrue(ab.isAd("x.y.bar.net"))
        XCTAssertTrue(ab.isAd("doubleclick.net"))
        XCTAssertFalse(ab.isAd("example.com"))
        XCTAssertEqual(AdBlock.baseDomain("video.cdn.example.co.uk"), "example.co.uk")
        XCTAssertEqual(AdBlock.baseDomain("www.9anime.or.at"), "9anime.or.at")
        let lists = AdBlock.ruleLists(domains: ["a.com", "b-c.net", "bad domain"], perList: 1)
        XCTAssertEqual(lists.count, 2)
        for l in lists {
            let arr = try! JSONSerialization.jsonObject(with: Data(l.utf8)) as! [[String: Any]]
            XCTAssertFalse(l.contains("|"), "WebKit rules can't use |")
            let f = (arr[0]["trigger"] as! [String: Any])["url-filter"] as! String
            XCTAssertTrue(f.hasPrefix("^[^:]+://+([^:/]+\\.)?"))
        }
        XCTAssertEqual(AdBlock.hash64("doubleclick.net"), AdBlock.hash64("doubleclick.net"))
        // Same hash as the Android app (FNV-1a 64).
        XCTAssertEqual(AdBlock.hash64(""), 0xcbf29ce484222325)
    }

    func testEpisodes() {
        XCTAssertEqual(Episodes.guessNextUrl("https://s.to/show/episode-9"), "https://s.to/show/episode-10")
        XCTAssertEqual(Episodes.guessNextUrl("https://s.to/show-s01e05.html"), "https://s.to/show-s01e06.html")
        XCTAssertEqual(Episodes.guessPrevUrl("https://s.to/ep-002"), "https://s.to/ep-001")
        XCTAssertNil(Episodes.guessNextUrl("https://s.to/home"))
        XCTAssertEqual(Episodes.clean("\"https:\\/\\/a.b\\/c\""), "https://a.b/c")
        XCTAssertNil(Episodes.clean(""))
    }

    func testM3uAndSubtitles() {
        let ch = M3uParser.parse("#EXTM3U\n#EXTINF:-1 tvg-logo=\"l.png\" group-title=\"News, World\",BBC, One\nhttp://x/1.m3u8\n#EXTINF:-1,Two\nhttp://x/2.m3u8\n")
        XCTAssertEqual(ch.count, 2)
        XCTAssertEqual(ch[0].name, "One")
        XCTAssertEqual(ch[0].group, "News, World")
        XCTAssertEqual(ch[0].logo, "l.png")
        let vtt = Subtitles.toVtt("1\n00:00:01,500 --> 00:00:03,000\nHello\n\n2\n00:00:04,000 --> 00:00:05,000\nBye\n")
        XCTAssertTrue(vtt.hasPrefix("WEBVTT"))
        XCTAssertTrue(vtt.contains("00:00:01.500 --> 00:00:03.000"))
        XCTAssertTrue(Subtitles.shift(vtt, ms: 1000).contains("00:00:02.500 --> 00:00:04.000"))
        let ass = Subtitles.toVtt("[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\i1}Hi, there\\Nyou\n")
        XCTAssertTrue(ass.contains("00:00:01.000 --> 00:00:02.500\nHi, there\nyou"), ass)
    }

    let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow/index.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080\nhigh/index.m3u8\n"

    func testHls() throws {
        XCTAssertEqual(Hls.pickVariant(master, base: "https://c.com/v/master.m3u8"), "https://c.com/v/high/index.m3u8")
        XCTAssertEqual(Hls.pickVariant(master, base: "https://c.com/v/master.m3u8", maxHeight: 720), "https://c.com/v/low/index.m3u8")
        let capped = Hls.capQuality(master, maxHeight: 720)
        XCTAssertFalse(capped.contains("high"))
        XCTAssertTrue(capped.contains("low"))
        let media = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:5\n#EXT-X-KEY:METHOD=AES-128,URI=\"k.key\"\n#EXTINF:6.0,\na.jpg\n#EXTINF:4.0,\nb.ts\n#EXT-X-ENDLIST\n"
        let m = try Hls.parseMedia(media, base: "https://c.com/v/high/index.m3u8")
        XCTAssertEqual(m.segs.count, 2)
        XCTAssertEqual(m.totalMs, 10_000)
        XCTAssertEqual(m.segs[0].keyUrl, "https://c.com/v/high/k.key")
        XCTAssertEqual(Hls.iv(for: m.segs[1]).last, 6)
        XCTAssertTrue(m.ended)
        XCTAssertEqual(Hls.indexAt(m, 7000), 1)
        let rw = Hls.rewrite(media, base: "https://c.com/v/high/index.m3u8") { "P[\($0)|\($1)]" }
        XCTAssertTrue(rw.contains("URI=\"P[https://c.com/v/high/k.key|key]\""))
        XCTAssertTrue(rw.contains("P[https://c.com/v/high/a.jpg|ts]"), "disguised segments become .ts")
        XCTAssertThrowsError(try Hls.parseMedia("#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"x\"\n", base: "https://a/"))
        XCTAssertEqual(Hls.segmentFormat("#EXT-X-MAP:URI=\"i.mp4\"\nseg.m4s"), "fmp4")
    }

    func testDlnaParsing() {
        let desc = """
        <root><device><friendlyName>[LG] webOS TV OLED55</friendlyName><manufacturer>LG Electronics</manufacturer>
        <serviceList><service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType><controlURL>/upnp/control/rc</controlURL></service>
        <service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/upnp/control/avt</controlURL></service></serviceList></device></root>
        """
        let r = Dlna.parseDescription(desc, location: "http://192.168.1.20:1234/desc.xml")
        XCTAssertEqual(r?.avTransportUrl, "http://192.168.1.20:1234/upnp/control/avt")
        XCTAssertEqual(r?.renderingControlUrl, "http://192.168.1.20:1234/upnp/control/rc")
        XCTAssertEqual(r?.friendlyName, "[LG] webOS TV OLED55")
        XCTAssertEqual(Dlna.parseTime("01:02:03.5"), 3_723_500)
        XCTAssertEqual(Dlna.fmtTime(3_723_500), "01:02:03")
        let jc = DlnaRenderer(location: "http://tv:49494/desc.xml", friendlyName: "Fire TV", manufacturer: "Jardascast", avTransportUrl: "x", renderingControlUrl: nil, modelNumber: "15")
        let didl = Dlna.didl(MediaItem(url: "https://a/v.m3u8", title: "A & B", headers: ["Referer": "https://s/"]), url: "https://a/v.m3u8", renderer: jc)
        XCTAssertTrue(didl.contains("jc:headers"))
        XCTAssertTrue(didl.contains("A &amp; B"))
        XCTAssertEqual(jc.tvAppVersion, 15)
        XCTAssertEqual(Dlna.status(transport: "STOPPED", transportStatus: "OK", sawPlaying: true, nearEnd: true, prev: .playing), .ended)
        XCTAssertEqual(Dlna.status(transport: "STOPPED", transportStatus: "OK", sawPlaying: true, nearEnd: false, prev: .playing), .idle)
        let p = Roku.parsePlayer("<player error=\"false\" state=\"play\"><position>12000 ms</position><duration>60000 ms</duration></player>")
        XCTAssertEqual(p.state, "play"); XCTAssertEqual(p.positionMs, 12000); XCTAssertEqual(p.durationMs, 60000)
        XCTAssertTrue(Roku.playQuery(MediaItem(url: "https://a/b.m3u8?x=1&y=2", title: "T"), url: "https://a/b.m3u8?x=1&y=2").contains("u=https%3A%2F%2Fa%2Fb.m3u8%3Fx%3D1%26y%3D2"))
    }

    func testCastProto() {
        let m = CastProto.Message(source: "sender-0", destination: "receiver-0", namespace: CastProto.nsReceiver, payload: "{\"type\":\"GET_STATUS\"}")
        var d = CastProto.encode(m) + CastProto.encode(m)
        d.append(contentsOf: [0, 0])
        let out = CastProto.drain(&d)
        XCTAssertEqual(out, [m, m])
        XCTAssertEqual(d.count, 2)
        let load = CastProto.loadRequest(MediaItem(url: "https://a/v.m3u8", title: "T", subtitleUrl: "http://p/s.vtt"), url: "http://p/r/x.m3u8", startMs: 5000, requestId: 3, segmentFormat: "fmp4", subtitleStyle: 1, subtitleScale: 1.2)
        let media = load["media"] as! [String: Any]
        XCTAssertEqual(media["hlsSegmentFormat"] as? String, "fmp4")
        XCTAssertEqual(load["currentTime"] as? Double, 5)
        XCTAssertNotNil(media["tracks"])
    }

    func testCrypto() {
        XCTAssertEqual(SHA256.hex(SHA256.hash(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(SHA256.hmac(key: Array("key".utf8), message: Array("The quick brown fox jumps over the lazy dog".utf8))),
                       "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
        XCTAssertEqual(Base64URL.decode(Base64URL.encode("https://a.b/c?d=e&f=ü")), "https://a.b/c?d=e&f=ü")
    }

    func testRange() {
        XCTAssertTrue(RelayServer.parseRange("bytes=0-", total: 100)! == (0, 99))
        XCTAssertTrue(RelayServer.parseRange("bytes=-10", total: 100)! == (90, 99))
        XCTAssertTrue(RelayServer.parseRange("bytes=50-500", total: 100)! == (50, 99))
        XCTAssertNil(RelayServer.parseRange("bytes=200-", total: 100))
        XCTAssertTrue(Sock.isLocalAddress("192.168.1.4"))
        XCTAssertFalse(Sock.isLocalAddress("8.8.8.8"))
        XCTAssertEqual(Udp.subnetHosts(of: "192.168.1.4").count, 253)
    }

    func testNiceTitleAndClick() {
        XCTAssertEqual(Episodes.niceTitle("Watch Black Clover Season 2 Episode 5 English Subbed on Anichi"), "Ep 5 · Black Clover Season 2")
        XCTAssertEqual(Episodes.niceTitle("One Piece Episode 3 - Anichi", current: 7), "Ep 7 · One Piece")
        XCTAssertEqual(Episodes.niceTitle("Some Movie"), "Some Movie")
        XCTAssertEqual(Episodes.niceTitle("", current: 4), "Episode 4")
        let c = Episodes.clickTarget("https://anichi.cz/watch/abc#lumaclick=6")
        XCTAssertEqual(c?.page, "https://anichi.cz/watch/abc"); XCTAssertEqual(c?.n, 6)
        XCTAssertNil(Episodes.clickTarget("https://x.com/a#b"))
    }

    func testIntroInDidl() {
        let jc = DlnaRenderer(location: "http://tv:49494/desc.xml", friendlyName: "Fire TV", manufacturer: "Jardascast", avTransportUrl: "x", renderingControlUrl: nil, modelNumber: "19")
        var it = MediaItem(url: "http://a/v.mp4", title: "T")
        it.introStartMs = 31000; it.introEndMs = 121000
        let d = Dlna.didl(it, url: it.url, renderer: jc, introSeconds: 85)
        XCTAssertTrue(d.contains("<jc:intro xmlns:jc=\"urn:jardascast\" sec=\"85\" start=\"31000\" end=\"121000\"/>"))
        XCTAssertFalse(Dlna.didl(it, url: it.url, renderer: jc).contains("jc:intro"))
    }
}
