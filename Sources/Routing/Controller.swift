import AppKit
import Network
import Security

// ProxyBridge permits one CLI. Each app owns its own authenticated, in-memory
// listener. Keep both selectors installed from first launch until last exit.
@MainActor
final class EmbeddedRoutes {
    static let shared = EmbeddedRoutes()
    private struct Route {
        let endpoint: ProxyEndpoint
        let bridge: LocalBridge
        let failure: (String) -> Void
    }
    private var routes: [ApplicationKind: Route] = [:]
    private var listeners: [ApplicationKind: (path: String, bridge: LocalBridge)] = [:]
    private var child: Process?
    private var ready = false
    private var changing = false
    private var closing = false
    private var accepted = false
    private var output = ""
    private var error = ""
    private var language = AppLanguage.current
    private func copy(_ zh: String, _ en: String) -> String { RemoteCopy.text(language,zh,en) }

    func manages(_ kind: ApplicationKind) -> Bool { routes[kind] != nil }

    func active(_ kind: ApplicationKind, endpoint: ProxyEndpoint) -> LocalBridge? {
        guard ready, child?.isRunning == true, routes[kind]?.endpoint == endpoint else { return nil }
        return routes[kind]?.bridge
    }

    static func helper(_ app: URL) throws -> URL {
        let url = app.appendingPathComponent("Contents/Helpers/ProxyBridge.app")
        let policy = #"anchor apple generic and identifier "com.interceptsuite.ProxyBridge" and certificate leaf[subject.OU] = "L4HJT32Z59""#
        var req: SecRequirement?
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        guard SecRequirementCreateWithString(policy as CFString,flags,&req) == errSecSuccess,
              let req, SecStaticCodeCreateWithPath(url as CFURL,flags,&code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code,SecCSFlags(rawValue: kSecCSCheckNestedCode),req) == errSecSuccess
        else { throw LauncherError("内置 ProxyBridge 签名验证失败。请重新拷贝完整应用。") }
        return url.appendingPathComponent("Contents/MacOS/ProxyBridge")
    }

    private func consent() throws {
        if accepted { return }
        let dialog = NSAlert()
        dialog.messageText = copy("启用内置 ProxyBridge 网络扩展？", "Enable the bundled ProxyBridge network extension?")
        dialog.informativeText = copy(
            "请允许 ProxyBridge（Sourav Kalal）的扩展和网络配置。扩展可见连接元数据。使用期间请从启动器打开 Gemini 和 Muse，手动打开的另一款应用会被拦截。两款应用的 UDP 53 查询经各自代理加密发送至 Google Public DNS。扩展异常退出后可能直连。",
            "Allow the ProxyBridge extension (Sourav Kalal) and network configuration. It sees connection metadata. Open both Gemini and Muse from the launcher. Opening the other app manually while routing is active blocks its matched connections. Each app’s UDP 53 queries go to Google Public DNS over HTTPS through its proxy. An extension failure may allow direct access.")
        dialog.addButton(withTitle:copy("继续","Continue"))
        dialog.addButton(withTitle:copy("取消","Cancel"))
        guard dialog.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
        accepted = true
    }

