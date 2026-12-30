#if PROXY_LIBRARY
import SwiftUI

private typealias C = Palette

private struct DefaultBadge: View {
    var title: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "star.fill").font(.system(size: 10))
            Text(title).font(.system(size: 11, weight: .medium))
        }.foregroundStyle(C.accent).padding(.horizontal, 8).frame(height: 21).background(C.selected, in: Capsule())
    }
}

struct ProxyLibraryView: View {
    @ObservedObject var store: LauncherStore
    let open: (RemoteDialogRoute) -> Void
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 9) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(copy("代理管理", "Proxy manager")).font(.system(size: 27, weight: .bold))
                            Text(copy("添加一次，供多个应用使用。", "Share a saved proxy across apps."))
                                .font(.system(size: 12)).foregroundStyle(C.muted)
                        }
                        Spacer()
                        RemoteButton(copy("部署 GOST", "Deploy GOST"), icon: "server.rack") {
                            store.remoteNotice = nil
                            open(.wizard)
                        }
                        RemoteButton(copy("添加代理", "Add proxy"), icon: "plus", kind: .primary) { open(.editProxy(nil)) }
                    }.frame(minHeight: 55)
                    if let notice = store.remoteNotice { RemoteNotice(text: notice, tone: .good) }
                    if store.proxies.isEmpty {
                        VStack(spacing: 10) {
                            RemoteGlyph(name: "server.rack", size: 28).foregroundStyle(C.accent)
                            Text(copy("添加第一个代理", "Add your first proxy")).font(.system(size: 16, weight: .bold))
                            Text(copy("填写 HTTP 或 HTTPS 地址，或在自己的服务器上部署 GOST。",
                                      "Enter an HTTP or HTTPS address, or deploy GOST on your server."))
                                .font(.system(size: 13)).foregroundStyle(C.muted)
                            RemoteButton(copy("添加代理", "Add proxy"), icon: "plus", kind: .primary) { open(.editProxy(nil)) }
                        }.frame(maxWidth: .infinity, minHeight: 230).modifier(Surface())
                    } else {
                        HStack(spacing: 7) {
                            Text(copy("全部代理", "All proxies")).font(.system(size: 13, weight: .semibold))
                            Text(String(store.proxies.count)).font(.system(size: 12)).foregroundStyle(C.faint)
                            Spacer()
                            RemoteButton(store.checkingAllProxies ? copy("检测中…", "Checking…") : copy("全部检测", "Check all"),
                                         icon: "arrow.clockwise", kind: .link) {
                                Task { await store.checkAllProxies() }
                            }.disabled(store.checkingAllProxies || !store.checkingProxies.isEmpty)
                        }.frame(minHeight: 23).padding(.top, 2)
                        ForEach(store.proxies) { item in
                            ProxyCard(store: store, item: item, open: open)
                        }
                        Label(copy("更改默认代理后，选择「跟随默认代理」的应用会在下次启动时切换。",
                                   "Apps following the default switch the next time they start."), systemImage: "info.circle")
                            .font(.system(size: 11)).foregroundStyle(C.faint).padding(.leading, 2)
                    }
                }.padding(.horizontal, 23).padding(.top, 23).padding(.bottom, 14)
            }
            LauncherFooter(model: store.current)
        }.frame(minWidth: 660, maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(C.ink).background(C.canvas)
    }
}

