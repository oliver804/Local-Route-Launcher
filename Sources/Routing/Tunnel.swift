import Foundation
import Network
import Security

struct Tunnel {
    let endpoint: NWEndpoint
    let tlsHost: String?

    func tlsOptions(_ host: String) -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, finish in
            let ref = sec_trust_copy_ref(trust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustSetPolicies(ref, policy) == errSecSuccess else { finish(false); return }
            finish(SecTrustEvaluateWithError(ref, nil))
        }, .global())
        return tls
    }

    @available(macOS 14.0, *)
    var proxy: ProxyConfiguration {
        var config = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: tlsHost.map(tlsOptions))
        config.allowFailover = false
        return config
    }

    func makeConnection() -> NWConnection {
        let params = NWParameters(tls: tlsHost.map(tlsOptions), tcp: NWProtocolTCP.Options())
        params.preferNoProxies = true
        return NWConnection(to: endpoint, using: params)
    }
    static func authority(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let address, let port) = endpoint, port.rawValue != 0 else { return nil }
        switch address {
        case .name(let name, _):
            guard !name.isEmpty, name.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46
            }) else { return nil }
            return "\(name):\(port.rawValue)"
        case .ipv4(let ip): return "\(ip):\(port.rawValue)"
        case .ipv6(let ip): return "[\(ip)]:\(port.rawValue)"
        @unknown default: return nil
        }
    }

    static func connect(_ connection: NWConnection, destination: NWEndpoint, completion: @escaping (Data?) -> Void) {
        guard let host = authority(destination) else { completion(nil); return }
        let header = "CONNECT \(host) HTTP/1.1\r\nHost: \(host)\r\n\r\n"
        var response = Data()
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, done, error in
                guard error == nil, !done, let bytes, !bytes.isEmpty else { completion(nil); return }
                response.append(bytes)
                if let end = response.range(of: Data("\r\n\r\n".utf8)) {
                    guard response.starts(with: "HTTP/1.1 200 ".utf8) || response.starts(with: "HTTP/1.0 200 ".utf8)
                    else { completion(nil); return }
                    completion(Data(response[end.upperBound...]))
                } else if response.count < 16384 { receive() }
                else { completion(nil) }
            }
        }
        connection.send(content: Data(header.utf8), completion: .contentProcessed { err in
            if err == nil { receive() } else { completion(nil) }
        })
    }
}
