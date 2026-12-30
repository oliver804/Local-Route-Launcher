#if PROXY_LIBRARY
import Foundation

/// The endpoint is a projection for GOST entries. Their SSH metadata lives only
/// in RemoteProxyProfile, and maintenance continues to use the original UUID.
struct ProxyItem: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    let endpoint: ProxyEndpoint
    var managed = false

    var symbol: String { managed ? "server.rack" : "desktopcomputer" }
    var transport: String { managed ? "GOST HTTPS" : endpoint.scheme.rawValue.uppercased() }

    init(id: UUID = UUID(), name: String, endpoint: ProxyEndpoint) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
    }
    init(_ profile: RemoteProxyProfile) {
        self.init(id: profile.id, name: profile.name, endpoint: profile.settings.endpoint)
        managed = true
    }
}

struct ProxyLibrary: Codable, Equatable {
    enum Selection: Codable, Equatable {
        case follow, fixed(UUID), unassigned
    }
    static let storageKey = "proxyLibrary.v1"
    var manual: [ProxyItem] = []
    var defaultID: UUID?
    var choices: [String: Selection] = [:]

    func choice(_ kind: ApplicationKind) -> Selection { choices[kind.rawValue] ?? .follow }
    func resolvedID(_ kind: ApplicationKind) -> UUID? {
        switch choice(kind) {
        case .follow: return defaultID
        case .fixed(let id): return id
        case .unassigned: return nil
        }
    }
    mutating func forget(_ id: UUID) {
        for kind in ApplicationKind.allCases where resolvedID(kind) == id {
            choices[kind.rawValue] = .unassigned
        }
        if defaultID == id { defaultID = nil }
        manual.removeAll { $0.id == id }
    }

    // Test builds have independent domains. Copy only launcher routing data once,
    // never the old domain's UI state, credentials, or automatic update settings.
    static func migrate(_ defaults: UserDefaults, previous: [[String: Any]]) {
        guard defaults.object(forKey: storageKey) == nil else { return }
        let kinds = ApplicationKind.allCases
        func profiles(_ data: Any?) -> [RemoteProxyProfile] {
            guard let bytes = data as? Data else { return [] }
            return (try? JSONDecoder().decode([RemoteProxyProfile].self, from: bytes)) ?? []
        }
        // Preserve Test 7's original IDs, including an empty library and explicit unassignments.
        for source in previous {
            guard let data = source[storageKey] as? Data,
                  (try? JSONDecoder().decode(ProxyLibrary.self, from: data)) != nil else { continue }
            if !profiles(source["remoteProxies"]).isEmpty { defaults.set(source["remoteProxies"], forKey: "remoteProxies") }
            for kind in kinds {
                let key = kind.key("targetPath")
                if let path = source[key] as? String { defaults.set(path, forKey: key) }
            }
            defaults.set(data, forKey: storageKey)
            return
        }
        func endpoint(_ dict: [String:Any], _ kind: ApplicationKind) -> ProxyEndpoint? {
            guard let h = dict[kind.key("proxyHost")] as? String,
                  let p = dict[kind.key("proxyPort")] as? String else { return nil }
            return try? ProxyEndpoint(host: h, port: p, scheme: (dict[kind.key("manualScheme")] as? String) == "https" ? .https : .http)
        }
        let source = ([defaults.dictionaryRepresentation()] + previous).first { dict in
            !profiles(dict["remoteProxies"]).isEmpty || kinds.contains { kind in
                endpoint(dict, kind) != nil || dict[kind.key("remoteProxyID")] != nil
            }
        } ?? [:]
        let servers = profiles(source["remoteProxies"])
        if !servers.isEmpty { defaults.set(source["remoteProxies"], forKey: "remoteProxies") }
        var result = ProxyLibrary()
        for kind in kinds {
            let key = kind.key("targetPath")
            if let path = source[key] as? String { defaults.set(path, forKey: key) }
            var selected: UUID?
            if let ep = endpoint(source, kind) {
                selected = servers.first { $0.settings.endpoint == ep }?.id ?? result.manual.first { $0.endpoint == ep }?.id
                if selected == nil {
                    let item = ProxyItem(name: ep.displayAddress, endpoint: ep)
                    result.manual.append(item)
                    selected = item.id
                }
            }
            if let remote = source[kind.key("remoteProxyID")] as? String {
                selected = servers.first { $0.id == UUID(uuidString: remote) }?.id
                if selected == nil { result.choices[kind.rawValue] = .unassigned }
            }
            if let selected { result.choices[kind.rawValue] = .fixed(selected) }
        }
        if let data = try? JSONEncoder().encode(result) { defaults.set(data, forKey: storageKey) }
    }
}