private struct ProxyCard: View {
    @ObservedObject var store: LauncherStore
    let item: ProxyItem
    let open: (RemoteDialogRoute) -> Void
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }
    private var isDefault: Bool { store.library.defaultID == item.id }
    private var checking: Bool { store.checkingProxies.contains(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                RemoteGlyph(name: item.symbol, size: 21).foregroundStyle(C.accent)
                    .frame(width: 42, height: 42).background(C.tile, in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 9) {
                        Text(item.name).font(.system(size: 17, weight: .bold)).lineLimit(1).help(item.name)
                        if isDefault { DefaultBadge(title: copy("默认", "Default")).fixedSize() }
                    }
                    HStack(spacing: 9) {
                        Text(item.transport).font(.system(size: 12, weight: .medium))
                        Rectangle().fill(C.border).frame(width: 1, height: 12)
                        Text(item.endpoint.authority).font(.system(size: 12, weight: .medium, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle).help(item.endpoint.url)
                    }.foregroundStyle(C.muted).ifNetworkDirection(true)
                }
                Spacer()
                status.fixedSize()
                Menu {
                    Button(copy("设为默认代理", "Set as default")) { store.makeDefault(item.id) }
                        .disabled(isDefault || store.busy)
                    if item.managed {
                        Button(copy("检查服务", "Check service")) { open(.health(item.id)) }
                        Button(copy("管理服务", "Manage service")) { open(.manage(item.id)) }
                    } else {
                        Button(copy("编辑代理", "Edit proxy")) { open(.editProxy(item.id)) }
                        Divider()
                        Button(copy("删除代理", "Delete proxy"), role: .destructive) { open(.deleteProxy(item.id)) }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(C.muted).frame(width: 26, height: 26).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(copy("更多操作", "More actions") + " " + item.name)
            }
            Rectangle().fill(C.border).frame(height: 1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { badges.fixedSize(); Spacer(); actions.fixedSize() }
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: true) { badges }
                    HStack { Spacer(); actions }
                }
            }
        }.padding(2).modifier(Surface())
    }

    @ViewBuilder private var status: some View {
        if checking {
            RemoteChip(title: copy("检测中…", "Checking…"))
        } else if let probe = store.proxyResults[item.id] {
            RemoteChip(title: probe.usable ? copy("可用", "Reachable") : copy("不可用", "Unreachable"),
                       tone: probe.usable ? .good : .warn).help(probe.description)
        } else if let check = store.remoteChecks[item.id] {
            if check.uncertain { RemoteChip(title: copy("待确认", "Unconfirmed"), tone: .warn) }
            else if check.stopped { RemoteChip(title: copy("已停止", "Stopped")) }
            else { RemoteChip(title: check.health.forwarding ? copy("可用", "Reachable") : copy("不可用", "Unreachable"),
                              tone: check.health.forwarding ? .good : .warn) }
        } else { RemoteChip(title: copy("未检测", "Unchecked")) }
    }

    private var badges: some View {
        let apps = store.assignments(item.id)
        return HStack(spacing: 8) {
            Text(apps.isEmpty ? copy("尚未分配", "Unassigned") : copy("已分配", "Assigned"))
                .font(.system(size: 11)).foregroundStyle(C.faint).padding(.trailing, 3)
            ForEach(apps) { app in
                HStack(spacing: 6) {
                    RemoteGlyph(name: app.symbol, size: 13).foregroundStyle(C.muted)
                    Text(app.name).font(.system(size: 12, weight: .medium))
                }.padding(.horizontal, 8).frame(height: 25).background(C.field, in: RoundedRectangle(cornerRadius: 6))
                    .help(store.library.choice(app) == .follow ? copy("跟随默认代理", "Follow default") : copy("固定代理", "Fixed proxy"))
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            RemoteButton(copy("检测", "Check"), icon: "arrow.clockwise", kind: .link) {
                Task { await store.checkProxy(item) }
            }.disabled(checking || store.checkingAllProxies)
            RemoteButton(item.managed ? copy("管理服务", "Manage service") : copy("编辑代理", "Edit proxy")) {
                open(item.managed ? .manage(item.id) : .editProxy(item.id))
            }
            RemoteButton(copy("分配应用", "Assign apps")) { open(.assignProxy(item.id)) }
        }
    }
}

