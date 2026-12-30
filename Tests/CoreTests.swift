import Foundation

@main
enum CoreTests {
    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
            count += 1
        }
        for (method, response, succeeds) in [
            ("CONNECT ", "HTTP/1.1 200 Connection established", true),
            ("CONNECT ", "HTTP/1.0 200\r\n", true),
            ("CONNECT ", "HTTP/1.1 502 Bad Gateway", false),
            ("CONNECT ", "HTTP/1.1 407 Proxy Authentication Required", false),
            ("CONNECT ", "HTTP/1.1 2001 Invalid", false),
            ("GET /abc", "HTTP/1.1 200 OK", false)
        ] {
            var status = ConnectStatus()
            for byte in method.utf8 { status.request(Data([byte])) }
            var notifications = 0
            for byte in response.utf8 where status.response(Data([byte])) { notifications += 1 }
            check(status.established == succeeds && notifications == (succeeds ? 1 : 0), "Fragmented CONNECT status")
        }
        let local = try ProxyEndpoint(host: " 127.0.0.1 ", port: "7890")
        check(local.url == "http://127.0.0.1:7890", "default endpoint")
        let ipv6 = try ProxyEndpoint(host: "[::1]", port: "7890")
        check(ipv6.url == "http://[::1]:7890", "IPv6 bracketing")
        check(ipv6.matches(remote: "[::1]:7890"), "IPv6 socket matching")
        for invalid in ["http://127.0.0.1", "127.0.0.1:7890", "a;b", "a b", "user@host", "$(id)", "a/path", "", "-invalid", "a..b"] {
            do { _ = try ProxyEndpoint(host: invalid, port: "7890"); fatalError("Accepted invalid host: \(invalid)") }
            catch { count += 1 }
        }
        for port in ["0", "65536", "-1", "+80", "abc", "", "1 2"] {
            do { _ = try ProxyEndpoint(host: "localhost", port: port); fatalError("Accepted invalid port") }
            catch { count += 1 }
        }
        check(local.launchArguments.contains("--proxy-server=http://127.0.0.1:7890"), "proxy flag")
        check(!local.launchArguments.contains("--no-sandbox"), "preserve sandbox")
        check(local.environment["HTTPS_PROXY"] == local.url && local.environment["https_proxy"] == local.url, "proxy environment")
        check(local.environment["NO_PROXY"] == "localhost,127.0.0.1,::1", "local tools bypass")
        let rows = ProcessRow.parse(" 100 1 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n101 100 /Applications/App With Spaces.app/helper\n102 101 /bin/tool\n200 1 /another/app\n")
        check(rows.count == 4 && rows[1].executable.contains("With Spaces"), "process paths with spaces")
        check(ProcessRow.family(roots: [100], rows: rows) == [100, 101, 102], "descendants exclude unrelated apps")
        let sockets = TCPConnection.parse("p100\nf10\nn127.0.0.1:53000->127.0.0.1:7890\np101\nf11\nn[::1]:53001->[::1]:7890\n")
        check(sockets.count == 2 && sockets[1].pid == 101, "lsof parsing")
        check(TCPConnection.warnings(CommandResult(status: 1, output: "p100\nf10\nn127.0.0.1:53000->127.0.0.1:7890\n")).isEmpty, "valid lsof output with exit 1 is not an error")
        check(!TCPConnection.warnings(CommandResult(status: 1, output: "lsof: permission denied\n")).isEmpty, "real lsof error remains visible")
        check(local.matches(remote: sockets[0].remote), "proxy socket matching")
        check(!local.matches(remote: "127.0.0.1:17890"), "port matching must be exact")
        check(ProxyProbe.interpret(CommandResult(status: 0, output: "\n200 403\n")).usable, "HTTP 403 still proves tunnel and TLS")
        check(!ProxyProbe.interpret(CommandResult(status: 60, output: "TLS error\n200 000\n")).usable, "TLS failure must not report success")
        check(!ProxyProbe.interpret(CommandResult(status: 7, output: "refused\n000 000\n")).usable, "closed proxy must fail")
        check(!ProxyProbe.interpret(CommandResult(status: 56, output: "\n407 000\n")).usable, "proxy auth must fail")
        let result = try Commands.run("/usr/bin/printf", ["%s", "literal;$(id)"])
        check(result.output == "literal;$(id)", "arguments never evaluated by shell")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lrl-targets-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (kind, id) in [(ApplicationKind.chatgpt, "com.openai.codex"), (.antigravity, "com.google.antigravity"), (.antigravityIDE, "com.google.antigravity-ide"),
                           (.gemini, "com.google.GeminiMacOS"), (.muse, "com.meta.endo")] {
            let app = folder.appendingPathComponent(kind.bundleName + ".app")
            let executable = app.appendingPathComponent("Contents/MacOS/Test")
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            var plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": kind.bundleName, "CFBundleExecutable": "Test", "CFBundlePackageType": "APPL", "ChromiumBaseVersion": "test"]
            if kind.isNative { plist.removeValue(forKey: "ChromiumBaseVersion") }
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
            let found = try TargetApplication(path: app.path, kind: kind)
            check(found.kind == kind && found.identifier == id, "Recognize exact target identity")
            do { _ = try TargetApplication(path: app.path, kind: kind == .chatgpt ? .antigravity : .chatgpt); fatalError("Cross-app selection accepted") }
            catch is LauncherError { count += 1 }
        }
        check(!ApplicationKind.antigravity.accepts(identifier: "com.lbjlaq.antigravity-tools"), "Reject unrelated Antigravity Tools")
        check(ApplicationKind.antigravityIDE.probeURL != ApplicationKind.chatgpt.probeURL, "Probe target isolation")
        check(ApplicationKind.allCases.count == 5, "Five fixed apps")
        let gemini = try ApplicationKind.gemini.launchEnvironment(local)
        check(gemini["https_proxy"] == local.url && gemini["NODE_USE_ENV_PROXY"] == nil && gemini["LAB_PROXY"] == nil, "Gemini variables")
        let muse = try ApplicationKind.muse.launchEnvironment(local)
        check(muse == ["LAB_PROXY": "1", "LAB_PROXY_HOST": local.host, "LAB_PROXY_PORT": "7890"], "Muse variables")
        for kind in [ApplicationKind.gemini, .muse] {
            let other = try ProxyEndpoint(host: "example.org", port: "8443", scheme: .https)
            do { _ = try kind.launchEnvironment(other); fatalError("HTTPS silently downgraded") } catch is LauncherError { count += 1 }
            let probe = ProxyProbe.interpret(CommandResult(status: 0, output: "200 403"), language: .english, kind: kind)
            check(probe.description.contains(kind.probeHost) && !probe.description.contains("antigravity.google"), "Correct probe host")
            let target = try TargetApplication(path: folder.appendingPathComponent(kind.bundleName + ".app").path, kind: kind)
            do { try target.checkNativeSignature(); fatalError("Unsigned client accepted") } catch is LauncherError { count += 1 }
        }
        let prefs = folder.appendingPathComponent("sys_preferences.json")
        let lease = try GeminiResolverLease.acquire(in: folder)!
        let reused = try GeminiResolverLease.acquire(in: folder)
        check(reused == nil, "Existing enabled preferences left alone")
        try lease.release()
        check(!FileManager.default.fileExists(atPath: prefs.path), "No leftover preferences")
        for value in ["{}", "bad json", "{\"EnableProxyResolver\":false}", "{\"EnableProxyResolver\":1}"] {
            let bytes = Data(value.utf8)
            try bytes.write(to: prefs)
            do { _ = try GeminiResolverLease.acquire(in: folder); fatalError("Preference conflict ignored") } catch is LauncherError {}
            check((try? Data(contentsOf: prefs)) == bytes, "Never overwrite an existing preference")
        }
        try FileManager.default.removeItem(at: prefs)
        let edited = try GeminiResolverLease.acquire(in: folder)!
        try Data("changed".utf8).write(to: prefs)
        do { try edited.release(); fatalError("Edit removed") } catch is LauncherError {}
        check((try? Data(contentsOf: prefs)) == Data("changed".utf8), "Retain concurrent edits")
        try FileManager.default.removeItem(at: prefs)
        let replaced = try GeminiResolverLease.acquire(in: folder)!
        try GeminiResolverLease.contents.write(to: prefs, options: .atomic)
        do { try replaced.release(); fatalError("Replacement removed") } catch is LauncherError {}
        check(FileManager.default.fileExists(atPath: prefs.path), "Retain replaced preferences")
        print("PASS: \(count) checks")
    }
}
