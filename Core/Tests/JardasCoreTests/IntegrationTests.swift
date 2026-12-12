import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import JardasCore

/// A fake video site and a fake smart TV on this machine.
final class IntegrationTests: XCTestCase {
    var origin: HttpServer!
    var originBase = ""
    var refererSeen: [String] = []
    let lock = NSLock()

    override func setUp() {
        refererSeen = []
        origin = HttpServer { [unowned self] req, res in
            lock.lock(); refererSeen.append(req.header("referer") ?? ""); lock.unlock()
            // The site only serves when the Referer is right.
            guard req.header("referer") == "https://site.example/watch" else { res.text(403, "hotlink"); return }
            switch req.path {
            case "/v/master.m3u8":
                res.send(200, "application/vnd.apple.mpegurl", Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720\nmid/index.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2,RESOLUTION=1920x1080\nhigh/index.m3u8\n".utf8))
            case "/v/mid/index.m3u8", "/v/high/index.m3u8":
                res.send(200, "application/vnd.apple.mpegurl", Data("#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2.0,\np0.jpg\n#EXTINF:2.0,\np1.jpg\n#EXTINF:2.0,\np2.jpg\n#EXT-X-ENDLIST\n".utf8))
            case let p where p.hasSuffix(".jpg"):
                res.send(200, "image/jpeg", Data(("SEG" + p.afterLast("/")).utf8))
            case "/big.mp4":
                let body = Data((0..<300_000).map { UInt8($0 % 251) })
                if let r = RelayServer.parseRange(req.header("range"), total: Int64(body.count)) {
                    res.head(206, ["Content-Type": "video/mp4", "Content-Range": "bytes \(r.0)-\(r.1)/\(body.count)"], length: r.1 - r.0 + 1)
                    res.write(body[Int(r.0)...Int(r.1)])
                } else { res.send(200, "video/mp4", body) }
            default: res.text(404, "no")
            }
        }
        XCTAssertTrue(origin.start(ports: [0]))
        originBase = "http://127.0.0.1:\(origin.port)"
        RelayServer.shared.hostOverride = "127.0.0.1"
    }

    override func tearDown() { origin.stop() }

    let headers = ["Referer": "https://site.example/watch", "User-Agent": "Test"]

    func testRelayRewritesPlaylistsAndPassesHeaders() throws {
        let relay = RelayServer.shared
        relay.maxQuality = 720
        let u = try XCTUnwrap(relay.relayUrl(originBase + "/v/master.m3u8", headers: headers))
        let master = try Http.get(u).text
        XCTAssertFalse(master.contains("high/"), "1080p dropped by the quality cap")
        let variant = try XCTUnwrap(master.components(separatedBy: "\n").first { $0.hasPrefix("http") })
        XCTAssertTrue(variant.hasPrefix("http://127.0.0.1:\(relay.port)/r/"))
        let media = try Http.get(variant).text
        let seg = try XCTUnwrap(media.components(separatedBy: "\n").first { $0.hasPrefix("http") })
        XCTAssertTrue(seg.hasSuffix(".ts"))
        let segRes = try Http.get(seg)
        XCTAssertEqual(segRes.text, "SEGp0.jpg")
        XCTAssertEqual(segRes.header("Content-Type"), "video/mp2t")
        XCTAssertEqual(segRes.header("Access-Control-Allow-Origin"), "*")
        // Tampered address is refused.
        let bad = u.replacingOccurrences(of: "/r/", with: "/r/x")
        XCTAssertEqual(try Http.request(bad).status, 403)
        relay.maxQuality = 0
    }

    func testRelayRanges() throws {
        let u = try XCTUnwrap(RelayServer.shared.relayUrl(originBase + "/big.mp4", headers: headers))
        let full = try Http.get(u)
        XCTAssertEqual(full.data.count, 300_000)
        let part = try Http.request(u, headers: ["Range": "bytes=1000-1999"])
        XCTAssertEqual(part.status, 206)
        XCTAssertEqual(part.data.count, 1000)
        XCTAssertEqual(part.data.first, UInt8(1000 % 251))
    }

    func testContinuousStream() throws {
        let media = try HlsRemux.load(originBase + "/v/master.m3u8", headers: headers, maxHeight: 720)
        XCTAssertEqual(media.segs.count, 3)
        let u = try XCTUnwrap(RelayServer.shared.continuousUrl(media, headers: headers, startMs: 2500))
        let r = try Http.get(u)
        XCTAssertEqual(r.text, "SEGp1.jpgSEGp2.jpg")
    }

    func testPhoneFile() throws {
        let path = NSTemporaryDirectory() + "jc-test.mp4"
        try Data(repeating: 7, count: 5000).write(to: URL(fileURLWithPath: path))
        let u = try XCTUnwrap(RelayServer.shared.urlForFile(path, mime: "video/mp4"))
        XCTAssertEqual(try Http.get(u).data.count, 5000)
        let p = try Http.request(u, headers: ["Range": "bytes=100-"])
        XCTAssertEqual(p.status, 206); XCTAssertEqual(p.data.count, 4900)
    }

    /// A fake LG TV answering SOAP: the phone sets the video, presses Play, and follows its progress.
    func testDlnaPlayerFlow() throws {
        var actions: [String] = []
        var playing = false
        let tv = HttpServer { req, res in
            if req.path == "/desc.xml" {
                res.send(200, "text/xml", Data("<root><device><friendlyName>Fake LG</friendlyName><manufacturer>LG Electronics</manufacturer><serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/avt</controlURL></service></serviceList></device></root>".utf8))
                return
            }
            let a = (req.header("soapaction") ?? "").after("#").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            self.lock.lock(); actions.append(a); if a == "Play" { playing = true }; self.lock.unlock()
            switch a {
            case "GetTransportInfo":
                res.send(200, "text/xml", Data("<CurrentTransportState>\(playing ? "PLAYING" : "STOPPED")</CurrentTransportState><CurrentTransportStatus>OK</CurrentTransportStatus>".utf8))
            case "GetPositionInfo":
                res.send(200, "text/xml", Data("<RelTime>00:00:10</RelTime><TrackDuration>00:24:00</TrackDuration>".utf8))
            default: res.send(200, "text/xml", Data("<ok/>".utf8))
            }
        }
        XCTAssertTrue(tv.start(ports: [0]))
        defer { tv.stop() }
        let r = try XCTUnwrap(Discovery.describe("http://127.0.0.1:\(tv.port)/desc.xml"))
        let p = DlnaPlayer(r)
        let exp = expectation(description: "playing")
        p.onChange = { s in if s.status == .playing && s.positionMs == 10_000 { exp.fulfill() } }
        p.load(MediaItem(url: "http://x/v.mp4", title: "Ep 1"), url: "http://x/v.mp4", startMs: 0)
        wait(for: [exp], timeout: 10)
        p.onChange = nil
        lock.lock(); let seen = actions; lock.unlock()
        XCTAssertEqual(Array(seen.prefix(3)), ["Stop", "SetAVTransportURI", "Play"])
        XCTAssertEqual(p.state.durationMs, 24 * 60_000)
        p.release()
    }

    /// Unicast SSDP: a fake TV answering M-SEARCH on a custom port.
    func testUnicastSearch() throws {
        #if canImport(Glibc)
        let s = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = UInt16(41900).bigEndian; addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        DispatchQueue.global().async {
            var buf = [UInt8](repeating: 0, count: 2048)
            var from = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &len) } }
            guard n > 0 else { return }
            let reply = Array("HTTP/1.1 200 OK\r\nST: roku:ecp\r\nLOCATION: http://127.0.0.1:8060/\r\n\r\n".utf8)
            _ = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, reply, reply.count, 0, $0, len) } }
        }
        var got: String?
        Udp.sweep(hosts: ["127.0.0.1"], port: 41900, message: Udp.mSearch("roku:ecp"), seconds: 1) { _, r in got = r }
        close(s)
        XCTAssertEqual(got.flatMap(Udp.location), "http://127.0.0.1:8060/")
        #endif
    }
}