struct LibraryPicker: View {
    @ObservedObject var store: LauncherStore
    @ObservedObject var model: LauncherModel
    @RemoteViewState private var expanded = false
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }
    private var follow: Bool { store.library.choice(model.kind) == .follow }
    private var assigned: ProxyItem? { store.assigned(model.kind) }
    private var hint: String {
        if store.proxies.isEmpty { return copy("请先添加代理", "Add a proxy first") }
        if model.running { return model.text("更改后需重新启动 ChatGPT") }
        return copy("选择后自动保存", "Saved automatically")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RemoteGlyph(name: "slider.horizontal.3").foregroundStyle(C.accent)
                Text(model.text("代理设置")).font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { store.showingRemote = true } label: {
                    HStack(spacing: 5) {
                        Text(copy("管理代理", "Manage proxies"))
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(C.link)
                }.buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                Button {
                    if store.proxies.isEmpty { store.showingRemote = true }
                    else { expanded = true }
                } label: {
                    HStack(spacing: 9) {
                        if let assigned {
                            if follow {
                                Image(systemName: "star.fill").font(.system(size: 13)).foregroundStyle(C.accent)
                                Text(copy("跟随默认代理", "Follow default")).fixedSize()
                                Text("·").foregroundStyle(C.faint)
                            } else { RemoteGlyph(name: assigned.symbol, size: 15).foregroundStyle(C.accent) }
                            Text(assigned.name).lineLimit(1).truncationMode(.middle).foregroundStyle(follow ? C.muted : C.ink)
                        } else {
                            Text(store.proxies.isEmpty ? copy("添加代理", "Add proxy") : copy("选择代理", "Choose proxy"))
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(C.muted)
                    }.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 12).frame(width: 355, height: 37)
                        .background(C.field, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(expanded ? C.accent : C.border))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).popover(isPresented: $expanded, arrowEdge: .bottom) {
                    ProxyChoices(store: store, kind: model.kind) { expanded = false }
                }
                Text(hint).font(.system(size: 11)).foregroundStyle(model.proxyChangeNeedsRestart ? C.amber : C.faint)
                Spacer(minLength: 0)
            }
            HStack(spacing: 7) {
                RemoteGlyph(name: "macwindow", size: 13)
                Text(model.appPath).font(.system(size: 11, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).ifNetworkDirection(true).help(model.appPath)
                Spacer()
                RemoteButton(model.text("选择应用"), kind: .link, action: model.chooseApplication)
                    .disabled(model.kind.isNative && model.running)
            }.foregroundStyle(C.faint)
        }.modifier(Surface()).disabled(model.busy)
    }
}

struct ProxyChoices: View {
    @ObservedObject var store: LauncherStore
    let kind: ApplicationKind
    let close: () -> Void
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            option(.follow, item: store.item(store.library.defaultID))
                .disabled(store.library.defaultID == nil)
            Text(copy("固定代理", "Fixed proxy")).font(.system(size: 11, weight: .medium))
                .foregroundStyle(C.faint).padding(.leading, 11).padding(.top, 5)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(store.proxies) { item in option(.fixed(item.id), item: item) }
                }
            }.frame(height: min(252, CGFloat(store.proxies.count) * 35))
        }.padding(7).frame(width: 370).foregroundStyle(C.ink).background(C.surface)
    }

    private func option(_ choice: ProxyLibrary.Selection, item: ProxyItem?) -> some View {
        let selected = choice == store.library.choice(kind) && item != nil
        let follow = choice == .follow
        return Button {
            store.select(choice, for: kind)
            close()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).opacity(selected ? 1 : 0).frame(width: 14)
                RemoteGlyph(name: follow ? "star.fill" : item?.symbol ?? "server.rack", size: 14)
                Text(follow ? copy("跟随默认代理", "Follow default") : item?.name ?? "")
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 2)
                Text(follow ? item?.name ?? copy("尚未设置", "Not set") : item?.endpoint.authority ?? "")
                    .font(.system(size: 11, design: follow ? .default : .monospaced))
                    .lineLimit(1).truncationMode(.middle).ifNetworkDirection(!follow)
                    .foregroundStyle(selected ? C.accent : C.faint)
            }.padding(.horizontal, 10).frame(height: 34).foregroundStyle(selected ? C.accent : C.ink)
                .background(selected ? C.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .help(item?.endpoint.url ?? "")
    }
}

private struct LibraryDialog<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title).font(.system(size: 20, weight: .bold))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(C.muted).frame(width: 25, height: 25).background(C.field, in: Circle())
                }.buttonStyle(.plain).accessibilityLabel(Text("Close"))
            }
            content()
        }.padding(23).frame(width: 490).fixedSize(horizontal: false, vertical: true)
            .background { RoundedRectangle(cornerRadius: 18).fill(C.surface).shadow(color: C.shadow, radius: 20, y: 12) }
            .onExitCommand { close() }
    }
}

