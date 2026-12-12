import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
private let sockStream = Int32(SOCK_STREAM.rawValue)
private let sockDgram = Int32(SOCK_DGRAM.rawValue)
private let sendFlags = Int32(MSG_NOSIGNAL)
#else
import Darwin
private let sockStream = SOCK_STREAM
private let sockDgram = SOCK_DGRAM
private let sendFlags: Int32 = 0
#endif

/// Plain BSD sockets (the same code runs on the iPhone and in Linux tests).
public enum Sock {
    static func noSigPipe(_ fd: Int32) {
        #if !canImport(Glibc)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes everything; false when the other side went away.
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        if data.isEmpty { return true }
        return data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Bool in
            var off = 0
            while off < p.count {
                let n = send(fd, p.baseAddress! + off, p.count - off, sendFlags)
                if n <= 0 { if n < 0 && errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
    }

    static func ipString(_ addr: sockaddr_storage) -> String {
        var a = addr
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if Int32(a.ss_family) == AF_INET {
            withUnsafePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { s in
                    var ia = s.pointee.sin_addr
                    _ = inet_ntop(AF_INET, &ia, &buf, socklen_t(buf.count))
                }
            }
        } else if Int32(a.ss_family) == AF_INET6 {
            withUnsafePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { s in
                    var ia = s.pointee.sin6_addr
                    _ = inet_ntop(AF_INET6, &ia, &buf, socklen_t(buf.count))
                }
            }
        }
        return String(cString: buf)
    }

    /// The phone's Wi-Fi (or hotspot / ethernet) IPv4 address.
    public static func localIPv4() -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        var found: [(String, String)] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let i = cur.pointee
            if let a = i.ifa_addr, Int32(a.pointee.sa_family) == AF_INET, (Int32(i.ifa_flags) & Int32(IFF_UP)) != 0, (Int32(i.ifa_flags) & Int32(IFF_LOOPBACK)) == 0 {
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { s in
                    var ia = s.pointee.sin_addr
                    _ = inet_ntop(AF_INET, &ia, &buf, socklen_t(buf.count))
                }
                found.append((String(cString: i.ifa_name), String(cString: buf)))
            }
            p = i.ifa_next
        }
        let priv = found.filter { isLocalAddress($0.1) && !$0.1.hasPrefix("127.") }
        let pref = ["en0", "wlan", "bridge", "ap", "en", "eth"]
        for pre in pref { if let f = priv.first(where: { $0.0.hasPrefix(pre) }) { return f.1 } }
        return priv.first?.1
    }

    /// Home-network and loopback addresses (IPv4 and IPv6).
    public static func isLocalAddress(_ ip: String?) -> Bool {
        guard let ip = ip, !ip.isEmpty else { return false }
        let a = ip.removingPrefix("::ffff:").lowercased()
        if a == "::1" || a.hasPrefix("fe80:") || a.hasPrefix("fc") || a.hasPrefix("fd") { return true }
        let p = a.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) ||
            (p[0] == 169 && p[1] == 254) || (p[0] == 100 && (64...127).contains(p[1]))
    }
}

// MARK: - HTTP server

public struct HttpRequest {
    public let method: String
    public let path: String
    public let query: String
    public let headers: [String: String] // lower-cased names
    public let remoteIP: String
    public let version: String
    public func header(_ n: String) -> String? { headers[n.lowercased()] }
}

/// Writes one response. Call [head] once, then [write] the body (false = the TV hung up), then [end].
public final class HttpResponder {
    let fd: Int32
    let req: HttpRequest
    private(set) var chunked = false
    private(set) var headSent = false

    init(fd: Int32, req: HttpRequest) { self.fd = fd; self.req = req }

    public static func reason(_ code: Int) -> String {
        switch code {
        case 200: return "OK"; case 206: return "Partial Content"; case 301: return "Moved Permanently"; case 302: return "Found"
        case 304: return "Not Modified"; case 400: return "Bad Request"; case 403: return "Forbidden"; case 404: return "Not Found"
        case 416: return "Range Not Satisfiable"; case 500: return "Internal Server Error"; case 502: return "Bad Gateway"
        default: return "Status"
        }
    }