extension LauncherStore {
    var proxies: [ProxyItem] { library.manual + remoteProfiles.map(ProxyItem.init) }
    func item(_ id: UUID?) -> ProxyItem? { proxies.first { $0.id == id } }
    func assigned(_ kind: ApplicationKind) -> ProxyItem? { item(library.resolvedID(kind)) }
    func assignments(_ id: UUID) -> [ApplicationKind] {
        ApplicationKind.allCases.filter { library.resolvedID($0) == id }
    }
    func libraryText(_ zh: String, _ en: String) -> String { RemoteCopy.text(current.language, zh, en) }

    func applyLibrary() {
        for (kind, model) in models {
            let proxy = assigned(kind)
            model.useLibraryItem(proxy, remote: remoteProfiles.first { $0.id == proxy?.id })
        }
    }

    private func commit(_ next: ProxyLibrary) {
        guard let data = try? JSONEncoder().encode(next) else { return }
        libraryDefaults.set(data, forKey: ProxyLibrary.storageKey)
        library = next
        applyLibrary()
    }
    func select(_ choice: ProxyLibrary.Selection, for kind: ApplicationKind) {
        guard models[kind]?.busy == false else { return }
        if case .fixed(let id) = choice, item(id) == nil { return }
        var next = library
        next.choices[kind.rawValue] = choice
        commit(next)
    }
    func assign(_ id: UUID, to apps: Set<ApplicationKind>, replacing: Bool = true) {
        guard !busy, item(id) != nil else { return }
        var next = library
        for kind in ApplicationKind.allCases {
            if apps.contains(kind) { next.choices[kind.rawValue] = .fixed(id) }
            else if replacing && library.choice(kind) == .fixed(id) { next.choices[kind.rawValue] = .unassigned }
        }
        commit(next)
    }
    func makeDefault(_ id: UUID) {
        guard !busy, item(id) != nil else { return }
        var next = library
        next.defaultID = id
        commit(next)
    }
    func saveManual(id: UUID?, name: String, endpoint: ProxyEndpoint, makeDefault: Bool) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy else { throw LauncherError(libraryText("请等待当前操作完成。", "Wait for the current operation.")) }
        guard !name.isEmpty, name.count <= 50, !name.contains(where: { $0.isNewline }) else {
            throw LauncherError(libraryText("请输入 1 至 50 个字符的代理名称。", "Enter a proxy name of 1–50 characters."))
        }
        guard !proxies.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw LauncherError(libraryText("代理名称已存在，请换一个名称。", "This name is already in use."))
        }
        guard !proxies.contains(where: { $0.id != id && $0.endpoint == endpoint }) else {
            throw LauncherError(libraryText("该代理地址已存在，请直接选用。", "This proxy already exists. Select it from the list."))
        }
        var next = library
        let entry = ProxyItem(id: id ?? UUID(), name: name, endpoint: endpoint)
        if let id {
            guard let i = next.manual.firstIndex(where: { $0.id == id }) else { throw LauncherError(current.text("请检查代理设置")) }
            if next.manual[i].endpoint != endpoint { proxyResults[id] = nil }
            next.manual[i] = entry
        } else { next.manual.append(entry) }
        if makeDefault { next.defaultID = entry.id }
        commit(next)
    }
    func forgetProxy(_ id: UUID) {
        var next = library
        next.forget(id)
        proxyResults[id] = nil
        commit(next)
    }
    func checkProxy(_ proxy: ProxyItem) async {
        guard !checkingProxies.contains(proxy.id), item(proxy.id)?.endpoint == proxy.endpoint else { return }
        checkingProxies.insert(proxy.id)
        defer { checkingProxies.remove(proxy.id) }
        let language = current.language
        let result = await Task.detached { ProxyProbe.check(proxy.endpoint, language:language) }.value
        guard item(proxy.id)?.endpoint == proxy.endpoint else { return }
        proxyResults[proxy.id] = result
    }
    func checkAllProxies() async {
        let entries = proxies
        guard !checkingAllProxies else { return }
        checkingAllProxies = true
        defer { checkingAllProxies = false }
        for entry in entries {
            if Task.isCancelled { break }
            await checkProxy(entry)
        }
    }
}
#endif