struct ProxyEditor: View {
    @ObservedObject var store: LauncherStore
    let editing: ProxyItem?
    let close: () -> Void
    @RemoteViewState private var name: String
    @RemoteViewState private var scheme: ProxyScheme
    @RemoteViewState private var host: String
    @RemoteViewState private var port: String
    @RemoteViewState private var makeDefault: Bool
    @RemoteViewState private var result: ProxyProbe?
    @RemoteViewState private var error: String?
    @RemoteViewState private var checking = false
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }

    init(store: LauncherStore, editing: ProxyItem?, close: @escaping () -> Void) {
        self.store = store
        self.editing = editing
        self.close = close
        _name = RemoteViewState(initialValue: editing?.name ?? "")
        _host = RemoteViewState(initialValue: editing?.endpoint.host ?? "")
        _port = RemoteViewState(initialValue: editing.map { String($0.endpoint.port) } ?? "")
        _scheme = RemoteViewState(initialValue: editing?.endpoint.scheme ?? .http)
        _makeDefault = RemoteViewState(initialValue: editing == nil ? store.proxies.isEmpty : editing?.id == store.library.defaultID)
    }

    var body: some View {
        LibraryDialog(title: editing == nil ? copy("添加代理", "Add proxy") : copy("编辑代理", "Edit proxy"), close: close) {
            RemoteTextField(label: copy("代理名称", "Proxy name"), value: $name)
            HStack(spacing: 10) {
                RemoteSelectField(label: copy("协议", "Protocol"), selection: $scheme,
                                  choices: [(.http,"HTTP"), (.https,"HTTPS")]).frame(width: 105)
                RemoteTextField(label: store.current.text("代理地址"), value: $host, mono: true)
                RemoteTextField(label: store.current.text("端口"), value: $port, mono: true).frame(width: 88)
            }.disabled(checking)
            Toggle(copy("设为默认代理", "Set as default"), isOn: $makeDefault)
                .toggleStyle(.checkbox).font(.system(size: 13, weight: .medium))
                .disabled(editing != nil && store.library.defaultID == editing?.id)
            if let editing, !store.assignments(editing.id).isEmpty {
                Text(copy("更改将在已分配应用下次启动时生效。", "Changes apply when assigned apps restart."))
                    .font(.system(size: 11)).foregroundStyle(C.faint)
            }
            if let error {
                RemoteNotice(text: error, tone: .bad)
            } else if let result {
                RemoteNotice(text: String(result.description.prefix(150)), tone: result.usable ? .good : .warn)
            }
            Divider()
            HStack {
                RemoteButton(checking ? copy("检测中…", "Checking…") : copy("检测连接", "Test connection"),
                             icon: "arrow.clockwise", kind: .link) { submit(checkOnly: true) }.disabled(checking)
                Spacer()
                RemoteButton(store.current.text("取消"), action: close)
                RemoteButton(copy("保存代理", "Save proxy"), kind: .primary) { submit(checkOnly: false) }
                    .disabled(store.busy || checking).keyboardShortcut(.defaultAction)
            }
        }
        .onChange(of: host) { _ in clearResult() }
        .onChange(of: port) { _ in clearResult() }
        .onChange(of: scheme) { _ in clearResult() }
        .onChange(of: name) { _ in error = nil }
    }
    private func clearResult() { error = nil; result = nil }
    private func submit(checkOnly: Bool) {
        self.error = nil
        do {
            let endpoint = try ProxyEndpoint(host: host, port: port, scheme: scheme)
            if checkOnly {
                checking = true
                let language = store.current.language
                Task {
                    let reply = await Task.detached { ProxyProbe.check(endpoint, language: language) }.value
                    result = reply
                    checking = false
                }
            } else {
                try store.saveManual(id: editing?.id, name: name, endpoint: endpoint, makeDefault: makeDefault)
                if let result, let id = store.proxies.first(where: { $0.endpoint == endpoint })?.id {
                    store.proxyResults[id] = result
                }
                close()
            }
        } catch { self.error = L10n.error(error, language: store.current.language) }
    }
}

