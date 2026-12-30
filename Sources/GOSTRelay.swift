import Foundation
import Network
import Security
import Darwin

// One ephemeral loopback listener per native launch. Only the authorized process
// can open tunnels. The app owns its inner TLS session, the launcher owns the
// outer TLS session to the HTTPS proxy. Only inspect the CONNECT method and HTTP status prefix. Never log traffic.
final class GOSTRelay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LocalRouteLauncher.HTTPS")
    private let listener: NWListener
    private let upstream: NWEndpoint
    private let host: String
    // All mutable state and transport callbacks run on queue.
    private var owner: pid_t?
    private var pending: [NWConnection] = []
    private var streams: [UInt16: Stream] = [:]
    private var stopped = false
    private var tunnels = 0

    init(upstream endpoint: ProxyEndpoint) throws {
        guard endpoint.scheme == .https, let number = UInt16(exactly: endpoint.port), number != 0,
              let port = NWEndpoint.Port(rawValue: number) else {
            throw LauncherError("请检查代理设置")
        }
        host = endpoint.host
        upstream = .hostPort(host: NWEndpoint.Host(host), port: port)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.pending.count + self.streams.count < 128 else {
                connection.cancel()
                return
            }
            // Launch Services may report the PID after the first connection.
            if self.owner == nil { self.pending.append(connection) }
            else { self.accept(connection) }
        }
        listener.start(queue: queue)
    }

    func localEndpoint() async throws -> ProxyEndpoint {
        for _ in 0..<100 {
            switch listener.state {
            case .ready:
                if let port = listener.port {
                    return try ProxyEndpoint(host: "127.0.0.1", port: String(port.rawValue))
                }
            case .failed(let error): throw error
            case .cancelled: throw CancellationError()
            default: break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw LauncherError("请检查代理设置")
    }

    func authorize(_ pid: pid_t) {
        queue.sync {
            guard !stopped else { return }
            closeStreams()
            tunnels = 0
            owner = pid
            for connection in pending { accept(connection) }
            pending.removeAll()
        }
    }

    func finishProbe() {
        queue.sync {
            owner = nil
            closeStreams()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            listener.cancel()
            pending.forEach { $0.cancel() }
            pending.removeAll()
            closeStreams()
        }
    }

    private func closeStreams() {
        for stream in Array(streams.values) { stream.close() }
        streams.removeAll()
    }

    // Only report live pairs with a successful CONNECT response from the authenticated
    // proxy. Never attribute the launcher's preflight curl request to an app.
    func statistics(for pid: pid_t) -> (routes: Set<String>, tunnels: Int)? {
        queue.sync {
            guard !stopped, owner == pid, let port = listener.port else { return nil }
            let routes = Set(streams.compactMap { source, stream in
                stream.tunnel.established ? "127.0.0.1:\(source)->127.0.0.1:\(port.rawValue)" : nil
            })
            return (routes, tunnels)
        }
    }

    private func accept(_ connection: NWConnection) {
        guard let owner, let port = listener.port,
              case let .hostPort(_, source) = connection.endpoint,
              Self.ownsSocket(owner, source: source.rawValue, destination: port.rawValue) else {
            connection.cancel()
            return
        }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        // Evaluate against the configured identity, including an IP SAN when
        // the GOST certificate was issued directly for the server address.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [host] _, trust, complete in
            let ref = sec_trust_copy_ref(trust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustSetPolicies(ref, policy) == errSecSuccess else { complete(false); return }
            #if RELAY_TEST
            RelayTestTrust.configure(ref)
            #endif
            complete(SecTrustEvaluateWithError(ref, nil))
        }, .global(qos: .userInitiated))
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        params.preferNoProxies = true
        let remote = NWConnection(to: upstream, using: params)
        let stream = Stream(client: connection, remote: remote, onTunnel: { [weak self] in
            self?.tunnels += 1
        }) { [weak self] in
            self?.streams.removeValue(forKey: source.rawValue)
        }
        streams[source.rawValue] = stream
        stream.start(queue: queue)
    }

    // A random local port alone is not authorization. Match the accepted
    // socket's reverse tuple in this launch's process, fail closed on errors.
    private static func ownsSocket(_ pid: pid_t, source: UInt16, destination: UInt16) -> Bool {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let stride = MemoryLayout<proc_fdinfo>.stride
        guard bytes > 0 else { return false }
        var fds = [proc_fdinfo](repeating: .init(), count: Int(bytes) / stride + 32)
        let used = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard used > 0 else { return false }
        let loopback = inet_addr("127.0.0.1")
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let pair = info.psi.soi_proto.pri_tcp.tcpsi_ini
            if pair.insi_lport == source.bigEndian && pair.insi_fport == destination.bigEndian &&
                pair.insi_laddr.ina_46.i46a_addr4.s_addr == loopback &&
                pair.insi_faddr.ina_46.i46a_addr4.s_addr == loopback { return true }
        }
        return false
    }

    private final class Stream {
        let client: NWConnection
        let remote: NWConnection
        let onTunnel: () -> Void
        let onClose: () -> Void
        private var closed = false
        private(set) var tunnel = ConnectStatus()

        init(client: NWConnection, remote: NWConnection, onTunnel: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.client = client
            self.remote = remote
            self.onTunnel = onTunnel
            self.onClose = onClose
        }

        func start(queue: DispatchQueue) {
            for connection in [client, remote] {
                connection.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .failed, .cancelled: self?.close()
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
            queue.asyncAfter(deadline: .now() + 12) { [weak self] in
                if let self, case .ready = self.remote.state { return }
                self?.close()
            }
            pump(client, remote)
            pump(remote, client)
        }

        // Limit each direction to one outstanding buffer. Drain a final
        // nonempty receive before closing the pair.
        private func pump(_ from: NWConnection, _ to: NWConnection) {
            from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] bytes, _, done, error in
                guard let self, !self.closed else { return }
                guard let bytes, !bytes.isEmpty else { self.close(); return }
                if from === self.client { self.tunnel.request(bytes) }
                else if self.tunnel.response(bytes) { self.onTunnel() }
                to.send(content: bytes, completion: .contentProcessed { [weak self] sendError in
                    guard let self, !self.closed else { return }
                    if done || error != nil || sendError != nil { self.close() }
                    else { self.pump(from, to) }
                })
            }
        }

        func close() {
            guard !closed else { return }
            closed = true
            client.cancel()
            remote.cancel()
            onClose()
        }
    }
}

// Observe only the initial method and status, even if split across TCP reads.
// Forwarding never waits for a complete header, and no destination is retained.
struct ConnectStatus {
    private var method = Data()
    private var status = Data()
    private(set) var established = false

    mutating func request(_ bytes: Data) {
        if method.count < 8 { method.append(bytes.prefix(8 - method.count)) }
    }

    // Return true exactly once per successful tunnel.
    mutating func response(_ bytes: Data) -> Bool {
        guard status.count < 13 else { return false }
        status.append(bytes.prefix(13 - status.count))
        guard status.count == 13, method.elementsEqual("CONNECT ".utf8),
              status.starts(with: "HTTP/1.1 200".utf8) || status.starts(with: "HTTP/1.0 200".utf8),
              status.last == 32 || status.last == 13 else { return false }
        established = true
        return true
    }
}