    func enable(_ target: TargetApplication, endpoint: ProxyEndpoint, language: AppLanguage,
                failure: @escaping (String) -> Void) async throws {
        guard #available(macOS 14.0, *) else {
            throw LauncherError(RemoteCopy.text(language, "Gemini 和 Muse 需要 macOS 14 或更高版本。", "Gemini and Muse require macOS 14 or later."))
        }
        try await attach(target.kind, path: target.url.path, endpoint: endpoint, failure: failure) {
            self.language = language
            return try self.prepare()
        }
    }

    private func prepare() throws -> (URL, [ApplicationKind: String]) {
        let bundle = Bundle.main.bundleURL
        guard bundle.deletingLastPathComponent().path == "/Applications" else {
            throw LauncherError(copy("请将启动器拖到「应用程序」后再打开。","Move the launcher to Applications and reopen it."))
        }
        guard !FileManager.default.fileExists(atPath: "/Applications/ProxyBridge.app"),
              NSRunningApplication.runningApplications(withBundleIdentifier:"com.interceptsuite.ProxyBridge")
                .allSatisfy({ $0.processIdentifier == child?.processIdentifier })
        else { throw LauncherError(copy("检测到独立版 ProxyBridge，未更改已有规则。","Detected a separate ProxyBridge installation. Existing rules are unchanged.")) }
        let executable = try Self.helper(bundle)
        var paths = [ApplicationKind: String]()
        for item in BridgeTarget.allCases {
            let kind: ApplicationKind = item == .gemini ? .gemini : .muse
            guard NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID).isEmpty else {
                throw LauncherError(copy("请先退出已单独运行的 " + item.name + "，再从启动器打开。",
                                         "Quit " + item.name + " first, then open it from the launcher."))
            }
            let saved = UserDefaults.standard.string(forKey: kind.key("targetPath")) ?? kind.defaultPath
            paths[kind] = (try? TargetApplication(path: saved, kind: kind))?.url.path ?? kind.defaultPath
        }
        try consent()
        return (executable, paths)
    }

    private func attach(_ kind: ApplicationKind, path: String, endpoint: ProxyEndpoint,
                        failure: @escaping (String) -> Void,
                        prepare: () throws -> (URL, [ApplicationKind: String])) async throws {
        // Only the first attach and last release yield. Serialize concurrent requests
        // without stopping a live sibling or exposing a partially installed profile.
        while changing && !closing { try await Task.sleep(nanoseconds: 50_000_000) }
        guard !closing, kind.isNative, routes[kind] == nil, endpoint.port > 0,
              let port = UInt16(exactly: endpoint.port), let service = NWEndpoint.Port(rawValue: port),
              LocalBridge.safePath(path) else { throw LauncherError(copy("请检查应用路径和代理设置。","Check the app path and proxy settings.")) }
        changing = true
        defer { changing = false }
        do {
            if routes.isEmpty {
                let (executable, paths) = try prepare()
                if child != nil { try await stopCLI() }
                closeListeners()
                var profiles = [Data]()
                for item in BridgeTarget.allCases {
                    let key: ApplicationKind = item == .gemini ? .gemini : .muse
                    let location = key == kind ? path : paths[key] ?? key.defaultPath
                    let bridge = try LocalBridge(targets: [item])
                    listeners[key] = (location, bridge)
                    profiles.append(try await bridge.profile(path: location))
                }
                try await startCLI(executable, profile: Self.combine(profiles), count: profiles.count)
            }
            guard ready, child?.isRunning == true, let listener = listeners[kind], listener.path == path else {
                throw LauncherError(copy("当前规则未覆盖此路径。请先停止两款应用再重试。",
                                         "This path is not covered. Stop both apps and try again."))
            }
            let tunnel = Tunnel(endpoint: .hostPort(host: .init(endpoint.host), port: service),
                                tlsHost: endpoint.scheme == .https ? endpoint.host : nil)
            try listener.bridge.activate(tunnel)
            routes[kind] = Route(endpoint: endpoint, bridge: listener.bridge, failure: failure)
        } catch {
            if routes.isEmpty {
                try? await stopCLI()
                if child == nil { closeListeners() }
            }
            throw error
        }
    }

    private func closeListeners() {
        listeners.values.forEach { $0.bridge.stop() }
        listeners.removeAll()
    }

    func release(_ kind: ApplicationKind) {
        guard !closing, let old = routes.removeValue(forKey: kind) else { return }
        old.bridge.deactivate()
        guard routes.isEmpty else { return }
        changing = true
        Task {
            defer { changing = false }
            do {
                try await stopCLI()
                closeListeners()
            } catch { old.failure(error.localizedDescription) }
        }
    }

    #if RENDER_PREVIEWS
    func testAttach(_ kind: ApplicationKind, path: String, endpoint: ProxyEndpoint, helper: URL) async throws {
        try await attach(kind, path: path, endpoint: endpoint, failure: { fatalError($0) }) { (helper, [:]) }
    }
    var testIdle: Bool { !changing && child == nil && listeners.isEmpty && routes.isEmpty }
    #endif

    static func combine(_ profiles: [Data]) throws -> Data {
        var configs = [[String:Any]](), rules = [[String:Any]]()
        for data in profiles {
            guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                  let proxies = obj["proxyConfigs"] as? [[String:Any]], proxies.count == 1,
                  let entries = obj["proxyRules"] as? [[String:Any]], entries.count == 2
            else { throw LauncherError("请检查代理设置") }
            configs += proxies
            rules += entries
        }
        guard !configs.isEmpty, Set(configs.compactMap { $0["id"] as? String }).count == configs.count else {
            throw LauncherError("请检查代理设置")
        }
        return try JSONSerialization.data(withJSONObject:[
            "name":"Local Route Launcher","proxyConfigs":configs,"proxyRules":rules,
            "trafficLoggingEnabled":false,"runAtStartup":false,"dnsEnabled":false])
    }

    private func stopCLI() async throws {
        ready = false
        guard let p = child else { return }
        if p.isRunning { p.terminate() }
        for _ in 0..<100 {
            if !p.isRunning { child = nil; return }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        throw LauncherError(copy("ProxyBridge 未正常停止，请检查网络扩展。","ProxyBridge did not stop. Check Network Extensions."))
    }

    private func startCLI(_ executable: URL, profile: Data, count: Int) async throws {
        let input = Pipe(), log = Pipe(), p = Process()
        p.executableURL = executable
        p.arguments = ["--cli","--profile","-","--verbose","0"]
        p.standardInput = input
        p.standardOutput = log
        p.standardError = log
        output = ""
        error = ""
        try p.run()
        child = p
        DispatchQueue.global().async {
            var pending = Data()
            while true {
                let chunk = log.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of:10) {
                    let line = String(decoding:pending[..<end],as:UTF8.self)
                    pending.removeSubrange(...end)
                    DispatchQueue.main.async {
                        guard self.child === p else { return }
                        self.output += line + "\n"
                        if line.hasPrefix("ERROR:") || line.hasPrefix("warning:") {
                            self.error = String(line.prefix(380))
                        }
                    }
                }
            }
            p.waitUntilExit()
            DispatchQueue.main.async {
                guard self.child === p, self.ready else { return }
                self.failRemaining(self.error.isEmpty ? "ProxyBridge (\(p.terminationStatus))" : self.error)
            }
        }
        try input.fileHandleForWriting.write(contentsOf:profile)
        try input.fileHandleForWriting.close()
        var stable = 0
        for _ in 0..<3300 {
            try await Task.sleep(nanoseconds:100_000_000)
            guard p.isRunning, error.isEmpty else {
                throw LauncherError(error.isEmpty ? copy("ProxyBridge 已退出，请检查系统授权。","ProxyBridge exited. Check system approval.") : error)
            }
            if output.contains("Redirecting traffic.") {
                guard output.contains(": \(count) proxies, \(count*2) rules applied") else { throw LauncherError("请检查代理设置") }
                stable += 1
                if stable >= 25 { ready = true; return }
            }
        }
        throw LauncherError(copy("等待 ProxyBridge 授权超时。","Timed out waiting for ProxyBridge approval."))
    }

    private func failRemaining(_ reason: String) {
        ready = false
        let old = routes
        routes.removeAll()
        closeListeners()
        for route in old.values {
            route.failure(copy("代理已断开，应用可能直连。","Routing stopped. The app may connect directly.") + "\n" + reason)
        }
    }

    func terminate() -> NSApplication.TerminateReply {
        guard !closing else { return .terminateLater }
        guard !changing else { return .terminateCancel }
        guard child != nil else { return .terminateNow }
        if !routes.isEmpty {
            let alert = NSAlert()
            alert.messageText = copy("请先停止代理中的应用，再退出启动器。", "Stop routed apps before quitting the launcher.")
            alert.informativeText = routes.keys.map(\.name).sorted().joined(separator: ", ")
            alert.runModal()
            return .terminateCancel
        }
        closing = true
        Task {
            do { try await stopCLI(); closeListeners(); NSApp.reply(toApplicationShouldTerminate:true) }
            catch { closing = false; failRemaining(error.localizedDescription); NSApp.reply(toApplicationShouldTerminate:false) }
        }
        return .terminateLater
    }
}