struct ProxyAssignment: View {
    @ObservedObject var store: LauncherStore
    let id: UUID
    let close: () -> Void
    @RemoteViewState private var chosen: Set<ApplicationKind>
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }

    init(store: LauncherStore, id: UUID, close: @escaping () -> Void) {
        self.store = store
        self.id = id
        self.close = close
        _chosen = RemoteViewState(initialValue: Set(ApplicationKind.allCases.filter { store.library.choice($0) == .fixed(id) }))
    }

    var body: some View {
        LibraryDialog(title: copy("分配应用", "Assign apps"), close: close) {
            if let item = store.item(id) {
                HStack(spacing: 10) {
                    RemoteGlyph(name: item.symbol, size: 17).foregroundStyle(C.accent)
                    Text(item.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(item.endpoint.authority).font(.system(size: 12, design: .monospaced)).foregroundStyle(C.muted)
                        .lineLimit(1).truncationMode(.middle).ifNetworkDirection(true)
                }.padding(.horizontal, 13).frame(height: 42).background(C.tile, in: RoundedRectangle(cornerRadius: 10))
                Text(copy("勾选后固定使用此代理，下次启动时生效。取消已有勾选会解除固定并清空选择。",
                          "Checked apps use this proxy on next launch. Unchecking a previously pinned app clears its selection."))
                    .font(.system(size: 12)).foregroundStyle(C.muted).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(ApplicationKind.allCases) { app in
                        row(app, item: item)
                        if app != ApplicationKind.allCases.last { Divider() }
                    }
                }.overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(C.border).allowsHitTesting(false))
                HStack {
                    Text(copy("已选 \(chosen.count) 个应用", "Selected apps · \(chosen.count)"))
                        .font(.system(size: 12)).foregroundStyle(C.muted)
                    Spacer()
                    RemoteButton(store.current.text("取消"), action: close)
                    RemoteButton(copy("保存分配", "Save assignments"), kind: .primary) {
                        store.assign(id, to: chosen)
                        close()
                    }.disabled(store.busy).keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func row(_ app: ApplicationKind, item: ProxyItem) -> some View {
        let selected = chosen.contains(app)
        let previous = store.library.choice(app)
        let current = store.assigned(app)
        let currentName = current.map { previous == .follow ? copy("跟随默认代理", "Follow default") : $0.name }
            ?? copy("未选择", "Not selected")
        return HStack(spacing: 9) {
            Toggle(isOn: Binding(get: { chosen.contains(app) }, set: { enabled in
                if enabled { chosen.insert(app) } else { chosen.remove(app) }
            })) {
                HStack(spacing: 8) {
                    RemoteGlyph(name: app.symbol, size: 16).foregroundStyle(selected ? C.accent : C.muted)
                    Text(app.name).font(.system(size: 13, weight: .medium))
                }
            }.toggleStyle(.checkbox).fixedSize()
            Spacer(minLength: 4)
            Text(currentName).foregroundStyle(C.faint).lineLimit(1)
            if selected != (previous == .fixed(id)) {
                RemoteGlyph(name: "arrowRight", size: 14).foregroundStyle(C.faint)
                Text(selected ? item.name : copy("未选择", "Not selected")).foregroundStyle(C.accent).lineLimit(1)
            }
        }.font(.system(size: 12)).frame(height: 44).padding(.horizontal, 10)
    }
}

struct ProxyRemoval: View {
    @ObservedObject var store: LauncherStore
    let id: UUID
    let close: () -> Void
    private func copy(_ zh: String, _ en: String) -> String { store.libraryText(zh, en) }
    var body: some View {
        LibraryDialog(title: copy("删除代理", "Delete proxy"), close: close) {
            if let item = store.item(id), !item.managed {
                Text(item.name + " · " + item.endpoint.url).textSelection(.enabled)
                let apps = store.assignments(id).map(\.name).joined(separator: ", ")
                if !apps.isEmpty {
                    Text(apps).fontWeight(.semibold)
                    Text(copy("这些应用的代理选择会被清空。正在运行的连接保持不变，下次启动前需要重新选择代理。",
                              "These apps will need another selection before the next launch. Running connections are unchanged."))
                }
                if store.library.defaultID == id {
                    Text(copy("默认代理也会被清除。", "This also clears the default proxy.")).foregroundStyle(C.amber)
                }
                HStack {
                    Spacer()
                    RemoteButton(store.current.text("取消"), action: close)
                    RemoteButton(copy("删除代理", "Delete proxy"), kind: .destructive) { store.forgetProxy(id); close() }
                        .disabled(store.busy)
                }
            }
        }
    }
}
#endif
