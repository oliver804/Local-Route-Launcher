import Foundation
import Network

enum BridgeTarget: String, CaseIterable {
    case gemini, muse
    var name: String { self == .gemini ? "Gemini" : "Muse" }
    var bundleID: String { self == .gemini ? "com.google.GeminiMacOS" : "com.meta.endo" }
    var match: String { bundleID + ";/Applications/" + name + ".app/*" }
}

struct BridgeStats {
    var tunnels: [BridgeTarget: Int] = [:]
    var dns = 0
    var errors = 0
}

// A single queue owns listeners, accepted connections and counters. Per-run secrets
// are passed only to the embedded CLI through its private stdin pipe.
final class LocalBridge: @unchecked Sendable {
    let targets: [BridgeTarget]
    private var upstream: (tunnel: Tunnel, dns: DNSClient)?
    fileprivate let queue = DispatchQueue(label: "local.route.bridge.sessions")
    fileprivate let secrets: [String: String]
    fileprivate var stats = BridgeStats()
    private let listener: NWListener
    private var sessions = [ObjectIdentifier: BridgeSession]()
    private var stopped = false

    init(tunnel: Tunnel? = nil, targets: [BridgeTarget]) throws {
        self.targets = targets
        secrets = Dictionary(uniqueKeysWithValues: targets.map { ($0.rawValue, UUID().uuidString) })
        if let tunnel {
            guard #available(macOS 14.0, *) else { throw URLError(.unsupportedURL) }
            upstream = (tunnel, DNSClient(tunnel: tunnel))
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] client in
            guard let self, !self.stopped, let upstream = self.upstream, self.sessions.count < 256
            else { client.cancel(); return }
            let session = BridgeSession(owner: self, client: client, tunnel: upstream.tunnel, dns: upstream.dns)
            self.sessions[ObjectIdentifier(session)] = session
            session.start()
        }
        listener.start(queue: queue)
    }

    static func safePath(_ path: String) -> Bool {
        !path.contains(where: { ",;*?[]\\\n\r".contains($0) })
    }

    func profile(path: String? = nil) async throws -> Data {
        for _ in 0..<100 {
            if case .failed(let e) = listener.state { throw e }
            if case .cancelled = listener.state { throw CancellationError() }
            if case .ready = listener.state, let port = listener.port {
                var configs = [[String: Any]](), rules = [[String: Any]]()
                for item in targets {
                    let id = item.rawValue
                    configs.append(["id": id, "name": id, "type": "socks5", "host": "127.0.0.1",
                                    "port": Int(port.rawValue), "username": id,
                                    "password": secrets[id]!, "sendDomain": false])
                    var match = item.match
                    if let path {
                        // ProxyBridge accepts globs and delimited lists. Never let a chosen
                        // application path inject more selectors into a rule.
                        match = item.bundleID
                        if Self.safePath(path) {
                            match += ";" + path + "/*"
                        }
                    }
                    for proto in ["TCP", "UDP"] {
                        rules.append(["processNames": match, "targetHosts": "*", "targetPorts": "*",
                                      "protocol": proto, "action": id, "enabled": true, "includeLocalhost": false])
                    }
                }
                return try JSONSerialization.data(withJSONObject: [
                    "name": "Local Route Launcher", "dnsEnabled": false, "trafficLoggingEnabled": false,
                    "runAtStartup": false, "proxyConfigs": configs, "proxyRules": rules])
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw URLError(.timedOut)
    }

    func snapshot() -> BridgeStats { queue.sync { stats } }
    func connections() -> Int {
        queue.sync { sessions.values.filter { $0.active && $0.upstream != nil && !$0.closed }.count }
    }
    fileprivate func remove(_ session: BridgeSession) { sessions[ObjectIdentifier(session)] = nil }
    // Keep the authenticated port reserved until the shared extension is stopped.
    // Accept, detach and attach are serialized. A session never changes upstream.
    func activate(_ tunnel: Tunnel) throws {
        try queue.sync {
            guard #available(macOS 14.0, *) else { throw URLError(.unsupportedURL) }
            guard !stopped, upstream == nil, case .ready = listener.state else { throw URLError(.cannotConnectToHost) }
            stats = BridgeStats()
            upstream = (tunnel, DNSClient(tunnel: tunnel))
        }
    }
    private func disconnect() {
        let old = upstream
        upstream = nil
        for session in Array(sessions.values) { session.close() }
        old?.dns.stop()
    }
    func deactivate() { queue.sync { disconnect() } }
    func stop() {
        queue.sync {
            stopped = true
            listener.cancel()
            disconnect()
        }
    }
}

private final class BridgeSession {
    // A session is owned by the server. All delayed callbacks use weak references.
    unowned let owner: LocalBridge
    let client: NWConnection
    let tunnel: Tunnel
    let dns: DNSClient
    var upstream: NWConnection?
    var udpListener: NWListener?
    var udpPeer: NWConnection?
    var user: BridgeTarget?
    var closed = false
    var active = false
    var requests = 0
    let ok = Data([5,0,0,1,127,0,0,1])

    init(owner: LocalBridge, client: NWConnection, tunnel: Tunnel, dns: DNSClient) {
        self.tunnel = tunnel
        self.dns = dns
        self.owner = owner
        self.client = client
    }

    func close(gracefully: Bool = false) {
        guard !closed else { return }
        closed = true
        if gracefully { client.cancel() } else { client.forceCancel() }
        upstream?.forceCancel()
        udpListener?.cancel()
        udpPeer?.forceCancel()
        owner.remove(self)
    }

    func start() {
        client.start(queue: owner.queue)
        owner.queue.asyncAfter(deadline: .now()+20) { [weak self] in
            if let self, !self.active { self.close() }
        }
        read(2) { s,h in
            guard h[0] == 5, h[1] > 0 else { s.close(); return }
            s.read(Int(h[1])) { s,methods in
                guard methods.contains(2) else { s.close(); return }
                s.send(Data([5,2])) { $0.authenticate() }
            }
        }
    }

    func read(_ n: Int, _ body: @escaping (BridgeSession,Data)->Void) {
        guard n > 0 else { close(); return }
        client.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data,_,_,error in
            guard let self, !self.closed else { return }
            guard error == nil, let data, data.count == n else { self.close(); return }
            body(self,Data(data))
        }
    }
    func send(_ bytes: Data, _ next: @escaping (BridgeSession)->Void) {
        client.send(content: bytes, completion: .contentProcessed { [weak self] e in
            guard let self, !self.closed else { return }
            if e == nil { next(self) } else { self.close() }
        })
    }
    func authenticate() {
        read(2) { s,h in
            guard h[0] == 1, h[1] > 0 else { s.close(); return }
            s.read(Int(h[1])+1) { s,d in
                let key = String(decoding: d.dropLast(), as: UTF8.self)
                guard let pass = s.owner.secrets[key], Int(d.last!) == pass.utf8.count else { s.close(); return }
                s.read(pass.utf8.count) { s,p in
                    guard p == Data(pass.utf8) else { s.close(); return }
                    s.user = BridgeTarget(rawValue: key)
                    s.send(Data([1,0])) { $0.request() }
                }
            }
        }
    }
    func request() {
        read(4) { s,h in
            guard h[0] == 5, h[2] == 0, [1,4].contains(h[3]) else { s.close(); return }
            s.read(h[3] == 1 ? 6 : 18) { s,bytes in
                if h[1] == 3 && s.user != nil { s.associate(); return }
                let p = UInt16(bytes[bytes.count-2]) << 8 | UInt16(bytes.last!)
                let addr = Data(bytes.dropLast(2))
                guard h[1] == 1, [80,443,5228,5229,5230].contains(p),
                      let port = NWEndpoint.Port(rawValue: p) else { s.reject(); return }
                let host: NWEndpoint.Host
                if let ip = IPv4Address(addr), addr[0] != 127, addr[0] != 0, addr[0] < 224,
                   !addr.starts(with: [169,254]) { host = .ipv4(ip) }
                else if let ip = IPv6Address(addr), !ip.isLoopback, !ip.isLinkLocal, !ip.isMulticast,
                        addr != Data(count: 16) { host = .ipv6(ip) }
                else { s.reject(); return }
                s.connect(.hostPort(host: host, port: port))
            }
        }
    }
    func reject() {
        owner.stats.errors += 1
        // A forced TCP reset can discard the SOCKS failure before the client
        // reads it. Finish the reply with a FIN. Explicit stops still abort.
        client.send(content: Data([5,5,0,1,0,0,0,0,0,0]), contentContext: .finalMessage,
                    isComplete: true, completion: .contentProcessed { [weak self] error in
            self?.close(gracefully: error == nil)
        })
    }
    func connect(_ endpoint: NWEndpoint) {
        let remote = tunnel.makeConnection()
        upstream = remote
        // Send CONNECT exactly once, after TCP and (if enabled) TLS are ready.
        // All callbacks are serialized on owner.queue.
        var started = false
        remote.stateUpdateHandler = { [weak self, weak remote] state in
            guard let self, let remote, !self.closed, !started else { return }
            switch state {
            case .ready:
                started = true
                Tunnel.connect(remote, destination: endpoint) { [weak self] first in
                    guard let self, !self.closed, let user = self.user else { return }
                    guard let first else { self.reject(); return }
                    self.owner.stats.tunnels[user,default: 0] += 1
                    self.active = true
                    self.send(self.ok + Data([0,0]) + first) { s in
                        s.pump(s.client, remote)
                        s.pump(remote, s.client)
                    }
                }
            case .failed, .waiting:
                started = true
                self.reject()
            default: break
            }
        }
        remote.start(queue: owner.queue)
    }
    func pump(_ src: NWConnection, _ dst: NWConnection) {
        src.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data,_,done,error in
            guard let self, !self.closed else { return }
            guard error == nil, let data, !data.isEmpty else { self.close(); return }
            dst.send(content: data, completion: .contentProcessed { [weak self] e in
                guard let self, !self.closed else { return }
                if done || e != nil { self.close() } else { self.pump(src,dst) }
            })
        }
    }
    func associate() {
        let params = NWParameters.udp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: params) else { reject(); return }
        udpListener = listener
        listener.newConnectionHandler = { [weak self] peer in
            guard let self, !self.closed, self.udpPeer == nil else { peer.cancel(); return }
            self.udpPeer = peer
            peer.start(queue: self.owner.queue)
            self.receive(peer)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            if case .failed = state { self.close(); return }
            guard case .ready = state, let p = self.udpListener?.port?.rawValue else { return }
            self.active = true
            self.send(self.ok + Data([UInt8(p>>8),UInt8(truncatingIfNeeded:p)])) { s in
                // The UDP association lives only as long as its authenticated TCP control.
                s.read(1) { s,_ in s.close() }
            }
        }
        listener.start(queue: owner.queue)
    }
    func receive(_ peer: NWConnection) {
        peer.receiveMessage { [weak self] data,_,_,err in
            guard let self, !self.closed else { return }
            guard err == nil, let data else { self.close(); return }
            self.receive(peer)
            guard self.requests < 16, data.count >= 10, data.starts(with: [0,0,0]),
                  [1,4].contains(data[3]) else { return }
            let n = data[3] == 1 ? 10 : 22
            guard data.count >= n+12, data[n-2] == 0, data[n-1] == 53 else { return }
            let header = Data(data.prefix(n))
            let queue = self.owner.queue
            self.requests += 1
            // Even rejected queries complete once. Keep one decrement per request.
            _ = self.dns.resolve(Data(data.dropFirst(n))) { [weak self] answer in
                queue.async { [weak self] in
                    guard let self, !self.closed else { return }
                    self.requests -= 1
                    guard let answer else { self.owner.stats.errors += 1; return }
                    self.owner.stats.dns += 1
                    peer.send(content: header+answer, completion: .idempotent)
                }
            }
        }
    }
}