    /// [length] nil = unknown (chunked on HTTP/1.1).
    @discardableResult
    public func head(_ code: Int, _ headers: [String: String], length: Int64?) -> Bool {
        headSent = true
        var h = headers
        h["Connection"] = "close"
        if let l = length { h["Content-Length"] = String(l) }
        else if req.version == "HTTP/1.1" && req.method != "HEAD" { h["Transfer-Encoding"] = "chunked"; chunked = true }
        var s = "HTTP/1.1 \(code) \(HttpResponder.reason(code))\r\n"
        for (k, v) in h { s += "\(k): \(v)\r\n" }
        s += "\r\n"
        return Sock.writeAll(fd, Data(s.utf8))
    }

    @discardableResult
    public func write(_ d: Data) -> Bool {
        if req.method == "HEAD" || d.isEmpty { return true }
        if chunked {
            return Sock.writeAll(fd, Data((String(d.count, radix: 16) + "\r\n").utf8)) && Sock.writeAll(fd, d) && Sock.writeAll(fd, Data("\r\n".utf8))
        }
        return Sock.writeAll(fd, d)
    }

    public func end() { if chunked && req.method != "HEAD" { _ = Sock.writeAll(fd, Data("0\r\n\r\n".utf8)) } }

    public func send(_ code: Int, _ type: String, _ body: Data, _ headers: [String: String] = [:]) {
        var h = headers
        h["Content-Type"] = type
        head(code, h, length: Int64(body.count))
        write(body)
    }

    public func text(_ code: Int, _ s: String, _ headers: [String: String] = [:]) { send(code, "text/plain; charset=utf-8", Data(s.utf8), headers) }
}

/// A tiny multi-threaded HTTP/1.1 server (one thread per connection, one request per connection).
public final class HttpServer {
    public typealias Handler = (HttpRequest, HttpResponder) -> Void
    private var fd: Int32 = -1
    public private(set) var port: UInt16 = 0
    private let handler: Handler
    private var running = false
    private let lock = NSLock()

    public init(handler: @escaping Handler) { self.handler = handler }

    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Tries the given ports (0 = any free one). Returns false when nothing could be opened.
    public func start(ports: [UInt16] = [8765, 8766, 8767, 0]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if running { return true }
        for p in ports {
            let s = socket(AF_INET, sockStream, 0)
            if s < 0 { continue }
            var one: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            Sock.noSigPipe(s)
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = p.bigEndian
            addr.sin_addr = in_addr(s_addr: INADDR_ANY)
            let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if ok != 0 || listen(s, 64) != 0 { close(s); continue }
            var bound = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
            fd = s
            port = UInt16(bigEndian: bound.sin_port)
            running = true
            let t = Thread { [weak self] in self?.acceptLoop(s) }
            t.name = "http-accept"
            t.start()
            return true
        }
        return false
    }

    public func stop() {
        lock.lock()
        if running { running = false; shutdown(fd, Int32(SHUT_RDWR)); close(fd); fd = -1 }
        lock.unlock()
    }

    private func acceptLoop(_ s: Int32) {
        while true {
            var addr = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let c = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(s, $0, &len) } }
            if c < 0 {
                if errno == EINTR { continue }
                return
            }
            let ip = Sock.ipString(addr)
            Sock.noSigPipe(c)
            Thread.detachNewThread { [weak self] in
                self?.serve(c, ip: ip)
                close(c)
            }
        }
    }

    private func serve(_ c: Int32, ip: String) {
        Sock.setTimeout(c, seconds: 30)
        var buf = Data()
        var tmp = [UInt8](repeating: 0, count: 8192)
        while buf.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = recv(c, &tmp, tmp.count, 0)
            if n <= 0 || buf.count > 65536 { return }
            buf.append(contentsOf: tmp[0..<n])
        }
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)), let headText = String(data: buf[..<end.lowerBound], encoding: .utf8) else { return }
        let lines = headText.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ").map(String.init)
        guard first.count >= 2 else { return }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { headers[String(l[..<i]).lowercased()] = String(l[l.index(after: i)...]).trimmed() } }
        let target = first[1]
        let path = target.before("?")
        let query = target.contains("?") ? target.after("?") : ""
        let req = HttpRequest(method: first[0].uppercased(), path: path.removingPercentEncoding ?? path, query: query, headers: headers,
                              remoteIP: ip, version: first.count > 2 ? first[2] : "HTTP/1.0")
        Sock.setTimeout(c, seconds: 120)
        let r = HttpResponder(fd: c, req: req)
        handler(req, r)
    }
}

