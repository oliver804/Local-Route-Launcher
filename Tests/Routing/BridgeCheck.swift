import Foundation
import Network

@main enum BridgeCheck {
    static func main() async throws {
        guard (2...3).contains(CommandLine.arguments.count), let port = UInt16(CommandLine.arguments[1]),port != 0 else { exit(64) }
        let upstream = Tunnel(endpoint:.hostPort(host:"127.0.0.1",port:.init(rawValue:port)!),tlsHost:nil)
        let targets = CommandLine.arguments.count == 3
            ? BridgeTarget.allCases.filter { $0.rawValue == CommandLine.arguments[2] }
            : BridgeTarget.allCases
        guard !targets.isEmpty else { exit(64) }
        let relay = try LocalBridge(tunnel:upstream, targets:targets)
        defer { relay.stop() }
        let config = try await relay.profile()
        FileHandle.standardOutput.write(config+Data([10]))
        _ = readLine()
        let stats = relay.snapshot()
        print(stats.tunnels[.gemini,default:0],stats.tunnels[.muse,default:0],stats.errors,stats.dns)
    }
}
