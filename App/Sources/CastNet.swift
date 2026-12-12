import Foundation
import Network
import JardasCore

/// TLS connection to a Chromecast (port 8009). Chromecasts use their own certificates, so any is accepted.
final class NWCastTransport: CastTransport {
    var onData: ((Data) -> Void)?
    var onState: ((Bool, String?) -> Void)?
    private let endpoint: NWEndpoint
    private var conn: NWConnection?
    private let q = DispatchQueue(label: "cast-tls")

    init(endpoint: NWEndpoint) { self.endpoint = endpoint }

    func connect() {
        conn?.cancel()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, q)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.connectionTimeout = 8
        let c = NWConnection(to: endpoint, using: NWParameters(tls: tls, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready: self?.onState?(true, nil); self?.receive()
            case .failed(let e): self?.onState?(false, e.localizedDescription)
            case .cancelled: self?.onState?(false, nil)
            default: break
            }
        }
        c.start(queue: q)
    }

    private func receive() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            if let d = d, !d.isEmpty { self?.onData?(d) }
            if done || err != nil { self?.onState?(false, err?.localizedDescription); return }
            self?.receive()
        }
    }

    func send(_ d: Data) { conn?.send(content: d, completion: .contentProcessed { _ in }) }
    func close() { conn?.cancel(); conn = nil }
}

/// Finds Chromecasts and the Jardascast TV app by their Bonjour announcements.
final class BonjourFinder {
    struct Found { let name: String; let model: String?; let endpoint: NWEndpoint; let id: String }
    private var browsers: [NWBrowser] = []
    private let q = DispatchQueue(label: "bonjour")

    func start(onCast: @escaping (Found) -> Void, onTvApp: @escaping (String) -> Void) {
        stop()
        let cast = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
        cast.browseResultsChangedHandler = { results, _ in
            for r in results {
                var name = "Chromecast", model: String?, id = "\(r.endpoint)"
                if case .bonjour(let txt) = r.metadata {
                    if let fn = txt["fn"] { name = fn }
                    model = txt["md"]
                    if let i = txt["id"] { id = i }
                }
                onCast(Found(name: name, model: model, endpoint: r.endpoint, id: id))
            }
        }
        cast.start(queue: q)
        let tv = NWBrowser(for: .bonjour(type: "_jardascast._tcp", domain: nil), using: .tcp)
        tv.browseResultsChangedHandler = { [weak self] results, _ in
            for r in results { self?.resolve(r.endpoint) { hostPort in onTvApp(hostPort) } }
        }
        tv.start(queue: q)
        browsers = [cast, tv]
    }

    func stop() { browsers.forEach { $0.cancel() }; browsers = [] }

    /// "ip:port" of a Bonjour service (connect once and read where we ended up).
    private func resolve(_ ep: NWEndpoint, _ done: @escaping (String) -> Void) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: ep, using: params)
        var finished = false
        c.stateUpdateHandler = { st in
            guard !finished else { return }
            switch st {
            case .ready:
                finished = true
                if case .hostPort(let h, let p) = c.currentPath?.remoteEndpoint {
                    var host = "\(h)"
                    if let pct = host.firstIndex(of: "%") { host = String(host[..<pct]) }
                    done("\(host):\(p.rawValue)")
                }
                c.cancel()
            case .failed, .cancelled: finished = true; c.cancel()
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 6) { if !finished { finished = true; c.cancel() } }
    }
}
