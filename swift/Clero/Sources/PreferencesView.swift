import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum PreferencesSection: Hashable, CaseIterable {
    case general, locations, exclusions, removal, helper, diskAccess, advanced

    var title: String {
        switch self {
        case .general: return "通用"
        case .locations: return "扫描位置"
        case .exclusions: return "排除列表"
        case .removal: return "移除"
        case .helper: return "提醒与助手"
        case .diskAccess: return "磁盘访问权限"
        case .advanced: return "高级"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .locations: return "folder"
        case .exclusions: return "eye.slash"
        case .removal: return "trash"
        case .helper: return "bell.badge"
        case .diskAccess: return "lock.shield"
        case .advanced: return "slider.horizontal.3"
        }
    }
}

struct PreferencesView: View {
    private enum ExclusionSelection: Hashable {
        case path(String)
        case remains(String)
    }

    @EnvironmentObject private var store: AppStore
    @State private var locationSelection = Set<String>()
    @State private var exclusionSelection = Set<ExclusionSelection>()
    @State private var scope: OrganizerExclusionScope = .applications
    @State private var showReset = false
    @State private var assistantStatus: SMAppService.Status?
    @State private var assistantError: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Label("设置", systemImage: "gearshape")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.inkPrimary)
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 12)
                    .accessibilityAddTraits(.isHeader)
                ForEach(PreferencesSection.allCases, id: \.self) { section in
                    SidebarItem(title: section.title, symbol: section.symbol,
                                selected: store.preferencesSection == section) {
                        store.preferencesSection = section
                    }
                }
                Spacer()
            }
            .padding(12)
            .frame(width: Theme.navigationWidth)
            .background(Theme.navigation)
            Divider()
            VStack(spacing: 0) {
                Group {
                    switch store.preferencesSection {
                    case .general: general
                    case .locations: locations
                    case .exclusions: exclusions
                    case .removal: removal
                    case .helper: helper
                    case .diskAccess: page("磁盘访问权限") { DiskAccessSettings() }
                    case .advanced: advanced
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                WorkspaceFooter {
                    Spacer()
                    Button("完成") { store.showPreferences = false }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .background(Theme.canvas)
        }
        .foregroundStyle(Theme.inkPrimary)
        .frame(width: 780, height: 520)
        .alert("重置应用程序设置？", isPresented: $showReset) {
            Button("重置设置", role: .destructive) {
                store.resetPreferences()
                locationSelection.removeAll()
                exclusionSelection.removeAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将恢复默认设置，并清空手动添加的扫描位置和排除项。")
        }
    }

    /// A scrolling settings page with its title.
    private func page<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(Theme.pageTitle).accessibilityAddTraits(.isHeader)
                content()
            }
            .padding(Theme.inspectorPadding).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A settings page whose list fills the remaining height.
    private func listPage<Content: View>(_ title: String, _ detail: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.pageTitle).accessibilityAddTraits(.isHeader)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            content()
        }
        .padding(Theme.inspectorPadding)
    }

    private var general: some View {
        page("通用") {
            VStack(alignment: .leading, spacing: 12) {
                SettingToggle(title: "显示系统应用程序", detail: "在应用列表中包含 macOS 自带的应用。它们不能被移除。",
                              isOn: $store.preferences.showSystemApps)
                Divider()
                SettingToggle(title: "专家模式", detail: "逐个勾选应用本体和关联文件，可一次移除多个应用。",
                              isOn: $store.preferences.expertMode)
            }.card()
        }
    }

    private var locations: some View {
        listPage("扫描位置", "Clero 在这些文件夹中查找应用程序和扩展。") {
            SettingToggle(title: "扫描系统文件夹", detail: "包含所有用户共用的插件目录，并扫描启动卷上的安装文件。",
                          isOn: $store.preferences.searchesSystemFolders).card(padding: 12)
            List(selection: $locationSelection) {
                Section("默认位置") {
                    ForEach(OrganizerScanLocations.builtIn, id: \.self) { path in
                        Label(path, systemImage: "folder")
                    }
                }
                if !store.preferences.locations.isEmpty {
                    Section("自选文件夹") {
                        ForEach(store.preferences.locations, id: \.self) { path in
                            Label(path, systemImage: "folder.badge.plus").tag(path)
                        }
                    }
                }
                DisclosureGroup("自动包含的文件夹") {
                    ForEach(OrganizerScanLocations.indexedFolders + OrganizerScanLocations.automaticAppRoots, id: \.self) { path in
                        Text(path).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            HStack {
                Button { chooseLocations() } label: { Label("添加文件夹…", systemImage: "plus") }
                Button("移除所选") {
                    store.preferences.locations.removeAll { locationSelection.contains($0) }
                    locationSelection.removeAll()
                }
                .disabled(!store.preferences.locations.contains(where: locationSelection.contains))
            }
        }
    }

    private var exclusions: some View {
        let rules = store.preferences.exclusions(in: scope)
        let remains = scope == .applications ? store.preferences.remainsExclusions : []
        let rows = Set(rules.map { ExclusionSelection.path($0.id) } + remains.map { ExclusionSelection.remains($0.id) })
        return listPage("排除列表", "这里的应用和文件不会出现在列表中，也不会被移除。") {
            List(selection: $exclusionSelection) {
                ForEach(rules) { item in
                    Label((item.path as NSString).abbreviatingWithTildeInPath, systemImage: item.directory ? "folder" : "doc")
                        .help(item.path).tag(ExclusionSelection.path(item.id))
                }
                if !remains.isEmpty {
                    Section("残留文件") {
                        ForEach(remains) { item in
                            Label(item.name, systemImage: "doc.on.doc").tag(ExclusionSelection.remains(item.id))
                        }
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .overlay {
                if rows.isEmpty {
                    EmptyState(symbol: "eye.slash", title: "没有排除项", message: "添加后，Clero 会跳过这些项目。")
                }
            }
            HStack {
                Button { chooseExclusions() } label: { Label("添加…", systemImage: "plus") }
                Button("移除所选") {
                    var preferences = store.preferences
                    preferences.exclusions.removeAll { $0.scope == scope && exclusionSelection.contains(.path($0.id)) }
                    if scope == .applications {
                        preferences.remainsExclusions.removeAll { exclusionSelection.contains(.remains($0.id)) }
                    }
                    store.preferences = preferences
                    exclusionSelection.removeAll()
                }.disabled(rows.isDisjoint(with: exclusionSelection))
                Spacer()
                Button("全选") { exclusionSelection = rows }.disabled(rows.isEmpty)
                Button("取消全选") { exclusionSelection.removeAll() }.disabled(exclusionSelection.isEmpty)
            }
        }
    }

    private var removal: some View {
        page("移除") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("移除方式", selection: $store.preferences.removal) {
                    ForEach(OrganizerRemoval.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text("移到废纸篓的项目可以在「移除历史」中恢复。").font(.caption).foregroundStyle(.secondary)
            }.card()
            VStack(alignment: .leading, spacing: 12) {
                SettingToggle(title: "提醒我清理未使用的应用程序", detail: "在应用列表上方提示长期未打开的应用。",
                              isOn: $store.preferences.remindUnused)
                Divider()
                SettingToggle(title: "成功移除后显示详细摘要", isOn: $store.preferences.showRemovalSummary)
            }.card()
        }
    }

    private var helper: some View {
        page("提醒与助手") {
            VStack(alignment: .leading, spacing: 12) {
                SettingToggle(title: "在菜单栏显示 Clero",
                              detail: "菜单栏可打开应用程序和启动项。关闭主窗口后，菜单栏仍可使用。",
                              isOn: $store.preferences.showMenuBar)
                Divider()
                SettingToggle(title: "应用移到废纸篓时提醒检查关联文件",
                              detail: "Clero 运行时检查当前用户的废纸篓，包括已挂载的本地可写磁盘。",
                              isOn: $store.preferences.watchesTrash)
                if store.trashWatchingUnavailable {
                    Label("部分废纸篓无法读取。请检查磁盘访问权限。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.caution)
                }
            }.card()
            backgroundAssistant.card()
        }
    }

    private var backgroundAssistant: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("废纸篓后台助手").font(.system(size: 13, weight: .semibold))
                Spacer()
                Label(assistantStatusText, systemImage: assistantStatus == .enabled ? "checkmark.circle.fill" : "circle")
                    .font(.caption).foregroundStyle(assistantStatus == .enabled ? Color.green : .secondary)
            }
            Text("退出 Clero 后，后台助手可继续检查废纸篓。请同时开启上方的废纸篓提醒。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                switch assistantStatus {
                case .notRegistered, .notFound:
                    Button("启用后台助手") { setAssistantEnabled(true) }
                case .enabled, .requiresApproval:
                    Button("停用后台助手") { setAssistantEnabled(false) }
                    Button("打开系统登录项设置") { BackgroundAssistantService.openSystemSettings() }
                case nil:
                    EmptyView()
                @unknown default:
                    EmptyView()
                }
            }
            if let assistantError {
                Label(assistantError, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear(perform: refreshAssistantStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAssistantStatus()
        }
    }

    private var assistantStatusText: String {
        switch assistantStatus {
        case .notRegistered: return "未启用"
        case .enabled: return "已获准在后台运行"
        case .requiresApproval: return "需要在系统设置中允许 Clero 在后台运行。"
        case .notFound: return "系统尚未识别后台助手。"
        case nil: return "当前构建中的后台助手不可用。"
        @unknown default: return "无法读取后台助手状态。"
        }
    }

    private func refreshAssistantStatus() {
        let status = BackgroundAssistantService.status
        if status != assistantStatus { assistantError = nil }
        assistantStatus = status
    }

    private func setAssistantEnabled(_ enabled: Bool) {
        assistantError = nil
        do {
            try BackgroundAssistantService.setEnabled(enabled)
            refreshAssistantStatus()
        } catch {
            refreshAssistantStatus()
            if enabled && assistantStatus == .requiresApproval { return }
            let code = (error as NSError).code
            assistantError = enabled ? "无法启用后台助手（错误 \(code)）。" : "无法停用后台助手（错误 \(code)）。"
        }
    }

    private var advanced: some View {
        page("高级") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未使用应用的判定").font(.system(size: 13))
                        Text("超过这段时间没有打开的应用会归入“未使用”。").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("未使用应用的判定", selection: $store.preferences.unusedAge) {
                        ForEach(OrganizerUnusedAge.allCases) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Divider()
                HStack {
                    Text("外观").font(.system(size: 13))
                    Spacer()
                    Picker("外观", selection: $store.preferences.appearance) {
                        ForEach(OrganizerAppearance.allCases) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                }
            }.card()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("重置设置").font(.system(size: 13))
                    Text("恢复默认设置，并清空手动添加的扫描位置和排除项。").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("重置…", role: .destructive) { showReset = true }
            }.card()
        }
    }

    private func chooseLocations() {
        let panel = NSOpenPanel()
        panel.title = "添加扫描文件夹"
        panel.prompt = "添加"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            if response == .OK { store.preferences.addLocations(panel.urls) }
        }
    }

    private func chooseExclusions() {
        let category = scope
        let panel = NSOpenPanel()
        panel.title = "添加到排除列表"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = category == .applications
        panel.allowsMultipleSelection = true
        if category != .applications { panel.allowedContentTypes = [.applicationBundle] }
        panel.begin { response in
            if response == .OK { store.preferences.addExclusions(panel.urls, in: category) }
        }
    }
}

struct DiskAccessSettings: View {
    @EnvironmentObject private var store: AppStore
    @State private var access: TrashFolderWatcher.AccessReport?

    var body: some View {
        let assistant = BackgroundAssistantService.bundleURL
        VStack(alignment: .leading, spacing: 14) {
            Text("在 macOS 的「隐私与安全性」→「完全磁盘访问权限」中管理受保护位置的访问。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !store.scanAccess.blockedFolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("上次扫描无法读取的位置", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.caution)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(store.scanAccess.blockedFolders, id: \.self) { folder in
                                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 64)
                }.card()
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("授权步骤").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("打开系统设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }.buttonStyle(.borderedProminent)
                }
                Text("在系统设置的列表中打开 Clero 的开关。列表里没有时，把应用从访达拖进去。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("在访达中显示本应用") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    if let assistant {
                        Button("在访达中显示后台助手") {
                            NSWorkspace.shared.activateFileViewerSelecting([assistant])
                        }
                    }
                }
                if assistant != nil {
                    Text("废纸篓后台助手独立运行，需要在同一处单独授权。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.card()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("检查结果").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("检查废纸篓访问", action: checkAccess)
                    Button("重新扫描", action: store.rescanAfterCheckingDiskAccess)
                        .disabled(store.scanning || store.removalProgress != nil)
                }
                if let access {
                    InfoRow(label: "当前用户废纸篓", value: homeTrashText(access.home))
                    if access.unavailableExternalVolumes > 0 {
                        Text("有 \(access.unavailableExternalVolumes) 个已挂载卷的废纸篓无法读取。")
                            .font(.caption).foregroundStyle(Theme.caution)
                    }
                } else {
                    Text("授权后点“检查废纸篓访问”确认，再重新扫描。").font(.caption).foregroundStyle(.secondary)
                }
            }.card()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if access != nil { checkAccess() }
        }
    }

    private func checkAccess() {
        access = TrashFolderWatcher.checkAccess()
    }

    private func homeTrashText(_ home: TrashFolderWatcher.AccessReport.Home) -> String {
        switch home {
        case .readable: return "可读取"
        case .missing: return "尚无废纸篓文件夹"
        case .unavailable: return "无法读取"
        }
    }
}
