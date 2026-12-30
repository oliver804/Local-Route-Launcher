import AppKit
import SwiftUI

// Isolated defaults. Never read the user's old domains or start clients, SSH, or extensions.
@main enum LibraryCheck {
    static func server(_ name: String, _ host: String) throws -> RemoteProxyProfile {
        let ssh = try RemoteSSHAddress(host: host, port: "22", user: "ubuntu")
        let settings = try RemoteProxySettings(host: host, port: "443", allow: "203.0.113.24/32",
                                               socksPort: nil, useIPCertificate: false, sshPort: 22)
        let prefix: [UInt8] = [0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32]
        let key = try RemoteHostKey(Data(prefix + Array(repeating: 1, count: 32)).base64EncodedString())
        return RemoteProxyProfile(id: UUID(), name: name, ssh: ssh, key: key, settings: settings, version: "3.3.3")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--switch") {
            try await hotSwitch(helper: URL(fileURLWithPath: CommandLine.arguments.last!))
            return
        }
        let suite = "local.route.library-check." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("zh-Hans", forKey: "interfaceLanguage")
        let us = try server("美国 VPS", "us.example.com")
        let jp = try server("日本 VPS", "jp.example.com")
        let local = try ProxyEndpoint(host: "127.0.0.1", port: "7890")
        let other = try ProxyEndpoint(host: "127.0.0.1", port: "7897")
        let reopen = { @MainActor in LauncherStore(defaults: prefs, monitor: false, previewVersion: "1.6.0") }
        let db = reopen()
        precondition(db.proxies.isEmpty && db.models.values.allSatisfy { !$0.canStartWithProxy })
        try db.saveManual(id: nil, name: "本地 Clash", endpoint: local, makeDefault: true)
        let id = db.proxies[0].id
        precondition(db.assignments(id).count == 5)
        precondition((try? db.saveManual(id: nil, name: "Duplicate", endpoint: local, makeDefault: false)) == nil)
        precondition((try? db.saveManual(id: nil, name: "本地 clash", endpoint: other, makeDefault: false)) == nil)
        db.putRemote(us)
        db.putRemote(jp)
        db.assign(us.id, to: [.chatgpt])
        db.assign(jp.id, to: [.antigravity, .antigravityIDE])
        db.select(.fixed(id), for: .muse)
        if CommandLine.arguments.contains("--render") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            db.models[.chatgpt]?.running = true
            db.proxyResults[id] = ProxyProbe(usable: true, description: "test")
            db.proxyResults[us.id] = ProxyProbe(usable: true, description: "test")
            for dark in [false,true] {
                db.showingRemote = true
                try render(LauncherWindow(store: db, liveChecks: false), "library",dark)
                try render(LauncherWindow(store: db, remoteDialog: .editProxy(id), liveChecks: false), "editor",dark)
                try render(LauncherWindow(store: db, remoteDialog: .assignProxy(us.id), liveChecks: false), "assign",dark)
                try render(LauncherWindow(store: db, remoteDialog: .deleteProxy(id), liveChecks: false), "delete",dark)
                db.showingRemote = false
                db.selected = .gemini
                try render(LauncherWindow(store: db, liveChecks: false), "gemini",dark)
                try render(ProxyChoices(store: db, kind: .gemini, close: {}), "choices",dark, false)
                db.selected = .chatgpt
                try render(LauncherWindow(store: db, liveChecks: false), "chatgpt",dark)
            }
            db.models[.chatgpt]?.running = false
        }
        precondition(db.assignments(id) == [.gemini,.muse])
        try db.saveManual(id: id, name: "Edited", endpoint: other, makeDefault: false)
        let updated = reopen()
        precondition(updated.models[.gemini]?.endpointLabel == other.displayAddress)
        precondition(updated.models[.muse]?.endpointLabel == other.displayAddress)
        precondition(updated.models[.chatgpt]?.endpointLabel == us.settings.endpoint.url)
        updated.makeDefault(us.id)
        precondition(updated.models[.gemini]?.remoteSelection == us.id)
        precondition(updated.models[.muse]?.endpointLabel == other.displayAddress)
        precondition(updated.remoteUsers(us) == [.chatgpt, .gemini])
        let test7 = prefs.persistentDomain(forName: suite)!
        updated.assign(us.id, to: [.muse])
        precondition(updated.assigned(.chatgpt) == nil && updated.library.choice(.gemini) == .follow)
        updated.removeRemote(us)
        let removed = reopen()
        precondition(removed.library.defaultID == nil)
        removed.makeDefault(id)
        precondition(removed.assignments(id).isEmpty && removed.models[.muse]?.canStartWithProxy == false)
        removed.select(.follow, for: .muse)
        precondition(removed.models[.muse]?.canStartWithProxy == true)
        removed.forgetProxy(id)
        precondition(reopen().assigned(.muse) == nil)
        print("PASS: defaults, independent pins, edits, assignment, deduplication, GOST removal and restart")
        prefs.removePersistentDomain(forName: suite)
        let old: [String: Any] = [
            "gemini.proxyHost": "LOCALHOST", "gemini.proxyPort":"7890",
            "muse.proxyHost": "localhost", "muse.proxyPort":"07890",
            "muse.targetPath": "/Applications/Other Muse.app",
            "antigravity.proxyHost": "localhost", "antigravity.proxyPort":"7890", "antigravity.manualScheme":"https",
            "antigravityIDE.remoteProxyID": UUID().uuidString,
            "remoteProxyID": us.id.uuidString, "remoteProxies": try JSONEncoder().encode([us]),
            "unrelated": "ignored"
        ]
        ProxyLibrary.migrate(prefs, previous: [test7,old])
        let imported = reopen()
        precondition(imported.library.choice(.gemini) == .follow && imported.assigned(.gemini)?.id == us.id)
        precondition(imported.library.choice(.muse) == .fixed(id) && imported.assigned(.muse)?.endpoint == other)
        precondition(imported.proxies.count == 3 && prefs.object(forKey: "interfaceLanguage") == nil)
        prefs.removePersistentDomain(forName: suite)
        ProxyLibrary.migrate(prefs, previous: [[ProxyLibrary.storageKey: try JSONEncoder().encode(ProxyLibrary())],old])
        precondition(reopen().proxies.isEmpty)
        prefs.removePersistentDomain(forName: suite)
        print("PASS: Previous library import preserves manual and GOST selections and respects an empty library")
        ProxyLibrary.migrate(prefs, previous:[[:],old])
        let migrated = reopen()
        precondition(migrated.proxies.count == 3)
        precondition(migrated.assigned(.gemini)?.id == migrated.assigned(.muse)?.id)
        precondition(migrated.assigned(.chatgpt)?.id == us.id)
        precondition(migrated.assigned(.antigravity)?.endpoint.scheme == .https)
        precondition(migrated.models[.muse]?.appPath == "/Applications/Other Muse.app")
        precondition(prefs.object(forKey:"unrelated") == nil)
        migrated.makeDefault(us.id)
        precondition(migrated.assigned(.antigravityIDE) == nil)
        migrated.forgetProxy(migrated.assigned(.gemini)!.id)
        ProxyLibrary.migrate(prefs, previous: [old])
        precondition(reopen().proxies.count == 2)
        print("PASS: one-time migration preserves app paths, normalizes duplicates and never falls back on missing IDs")
    }

    // Drive the actual lifecycle against a stub CLI and local CONNECT servers.
    @MainActor static func hotSwitch(helper: URL) async throws {
        let routes = EmbeddedRoutes()
        while let line = await Task.detached(operation: { readLine() }).value {
            let fields = line.split(separator: " ").map(String.init)
            let kind = ApplicationKind(rawValue: fields[0])!
            if fields[1] == "stop" {
                routes.release(kind)
            } else if fields[1] == "finish" {
                routes.release(kind)
                for _ in 0..<120 where !routes.testIdle { try await Task.sleep(nanoseconds: 100_000_000) }
                precondition(routes.testIdle)
            } else {
                let endpoint = try ProxyEndpoint(host: "127.0.0.1", port: fields[1],
                                                 scheme: fields.last == "tls" ? .https : .http)
                if fields.last == "moved" {
                    do {
                        try await routes.testAttach(kind, path: "/Applications/Moved.app", endpoint: endpoint, helper: helper)
                        fatalError("uncovered app path accepted")
                    } catch { precondition(routes.active(kind, endpoint: endpoint) == nil) }
                } else {
                    try await routes.testAttach(kind, path: kind.defaultPath, endpoint: endpoint, helper: helper)
                    precondition(routes.active(kind, endpoint: endpoint) != nil)
                }
            }
            FileHandle.standardOutput.write(Data("ok\n".utf8))
        }
        for kind in [ApplicationKind.gemini, .muse] { routes.release(kind) }
        while !routes.testIdle { try await Task.sleep(nanoseconds: 50_000_000) }
    }

    @MainActor static func render<V: View>(_ view: V, _ name: String, _ dark: Bool, _ full: Bool = true) throws {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: full ? 1070 : nil, height: full ? 735 : nil)
            .environment(\.colorScheme, dark ? .dark : .light))
        let size = host.fittingSize
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSApp.appearance
        win.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let suffix = dark ? "-dark.png" : "-light.png"
        try bitmap.representation(using: .png, properties: [:])!.write(to:URL(fileURLWithPath:"build/routing/" + name + suffix))
    }
}
