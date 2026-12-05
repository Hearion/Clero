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
        VStack(spacing: 0) {
            HStack {
                Picker("类别", selection: $category) {
                    Text("全部类别").tag(nil as StartupKind?)
                    ForEach(StartupKind.allCases) { kind in
                        let count = store.startup.count { $0.kind == kind }
                        Text("\(kind.rawValue)（\(count)）").tag(Optional(kind))
                    }
                }.fixedSize()
                Picker("排序", selection: $sort) {
                    ForEach(StartupSort.allCases) { option in Text(option.rawValue).tag(option) }
                }.fixedSize().accessibilityLabel("启动项排序")
                if working { ProgressView().controlSize(.small) }
                Text(items.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .accessibilityLabel("\(items.count) 个项目")
                Spacer()
                Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
            }.controlSize(.small).padding(.horizontal, 14).frame(height: 36)
            Divider()
            HSplitView {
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
                }.listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface).frame(minWidth: 390)
                detail
            }
            if let error = store.startupError {
                Divider()
                HStack {
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button("关闭") { store.startupError = nil }
                }.padding(12)
            } else if let note = store.startupNotes.first {
                Divider()
                Text(note).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            } else if store.startupCheckingBackground {
                Divider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 macOS 后台项目…").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }.padding(.horizontal, 14).padding(.vertical, 8)
            } else {
                Divider()
                HStack(spacing: 8) {
                    Text("macOS 自己登记的后台项目需要管理员密码才能读取。").font(.caption).foregroundStyle(Theme.inkTertiary)
                    Spacer()
                    Button("读取后台项目…") { store.readStartupBackground() }.controlSize(.small)
                        .disabled(working)
                        .help("会弹出系统的管理员授权框（sfltool）")
                }.padding(.horizontal, 14).padding(.vertical, 6)
            }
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

    private func row(_ item: StartupRecord) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.kind == .launchDaemon ? "gearshape.2" : "power")
                .foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                Text("\(item.kind.rawValue) · \(status(item))")
                    .font(.caption).foregroundStyle(.secondary)
                if let authorization = item.backgroundAuthorization {
                    Text("后台授权 · \(authorizationText(authorization))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if sort == .sizeAsc || sort == .sizeDesc {
                Text(humanSize(item.size)).foregroundStyle(.secondary)
            }
            if item.action?.canToggle == true, let enabled = item.enabled {
                Toggle("启用 \(item.name)", isOn: Binding(get: { enabled }, set: { value in
                    store.startupRequest = StartupRequest(item: item, change: .toggle(value))
                })).labelsHidden().toggleStyle(.switch).disabled(working)
            }
        }
        .tag(item.id)
        .pillRow(selected: selectedID == item.id)
        .padding(.vertical, 4)
        .contextMenu {
            if let path = item.path {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
            }
            if let target = item.ownerTarget {
                Button("显示所属应用") { revealOwner(target) }
            }
            if item.action != nil && !working {
                Button("移除启动项…", role: .destructive) {
                    store.startupRequest = StartupRequest(item: item, change: .remove)
                }
            }
        }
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
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Text(item.name).font(.title3.bold()).textSelection(.enabled)
                    LabeledContent("类别", value: item.kind.rawValue)
                    LabeledContent("状态", value: status(item))
                    if case .differentPlist(let other)? = item.labelConflict {
                        LabeledContent("已加载来源") { Text(other.path).textSelection(.enabled) }
                    }
                    if let authorization = item.backgroundAuthorization {
                        LabeledContent("后台授权", value: authorizationText(authorization))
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
                    if let path = item.path {
                        Text(path.path).font(.callout).textSelection(.enabled)
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
                    }
                    if let program = item.program, !program.isEmpty, program != item.path?.path {
                        LabeledContent("程序") { Text(program).textSelection(.enabled) }
                    }
                    if item.action != nil {
                        Button("移除启动项…", role: .destructive) {
                            store.startupRequest = StartupRequest(item: item, change: .remove)
                        }.disabled(working)
                    } else {
                        Button("在系统设置中管理") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }.padding(18)
            }.frame(minWidth: 270)
        } else {
            EmptyState(symbol: "power", title: "选择一个启动项", message: "来源、状态和可用操作会显示在这里。")
                .frame(minWidth: 270)
        }
    }

    private func status(_ item: StartupRecord) -> String {
        if let conflict = item.labelConflict { return conflict.summary }
        var parts: [String] = []
        if let enabled = item.enabled { parts.append(enabled ? "已启用" : "已停用") }
        if let loaded = item.loaded { parts.append(loaded ? "已加载" : "未加载") }
        if item.loaded != false, let running = item.running { parts.append(running ? "运行中" : "未运行") }
        return parts.isEmpty ? "状态未知" : parts.joined(separator: " · ")
    }

    private func authorizationText(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled: return "已授权"
        case .requiresApproval: return "需要批准"
        case .notRegistered: return "未注册"
        case .notFound: return "无法确认"
        @unknown default: return "无法确认"
        }
    }
}