// MARK: - UDP (unicast SSDP)

public enum Udp {
    /// Sends [message] to each address (port [port]) and collects replies for [seconds].
    /// Unicast only: iOS needs a special Apple permission for multicast, but not for this.
    public static func sweep(hosts: [String], port: UInt16, message: String, seconds: Double, onReply: (String, String) -> Void) {
        let s = socket(AF_INET, sockDgram, 0)
        guard s >= 0 else { return }
        defer { close(s) }
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let bytes = Array(message.utf8)
        for (i, h) in hosts.enumerated() {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            guard inet_pton(AF_INET, h, &addr.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if i % 32 == 31 { usleep(2000) }
        }
        let end = Date().addingTimeInterval(seconds)
        var buf = [UInt8](repeating: 0, count: 4096)
        var resent = false
        while Date() < end {
            var from = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &len) } }
            if n > 0 { onReply(Sock.ipString(from), String(decoding: buf[0..<n], as: UTF8.self)) }
            // A second round for devices that missed the first (UDP can drop).
            if !resent && Date() > end.addingTimeInterval(-seconds / 2) {
                resent = true
                for h in hosts {
                    var addr = sockaddr_in()
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = port.bigEndian
                    guard inet_pton(AF_INET, h, &addr.sin_addr) == 1 else { continue }
                    _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                }
            }
        }
    }

    /// Every other address in the phone's /24 network.
    public static func subnetHosts(of ip: String) -> [String] {
        let p = ip.split(separator: ".")
        guard p.count == 4 else { return [] }
        let prefix = p[0..<3].joined(separator: ".")
        return (1...254).map { "\(prefix).\($0)" }.filter { $0 != ip }
    }

    public static func mSearch(_ st: String, host: String = "239.255.255.250") -> String {
        "M-SEARCH * HTTP/1.1\r\nHOST: \(host):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: \(st)\r\n\r\n"
    }

    public static func location(_ reply: String) -> String? {
        Rx("^LOCATION:\\s*(\\S+)", ignoreCase: true, multiline: true).first(reply)?[1]
    }
}

// MARK: - Blocking HTTP client (for background threads only)

public enum Http {
    public struct Result {
        public let data: Data
        public let status: Int
        public let finalUrl: String
        public let headers: [String: String]
        public var text: String { String(decoding: data, as: UTF8.self) }
        public func header(_ n: String) -> String? { headers.first { $0.key.lowercased() == n.lowercased() }?.value }
    }

    public struct Failure: Error, CustomStringConvertible { public let description: String }

    public static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    public static func request(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 15) throws -> Result {
        guard let u = URL(string: url) else { throw Failure(description: "bad address") }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        r.httpShouldHandleCookies = false
        for (k, v) in headers where k.lowercased() != "range" || method == "GET" { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = body
        let sem = DispatchSemaphore(value: 0)
        var out: Result?
        var err: Error?
        let t = session.dataTask(with: r) { d, resp, e in
            if let h = resp as? HTTPURLResponse {
                var hs: [String: String] = [:]
                for (k, v) in h.allHeaderFields { hs["\(k)"] = "\(v)" }
                out = Result(data: d ?? Data(), status: h.statusCode, finalUrl: h.url?.absoluteString ?? url, headers: hs)
            } else { err = e ?? Failure(description: "no answer") }
            sem.signal()
        }
        t.resume()
        if sem.wait(timeout: .now() + timeout + 5) == .timedOut { t.cancel(); throw Failure(description: "timed out") }
        if let o = out { return o }
        throw err ?? Failure(description: "failed")
    }

    public static func get(_ url: String, headers: [String: String] = [:], timeout: TimeInterval = 15) throws -> Result {
        let r = try request(url, headers: headers, timeout: timeout)
        if r.status >= 400 { throw Failure(description: "HTTP \(r.status)") }
        return r
    }

    /// Bytes with up to 3 tries.
    public static func bytes(_ url: String, headers: [String: String]) throws -> Data {
        var last: Error = Failure(description: "failed")
        for attempt in 0..<3 {
            do { return try get(url, headers: headers.filter { $0.key.lowercased() != "range" }, timeout: 30).data }
            catch { last = error; Thread.sleep(forTimeInterval: 0.5 * Double(attempt + 1)) }
        }
        throw last
    }
}
