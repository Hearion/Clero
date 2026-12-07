import AppKit
import ServiceManagement
import SwiftUI

enum StartupSort: String, CaseIterable, Identifiable {
    case nameAsc = "名称：A 到 Z"
    case nameDesc = "名称：Z 到 A"
    case sizeDesc = "大小：从最大到最小"
    case sizeAsc = "大小：从最小到最大"
    case state = "状态"
    case kind = "种类"

    var id: Self { self }

    func sorted(_ items: [StartupRecord]) -> [StartupRecord] {
        items.sorted { lhs, rhs in
            switch self {
            case .sizeAsc where lhs.size != rhs.size: return lhs.size < rhs.size
            case .sizeDesc where lhs.size != rhs.size: return lhs.size > rhs.size
            case .state where stateRank(lhs) != stateRank(rhs): return stateRank(lhs) < stateRank(rhs)
            default: break
            }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            if comparison == .orderedSame { return lhs.id < rhs.id }
            return comparison == (self == .nameDesc ? .orderedDescending : .orderedAscending)
        }
    }

    private func stateRank(_ item: StartupRecord) -> Int {
        switch item.enabled {
        case .some(true): return 0
        case .some(false): return 1
        case nil: return 2
        }
    }
}

struct StartupRequest: Identifiable {
    enum Change {
        case toggle(Bool)
        case remove
    }

    let id = UUID()
    let item: StartupRecord
    let change: Change

    var title: String {
        switch change {
        case .toggle(true): return "启用启动项"
        case .toggle(false): return "停用启动项"
        case .remove: return "移除启动项"
        }
    }

    var button: String {
        switch change {
        case .toggle(true): return "启用"
        case .toggle(false): return "停用"
        case .remove: return "移除"
        }
    }

    var message: String {
        switch (change, item.action) {
        case (.toggle(true), .agent):
            return "\(item.name) 将加入当前用户的启动服务。当前会话也可能运行此项目。"
        case (.toggle(false), .agent):
            return "将停用 \(item.name)，并停止已加载的实例。"
        case (.toggle(let enabled), .daemon):
            let effect = enabled ? "服务可能立即运行。" : "正在运行的服务也会停止。"
            return "将为此 Mac 上的所有用户\(enabled ? "启用" : "停用") \(item.name)。\(effect) macOS 会要求管理员授权。"
        case (.toggle(true), .assistant):
            return "将注册 Clero 的后台助手。macOS 可能要求你在登录项设置中批准。"
        case (.toggle(false), .assistant):
            return "将取消 Clero 后台助手的注册。"
        case (.toggle(true), .login):
            return "\(item.name) 将在下次登录时打开。"
        case (.toggle(false), .login):
            return "将停用 \(item.name) 的登录注册。可在这里重新启用。"
        case (.remove, .agent):
            return "将停止 \(item.name) 并把启动项文件移到废纸篓。可从移除历史恢复文件。"
        case (.remove, .login):
            return "将从当前用户的登录列表移除 \(item.name) 的注册。"
        default:
            return item.name
        }
    }
}

struct StartupPane: View {
    @EnvironmentObject var store: AppStore
    @State private var category: StartupKind?
    @State private var selectedID: StartupRecord.ID?
    @State private var sort: StartupSort = .state
    @State private var openedLoginSettings = false

