import Foundation
import Network

// The proxy and the DNS resolver have separate TLS trust policies.
// The resolver always uses the OS trust store.
final class DNSClient: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!

    @available(macOS 14.0, *)
    init(tunnel: Tunnel) {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.proxyConfigurations = [tunnel.proxy]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func stop() { session.invalidateAndCancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func resolve(_ data: Data, completion: @escaping (Data?) -> Void) -> URLSessionDataTask? {
        guard (12...65507).contains(data.count), data[2] & 0xf8 == 0,
              data[4] == 0, data[5] == 1 else { completion(nil); return nil }
        var request = URLRequest(url: URL(string: "https://8.8.8.8/dns-query")!)
        request.httpMethod = "POST"
        request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        request.httpBody = data
        let task = session.dataTask(with: request) { bytes, response, error in
            guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.mimeType == "application/dns-message", let bytes,
                  (12...65507).contains(bytes.count), bytes[2] & 128 != 0,
                  bytes.prefix(2) == data.prefix(2) else { completion(nil); return }
            completion(bytes)
        }
        task.resume()
        return task
    }
}
