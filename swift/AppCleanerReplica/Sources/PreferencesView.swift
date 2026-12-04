import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum PreferencesSection: Hashable {
    case general, locations, exclusions, removal, helper, diskAccess, advanced
}

struct PreferencesView: View {
    private enum ExclusionSelection: Hashable {
        case path(String)
        case remains(String)
    }

    @EnvironmentObject private var store: AppStore
    @AppStorage(UpdateCenter.automaticKey) private var automaticUpdates = true
    @State private var locationSelection = Set<String>()
    @State private var exclusionSelection = Set<ExclusionSelection>()
    @State private var scope: OrganizerExclusionScope = .applications
    @State private var showReset = false
    @State private var assistantStatus: SMAppService.Status?
    @State private var assistantError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("设置").font(.title2.bold())
                Spacer()
                Button("完成") { store.showPreferences = false }
                    .keyboardShortcut(.defaultAction)
            }
            TabView(selection: $store.preferencesSection) {
                general.tabItem { Label("通用", systemImage: "gearshape") }.tag(PreferencesSection.general)
                locations.tabItem { Label("位置", systemImage: "folder") }.tag(PreferencesSection.locations)
                exclusions.tabItem { Label("排除列表", systemImage: "line.3.horizontal.decrease.circle") }.tag(PreferencesSection.exclusions)
                removal.tabItem { Label("移除", systemImage: "trash") }.tag(PreferencesSection.removal)
                helper.tabItem { Label("帮手", systemImage: "macwindow.badge.plus") }.tag(PreferencesSection.helper)
                DiskAccessSettings().tabItem { Label("磁盘访问权限", systemImage: "externaldrive.badge.lock") }.tag(PreferencesSection.diskAccess)
                advanced.tabItem { Label("高级", systemImage: "slider.horizontal.3") }.tag(PreferencesSection.advanced)
            }
        }
        .padding(20)
        .frame(width: 690, height: 445)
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

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("显示系统应用程序", isOn: $store.preferences.showSystemApps)
            Toggle("专家模式", isOn: $store.preferences.expertMode)
            Toggle("打开更新页时自动检查", isOn: $automaticUpdates)
            Spacer()
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var locations: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("要搜索应用程序和扩展的文件夹").font(.headline)
            Toggle("扫描系统文件夹", isOn: $store.preferences.searchesSystemFolders)
                .help("包含所有用户共用的插件目录，并扫描启动卷上的安装文件。")
            List(selection: $locationSelection) {
                Section("默认位置") {
                    ForEach(OrganizerScanLocations.builtIn, id: \.self) { path in
                        Label(path, systemImage: "folder")
                    }
                }
                if !store.preferences.locations.isEmpty {
                    Section("自选文件夹") {
                        ForEach(store.preferences.locations, id: \.self) { path in
                            Label(path, systemImage: "folder").tag(path)
                        }
                    }
                }
                DisclosureGroup("额外文件夹") {
                    ForEach(OrganizerScanLocations.indexedFolders + OrganizerScanLocations.automaticAppRoots, id: \.self) { path in
                        Text(path).foregroundStyle(.secondary)
                    }
                }
            }.listStyle(.inset)
            HStack {
                Button("添加文件夹…") { chooseLocations() }
                Button("移除所选文件夹") {
                    store.preferences.locations.removeAll { locationSelection.contains($0) }
                    locationSelection.removeAll()
                }
                .disabled(!store.preferences.locations.contains(where: locationSelection.contains))
            }
        }.padding(16)
    }

    private var exclusions: some View {
        let rules = store.preferences.exclusions(in: scope)
        let remains = scope == .applications ? store.preferences.remainsExclusions : []
        let rows = Set(rules.map { ExclusionSelection.path($0.id) } + remains.map { ExclusionSelection.remains($0.id) })
        return VStack(alignment: .leading, spacing: 10) {
            Picker("排除范围", selection: Binding(
                get: { scope },
                set: { scope = $0; exclusionSelection.removeAll() }
            )) {
                ForEach(OrganizerExclusionScope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            List(selection: $exclusionSelection) {
                ForEach(rules) { item in
                    Text(item.path).tag(ExclusionSelection.path(item.id))
                }
                if !remains.isEmpty {
                    Section("残留文件") {
                        ForEach(remains) { item in
                            Text(item.name).tag(ExclusionSelection.remains(item.id))
                        }
                    }
                }
            }.listStyle(.inset)
                .overlay {
                    if rows.isEmpty { Text("没有排除项").foregroundStyle(.secondary) }
                }
            HStack {
                Button("添加到排除列表…") { chooseExclusions() }
                Button("从排除列表中移除") {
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
        }.padding(16)
    }

    private var removal: some View {
        VStack(alignment: .leading, spacing: 17) {
            Picker("移除方式", selection: $store.preferences.removal) {
                ForEach(OrganizerRemoval.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Toggle("提醒我清理未使用的应用程序", isOn: $store.preferences.remindUnused)
            Toggle("成功移除或更新后显示详细摘要", isOn: $store.preferences.showRemovalSummary)
            Spacer()
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var helper: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("在菜单栏显示应用整理", isOn: $store.preferences.showMenuBar)
            Text("菜单栏可打开应用程序、启动项和更新。关闭主窗口后，菜单栏仍可使用。")
                .foregroundStyle(.secondary)
            Divider()
            Toggle("应用移到废纸篓时提醒检查关联文件", isOn: $store.preferences.watchesTrash)
            Text("应用整理运行时检查当前用户的废纸篓，包括已挂载的本地可写磁盘。")
                .foregroundStyle(.secondary)
            if store.trashWatchingUnavailable {
                Text("部分废纸篓无法读取。请检查磁盘访问权限。")
                    .foregroundStyle(.secondary)
            }
            Divider()
            backgroundAssistant
            Spacer()
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var backgroundAssistant: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("废纸篓后台助手").font(.headline)
            Text("退出应用整理后，后台助手可继续检查废纸篓。请同时开启上方的废纸篓提醒。")
                .foregroundStyle(.secondary)
            Text(assistantStatusText).foregroundStyle(.secondary)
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
                Text(assistantError).foregroundStyle(.red)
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
        case .requiresApproval: return "需要在系统设置中允许应用整理在后台运行。"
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
        VStack(alignment: .leading, spacing: 16) {
            Picker("过时应用判定条件", selection: $store.preferences.unusedAge) {
                ForEach(OrganizerUnusedAge.allCases) { Text($0.rawValue).tag($0) }
            }.fixedSize()
            Picker("外观模式", selection: $store.preferences.appearance) {
                ForEach(OrganizerAppearance.allCases) { Text($0.rawValue).tag($0) }
            }.fixedSize()
            Divider()
            Button("重置应用程序设置…") { showReset = true }
            Spacer()
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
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
        VStack(alignment: .leading, spacing: 12) {
            Label("磁盘访问权限", systemImage: "lock.shield").font(.headline)
            Text("在 macOS 的「隐私与安全性」→「完全磁盘访问权限」中管理受保护位置的访问。")
                .foregroundStyle(.secondary)
            if !store.scanAccess.blockedFolders.isEmpty {
                Text("上次扫描无法读取的位置").font(.subheadline.weight(.medium))
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.scanAccess.blockedFolders, id: \.self) { folder in
                            Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 64)
            }
            if let access {
                LabeledContent("本应用 · 当前用户废纸篓", value: homeTrashText(access.home))
                if access.unavailableExternalVolumes > 0 {
                    Text("有 \(access.unavailableExternalVolumes) 个已挂载卷的废纸篓无法读取。")
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("检查废纸篓访问", action: checkAccess)
                Button("重新扫描", action: store.rescanAfterCheckingDiskAccess)
                    .disabled(store.scanning || store.removalProgress != nil)
            }
            HStack {
                Button("打开系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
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
                Text("这里检查的是本应用的读取权限。废纸篓后台助手独立运行，可在同一系统设置中单独授权。")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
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