    private var items: [StartupRecord] {
        let query = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return sort.sorted(store.startup.filter { item in
            (category == nil || item.kind == category) &&
            (query.isEmpty || [item.name, item.identifier, item.owner ?? "", item.path?.path ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) })
        })
    }

    private var working: Bool { store.scanning || store.startupWorking }

    var body: some View {
        // Filtered and sorted once per drawing; the list, count, groups and selection all read it.
        let items = self.items
        VStack(spacing: 0) {
            WorkspaceSplit {
                VStack(spacing: 0) {
                    PaneBar(title: "启动项", count: items.count.formatted()) {
                        Menu {
                            Picker("类别", selection: $category) {
                                Text("全部类别").tag(nil as StartupKind?)
                                ForEach(StartupKind.allCases) { kind in
                                    let count = store.startup.count { $0.kind == kind }
                                    Text("\(kind.rawValue)（\(count)）").tag(Optional(kind))
                                }
                            }
                        } label: { Image(systemName: "line.3.horizontal.decrease") }
                        .accessibilityLabel("启动项类别").help(category?.rawValue ?? "全部类别")
                        Menu {
                            Picker("排序", selection: $sort) {
                                ForEach(StartupSort.allCases) { option in Text(option.rawValue).tag(option) }
                            }
                        } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel("启动项排序").help(sort.rawValue)
                    }
                    .menuStyle(.borderlessButton).controlSize(.small)
                    WorkspaceRule()
                    if items.isEmpty {
                        EmptyState(symbol: "power", title: working ? "正在读取启动项…" : "没有匹配的启动项")
                    } else {
                        InventoryScroll(selection: selectedID) {
                            List(selection: $selectedID) {
                                if sort == .kind, category == nil {
                                    ForEach(StartupKind.allCases) { kind in
                                        let group = items.filter { $0.kind == kind }
                                        if !group.isEmpty {
                                            Section(kind.rawValue) { ForEach(group) { row($0) } }
                                        }
                                    }
                                } else {
                                    ForEach(items) { row($0) }
                                }
                            }
                            .listStyle(.inset).scrollContentBackground(.hidden)
                        }
                    }
                    backgroundReadFooter
                }
            } inspector: {
                VStack(spacing: 0) {
                    PaneBar(title: "启动项详情") {
                        Button("打开登录项设置", action: openLoginSettings)
                            .buttonStyle(ChipButtonStyle())
                    }
                    WorkspaceRule()
                    detail.selectionReveal(selectedID)
                }
            }
            if let error = store.startupError {
                Divider()
                HStack {
                    Text(error).foregroundStyle(Theme.inkTertiary).textSelection(.enabled)
                    Spacer()
                    Button("关闭") { store.startupError = nil }
                }.padding(12)
            } else if let note = store.startupNotes.first {
                Divider()
                Text(note).font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
        .onAppear { updateSelection(items.map(\.id)) }
        .onChange(of: items.map(\.id), perform: updateSelection)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard openedLoginSettings, store.tab == .startup, !working else { return }
            openedLoginSettings = false
            store.refreshStartup()
        }
        .alert(item: $store.startupRequest) { request in
            let accept: Alert.Button
            if case .remove = request.change {
                accept = .destructive(Text(request.button)) { store.performStartup(request) }
            } else {
                accept = .default(Text(request.button)) { store.performStartup(request) }
            }
            return Alert(title: Text(request.title), message: Text(request.message),
                         primaryButton: accept, secondaryButton: .cancel(Text("取消")))
        }
    }

    private var backgroundReadFooter: some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            HStack(spacing: 8) {
                if store.startupCheckingBackground {
                    ProgressView().controlSize(.small)
                    Text("正在读取后台项目，请完成 macOS 的授权提示。")
                    Spacer()
                    Button("取消读取", action: store.stopStartupBackgroundRead)
                } else {
                    Text(store.startupBackgroundFeedback?.message ?? "补查系统登记的后台项目")
                        .lineLimit(1).truncationMode(.tail)
                        .help(store.startupBackgroundFeedback?.message ?? "补查 macOS 登记的后台项目和授权状态。")
                    Spacer()
                    Button(store.startupBackgroundFeedback == nil ? "读取后台项目…" : "重新读取…",
                           action: store.readStartupBackground)
                        .disabled(working)
                        .help("读取 macOS 的后台项目登记，系统可能会要求管理员授权。")
                }
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            .foregroundStyle(Theme.inkSecondary)
            .buttonStyle(ChipButtonStyle())
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 50)
            .background(Theme.toolbar)
        }
    }

    private func updateSelection(_ ids: [StartupRecord.ID]) {
        if !ids.contains(where: { $0 == selectedID }) { selectedID = ids.first }
    }

    private func row(_ item: StartupRecord) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.kind == .launchDaemon ? "gearshape.2" : "power")
                .foregroundStyle(Theme.inkTertiary).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                Text("\(item.kind.rawValue) · \(status(item))")
                    .font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                if let authorization = authorizationText(item) {
                    Text("后台授权 · \(authorization)")
                        .font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            Spacer()
            if sort == .sizeAsc || sort == .sizeDesc {
                Text(humanSize(item.size)).foregroundStyle(Theme.inkTertiary)
            }
            if item.action?.canToggle == true, let enabled = item.enabled {
                Toggle("启用 \(item.name)", isOn: Binding(get: { enabled }, set: { value in
                    requestToggle(value, for: item)
                })).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent).disabled(working)
            } else if item.kind == .appLogin && item.labelConflict == nil {
                Button(action: openLoginSettings) {
                    Image(systemName: "gear")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.inkSecondary)
                .help("在 macOS 登录项设置中管理 \(item.owner ?? item.name)")
                .accessibilityLabel("在系统设置中管理 \(item.name)")
            }
        }
        .tag(item.id)
        .inventoryRow(selected: selectedID == item.id)
        .padding(.vertical, 4)
        .contextMenu {
            if let path = item.path {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
            }
            if let target = item.ownerTarget {
                Button("显示所属应用") { revealOwner(target) }
            }
            if item.action?.canRemove == true && !working {
                Button("移除启动项…", role: .destructive) {
                    store.startupRequest = StartupRequest(item: item, change: .remove)
                }
            }
        }
    }

    private func openLoginSettings() {
        openedLoginSettings = true
        SMAppService.openSystemSettingsLoginItems()
    }

    private func requestToggle(_ enabled: Bool, for item: StartupRecord) {
        store.startupRequest = StartupRequest(item: item, change: .toggle(enabled))
    }

    private func revealOwner(_ owner: RemovalTarget) {
        guard owner.isCurrent else {
            store.startupError = "所属应用的位置已变更，请重新扫描。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([owner.url])
    }

    @ViewBuilder private var detail: some View {
        if let item = items.first(where: { $0.id == selectedID }) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        InspectorHeading(title: item.name, subtitle: item.identifier) { InspectorGlyph(symbol: "power") }
                        InspectorSection(title: "启动信息") {
                            InfoRow(label: "类别", value: item.kind.rawValue)
                            InfoRow(label: "状态", value: status(item))
                            if case .differentPlist(let other)? = item.labelConflict {
                                InfoRow(label: "已加载来源", value: other.path)
                            }
                            if let authorization = authorizationText(item) {
                                InfoRow(label: "后台授权", value: authorization)
                            }
                            if let owner = item.owner {
                                LabeledContent("所属应用") {
                                    if let target = item.ownerTarget {
                                        Button(owner) { revealOwner(target) }
                                            .help("在访达中显示所属应用")
                                    } else {
                                        Text(owner)
                                    }
                                }
                            }
                        }
                        if let path = item.path {
                            Text(path.path).font(.callout).textSelection(.enabled)
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
                        }
                        if let program = item.program, !program.isEmpty, program != item.path?.path {
                            LabeledContent("程序") { Text(program).textSelection(.enabled) }
                        }
                        if item.action?.canRemove == true {
                            Button("移除启动项…", role: .destructive) {
                                store.startupRequest = StartupRequest(item: item, change: .remove)
                            }.disabled(working)
                        }
                    }
                    .padding(Theme.inspectorPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(item.id)
                if item.labelConflict == nil {
                    controls(item)
                }
            }
        } else {
            EmptyState(symbol: "power", title: "选择一个启动项", message: "来源、状态和可用操作会显示在这里。")
        }
    }

    @ViewBuilder private func controls(_ item: StartupRecord) -> some View {
        if item.action?.canToggle == true, let enabled = item.enabled {
            WorkspaceFooter {
                if item.kind == .launchDaemon {
                    Label("影响此 Mac 上的所有用户", systemImage: "lock")
                        .font(Theme.meta).foregroundStyle(Theme.inkSecondary)
                }
                if item.backgroundAuthorization == .requiresApproval {
                    Button("在系统设置中批准", action: openLoginSettings)
                }
                Spacer()
                Button(enabled ? "停用" : "启用") { requestToggle(!enabled, for: item) }
                    .buttonStyle(.borderedProminent)
                    .disabled(working)
            }
        } else if item.action == nil {
            WorkspaceFooter {
                Text(item.kind == .appLogin ? "后台权限由 macOS 管理" : "启动状态由 macOS 管理")
                    .font(Theme.meta).foregroundStyle(Theme.inkSecondary)
                Spacer()
                Button("在系统设置中管理", action: openLoginSettings)
            }
        }
    }

    private func status(_ item: StartupRecord) -> String {
        if let conflict = item.labelConflict { return conflict.summary }
        var parts: [String] = []
        if let enabled = item.enabled {
            parts.append(enabled && item.backgroundAuthorization == .requiresApproval ? "待批准" : (enabled ? "已启用" : "已停用"))
        }
        if let loaded = item.loaded { parts.append(loaded ? "已加载" : "未加载") }
        if item.loaded != false, let running = item.running { parts.append(running ? "运行中" : "未运行") }
        return parts.isEmpty ? "状态未知" : parts.joined(separator: " · ")
    }

    private func authorizationText(_ item: StartupRecord) -> String? {
        if item.backgroundAuthorization == .enabled { return "已授权" }
        if item.backgroundAuthorization == .requiresApproval { return "需要批准" }
        if let permission = item.backgroundPermission { return permission == .allowed ? "已允许" : "未允许" }
        switch item.backgroundAuthorization {
        case .notRegistered: return "未注册"
        case .notFound: return "无法确认"
        default: return nil
        }
    }
}
