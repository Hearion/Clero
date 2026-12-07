import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum PreferencesSection: Hashable, CaseIterable {
    case general, locations, exclusions, removal, helper, diskAccess, updates, advanced

    var title: String {
        switch self {
        case .general: return "通用"
        case .locations: return "扫描位置"
        case .exclusions: return "排除列表"
        case .removal: return "移除"
        case .helper: return "提醒与助手"
        case .diskAccess: return "磁盘访问权限"
        case .updates: return "软件更新"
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
        case .updates: return "arrow.down.circle"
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
    /// In the settings window the window's close button ends editing, so there is no "Done" footer.
    var inWindow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sidebarSelection
    @State private var locationSelection = Set<String>()
    @State private var exclusionSelection = Set<ExclusionSelection>()
    @State private var scope: OrganizerExclusionScope = .applications
    @State private var showReset = false
    @State private var assistantStatus: SMAppService.Status?
    @State private var assistantError: String?

    @State private var showsAutomaticFolders = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 9) {
                    Image(nsImage: cleroBrandIcon).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
                    Text("设置").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.inkPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 14)
                ForEach(PreferencesSection.allCases, id: \.self) { section in
                    PreferencesSidebarItem(section: section, selected: store.preferencesSection == section,
                                           namespace: sidebarSelection) {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                            store.preferencesSection = section
                        }
                    }
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 196)
            .background(Theme.navigation)
            Theme.hairline.frame(width: 1).accessibilityHidden(true)
            VStack(spacing: 0) {
                Group {
                    switch store.preferencesSection {
                    case .general: general
                    case .locations: locations
                    case .exclusions: exclusions
                    case .removal: removal
                    case .helper: helper
                    case .diskAccess: page("磁盘访问权限", "Clero 需要读取受保护的文件夹，才能找全关联文件和废纸篓中的项目。") {
                        DiskAccessSettings()
                    }
                    case .updates: page("软件更新", "Clero 从 GitHub 发布页获取新版本，下载后检查文件完整、标识符一致且版本更新，再替换；用 Developer ID 签名的版本还会核对 Team ID。") {
                        SoftwareUpdateSettings()
                    }
                    case .advanced: advanced
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .selectionReveal(store.preferencesSection)
                if !inWindow {
                    VStack(spacing: 0) {
                        WorkspaceRule()
                        HStack {
                            Spacer()
                            Button("完成") { store.showPreferences = false }
                                .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
                                .keyboardShortcut(.defaultAction)
                        }
                        .padding(.horizontal, 22).padding(.vertical, 12)
                    }
                    .background(Theme.surface)
                }
            }
            .background(Theme.surface)
        }
        .foregroundStyle(Theme.inkPrimary)
        .frame(width: 800, height: 560)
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

    /// A scrolling settings page with its title and a one-line explanation.
    private func page<Content: View>(_ title: String, _ detail: String? = nil,
                                     @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                content()
            }
            .padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var general: some View {
        page("通用", "决定应用列表里显示什么，以及默认怎样选择要移除的内容。") {
            SettingsGroup(title: "应用列表") {
                SettingsToggleRow(symbol: "macwindow", title: "显示系统应用程序",
                                  detail: "在应用列表中包含 macOS 自带的应用。它们不能被移除。",
                                  isOn: $store.preferences.showSystemApps)
                SettingsDivider()
                SettingsToggleRow(symbol: "checklist", title: "专家模式",
                                  detail: "逐个勾选应用本体和关联文件，可一次移除多个应用。",
                                  isOn: $store.preferences.expertMode)
            }
        }
    }

    private var locations: some View {
        let custom = store.preferences.locations
        let automatic = OrganizerScanLocations.applicationIndexRoots.map { ($0, "Spotlight") }
            + OrganizerScanLocations.automaticAppRoots.map { ($0, "系统") }
        return page("扫描位置", "Clero 在这些文件夹中查找应用程序和扩展。") {
            SettingsGroup {
                SettingsToggleRow(symbol: "internaldrive", title: "扫描系统文件夹",
                                  detail: "包含所有用户共用的插件目录，并扫描启动卷上的安装文件。",
                                  isOn: $store.preferences.searchesSystemFolders)
            }
            SettingsGroup(title: "应用程序文件夹") {
                Button { chooseLocations() } label: { Label("添加文件夹…", systemImage: "plus") }
                    .buttonStyle(.borderless).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accentText)
            } content: {
                ForEach(OrganizerScanLocations.builtIn, id: \.self) { path in
                    SettingsPathRow(path: path) { SettingsTag(text: "默认") }
                    SettingsDivider(inset: 49)
                }
                ForEach(custom, id: \.self) { path in
                    SettingsPathRow(path: path) {
                        SettingsRemoveButton(label: "移除 \((path as NSString).abbreviatingWithTildeInPath)") {
                            store.preferences.locations.removeAll { $0 == path }
                        }
                    }
                    SettingsDivider(inset: 49)
                }
                Button {
                    withAnimation(Theme.motion(.easeInOut(duration: 0.18))) { showsAutomaticFolders.toggle() }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(showsAutomaticFolders ? 90 : 0))
                            .foregroundStyle(Theme.inkTertiary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("自动包含的位置").font(.system(size: 12.5, weight: .medium))
                            Text("Spotlight 索引和系统目录中的应用会自动纳入，无需手动添加。")
                                .font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                        }
                        Spacer(minLength: 8)
                        SettingsTag(text: "\(automatic.count) 处")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsAutomaticFolders ? "已展开" : "已折叠")
                if showsAutomaticFolders {
                    ForEach(automatic, id: \.0) { path, source in
                        SettingsDivider(inset: 49)
                        SettingsPathRow(path: path, dimmed: true) { SettingsTag(text: source) }
                    }
                }
            }
        }
    }

    private var exclusions: some View {
        let rules = store.preferences.exclusions(in: scope)
        let remains = scope == .applications ? store.preferences.remainsExclusions : []
        return page("排除列表", "这里的应用和文件不会出现在列表中，也不会被移除。") {
            SettingsGroup(title: "应用和文件") {
                Button { chooseExclusions() } label: { Label("添加…", systemImage: "plus") }
                    .buttonStyle(.borderless).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accentText)
            } content: {
                if rules.isEmpty {
                    emptyRow("还没有排除项", "在应用或文件上右键选择“添加到排除列表”，或点右上角添加。")
                }
                ForEach(rules) { item in
                    SettingsPathRow(path: item.path) {
                        SettingsRemoveButton(label: "不再排除 \((item.path as NSString).lastPathComponent)") {
                            store.preferences.exclusions.removeAll { $0.id == item.id }
                        }
                    }
                    if item.id != rules.last?.id { SettingsDivider(inset: 49) }
                }
            }
            if !remains.isEmpty {
                SettingsGroup(title: "残留文件来源") {
                    ForEach(remains) { item in
                        SettingsRow(symbol: "doc.on.doc", title: item.name) {
                            SettingsRemoveButton(label: "不再排除 \(item.name)") {
                                store.preferences.remainsExclusions.removeAll { $0.id == item.id }
                            }
                        }
                        if item.id != remains.last?.id { SettingsDivider() }
                    }
                }
            }
        }
    }

    private func emptyRow(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "eye.slash").font(.system(size: 20)).foregroundStyle(Theme.inkTertiary)
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 26).padding(.horizontal, 20)
    }

    private var removal: some View {
        page("移除", "选择移除后的去处，以及移除前后的提示。") {
            SettingsGroup(title: "移除方式",
                          footnote: store.preferences.removal == .trash ? "移到废纸篓的项目可以在“移除历史”中恢复。"
                            : "永久删除后无法恢复，请谨慎使用。") {
                ForEach(OrganizerRemoval.allCases) { option in
                    let selected = store.preferences.removal == option
                    let permanent = option == .permanent
                    Button { store.preferences.removal = option } label: {
                        SettingsRow(symbol: permanent ? "xmark.bin" : "trash",
                                    title: option.rawValue,
                                    detail: permanent ? "跳过废纸篓，直接删除文件。" : "像在访达中删除一样，可随时取回。",
                                    tint: permanent ? Theme.destructiveText : Theme.accentText,
                                    wash: permanent ? Theme.destructiveSoft : Theme.accentSoft) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17))
                                .foregroundStyle(selected ? Theme.accent : Theme.controlBorder)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    if option != OrganizerRemoval.allCases.last { SettingsDivider() }
                }
            }
            SettingsGroup(title: "提示") {
                SettingsToggleRow(symbol: "clock.badge.exclamationmark", title: "提醒我清理未使用的应用程序",
                                  detail: "在应用列表上方提示长期未打开的应用。",
                                  isOn: $store.preferences.remindUnused)
                SettingsDivider()
                SettingsToggleRow(symbol: "list.bullet.clipboard", title: "成功移除后显示详细摘要",
                                  detail: "关闭后，全部成功时会直接收起移除窗口。",
                                  isOn: $store.preferences.showRemovalSummary)
            }
        }
    }

    private var helper: some View {
        page("提醒与助手", "应用被拖进废纸篓时，提醒你检查它留下的文件。") {
            SettingsGroup(title: "提醒") {
                SettingsToggleRow(symbol: "menubar.rectangle", title: "在菜单栏显示 Clero",
                                  detail: "查看应用程序占用、CPU、内存和磁盘。关闭主窗口后仍可使用。",
                                  isOn: $store.preferences.showMenuBar)
                SettingsDivider()
                SettingsToggleRow(symbol: "trash.circle", title: "应用移到废纸篓时提醒检查关联文件",
                                  detail: "Clero 运行时检查当前用户的废纸篓，包括已挂载的本地可写磁盘。",
                                  isOn: $store.preferences.watchesTrash)
                if store.trashWatchingUnavailable {
                    SettingsDivider()
                    Label("部分废纸篓无法读取。请检查磁盘访问权限。", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.cautionText)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            SettingsGroup(title: "后台助手") { backgroundAssistant }
        }
    }

    private var backgroundAssistant: some View {
        let enabled = assistantStatus == .enabled
        return VStack(alignment: .leading, spacing: 0) {
            SettingsRow(symbol: "sparkles.rectangle.stack", title: "废纸篓后台助手",
                        detail: "退出 Clero 后，后台助手可继续检查废纸篓。请同时开启上方的废纸篓提醒。") {
                EmptyView()
            }
            HStack(spacing: 6) {
                Circle().fill(enabled ? Theme.success : Theme.inkTertiary.opacity(0.5)).frame(width: 7, height: 7)
                Text(assistantStatusText).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(enabled ? Theme.success : Theme.inkSecondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(enabled ? Theme.successSoft : Theme.inset, in: Capsule())
            .padding(.leading, 52).padding(.bottom, 12).padding(.top, -2)
            if assistantStatus != nil || assistantError != nil {
                SettingsDivider()
                HStack(spacing: 8) {
                    switch assistantStatus {
                    case .notRegistered, .notFound:
                        Button("启用后台助手") { setAssistantEnabled(true) }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    case .enabled, .requiresApproval:
                        Button("停用后台助手") { setAssistantEnabled(false) }.buttonStyle(WorkspaceButtonStyle())
                        Button("打开系统登录项设置") { BackgroundAssistantService.openSystemSettings() }
                            .buttonStyle(WorkspaceButtonStyle())
                    case nil:
                        EmptyView()
                    @unknown default:
                        EmptyView()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 52).padding(.trailing, 14).padding(.vertical, 10)
                if let assistantError {
                    Label(assistantError, systemImage: "xmark.octagon.fill").font(.system(size: 11.5))
                        .foregroundStyle(Theme.destructiveText)
                        .padding(.leading, 52).padding(.trailing, 14).padding(.bottom, 10)
                }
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
        page("高级", "外观、未使用应用的判定，以及恢复默认设置。") {
            SettingsGroup(title: "显示") {
                SettingsRow(symbol: "circle.lefthalf.filled", title: "外观") {
                    WorkspaceSegmented(selection: $store.preferences.appearance,
                                       options: OrganizerAppearance.allCases.map { ($0, $0.rawValue) }, label: "外观")
                }
                SettingsDivider()
                SettingsRow(symbol: "hourglass", title: "未使用应用的判定",
                            detail: "超过这段时间没有打开的应用会归入“未使用”。") {
                    Picker("未使用应用的判定", selection: $store.preferences.unusedAge) {
                        ForEach(OrganizerUnusedAge.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            SettingsGroup {
                SettingsRow(symbol: "arrow.counterclockwise", title: "重置设置",
                            detail: "恢复默认设置，并清空手动添加的扫描位置和排除项。",
                            tint: Theme.destructiveText, wash: Theme.destructiveSoft) {
                    // The role colours the label: the style's own colour overrode a foreground set from outside.
                    Button("重置…", role: .destructive) { showReset = true }
                        .buttonStyle(WorkspaceButtonStyle())
                }
            }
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
    @State private var granted = FullDiskAccess.isGranted

    var body: some View {
        let assistant = BackgroundAssistantService.bundleURL
        VStack(alignment: .leading, spacing: 20) {
            statusCard
            if !store.scanAccess.blockedFolders.isEmpty {
                SettingsGroup(title: granted ? "上次扫描时无法读取的位置" : "目前无法读取的位置",
                              footnote: granted ? "授权已生效。重新扫描后，这些位置会被纳入。" : nil) {
                    ForEach(store.scanAccess.blockedFolders, id: \.self) { folder in
                        SettingsPathRow(path: folder.path) {
                            Image(systemName: granted ? "arrow.clockwise" : "lock.fill").font(.system(size: 11))
                                .foregroundStyle(granted ? Theme.accentText : Theme.cautionText)
                        }
                        if folder != store.scanAccess.blockedFolders.last { SettingsDivider(inset: 49) }
                    }
                }
            }
            SettingsGroup {
                SettingsRow(symbol: "checklist", title: "Clero 需要的权限",
                            detail: "完全磁盘访问权限和 App 管理，在一页里查看和设置。") {
                    Button("权限设置…") { store.openPermissionSetup() }.buttonStyle(WorkspaceButtonStyle())
                }
            }
            SettingsGroup(title: "需要授权的程序",
                          footnote: "列表里找不到时，点系统设置中的 + 号，或把下面的程序直接拖进列表。") {
                SettingsRow(symbol: "app.badge.checkmark", title: "Clero",
                            detail: granted ? "已获得完全磁盘访问权限" : "扫描关联文件、残留文件和恢复移除项目时需要") {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        .buttonStyle(ChipButtonStyle())
                }
                if let assistant {
                    SettingsDivider()
                    SettingsRow(symbol: "sparkles.rectangle.stack", title: "废纸篓后台助手",
                                detail: trashDetail) {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([assistant]) }
                            .buttonStyle(ChipButtonStyle())
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: granted ? "checkmark.shield.fill" : "lock.shield.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(granted ? Theme.success : Theme.cautionText)
                .frame(width: 54, height: 54)
                .background(granted ? Theme.successSoft : Theme.cautionSoft,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(granted ? "已获得完全磁盘访问权限" : "Clero 还没有完全磁盘访问权限")
                    .font(.system(size: 15, weight: .semibold))
                Text(granted ? "受保护的文件夹和废纸篓都可以读取。"
                     : "在系统设置中打开 Clero 的开关。开关已打开却仍显示无权限时，先把 Clero 从列表中移除再添加，然后重新打开 Clero。")
                    .font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if granted {
                        Button("重新扫描", action: store.rescanAfterCheckingDiskAccess)
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .disabled(store.scanning || store.removalProgress != nil)
                    } else {
                        Button { FullDiskAccess.openSettings() } label: {
                            Label("打开系统设置", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        Button("重新打开 Clero") { FullDiskAccess.relaunch() }
                            .buttonStyle(WorkspaceButtonStyle())
                            .help("有些情况下，授权要在 Clero 重新启动后才生效。")
                    }
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(granted ? Theme.success.opacity(0.35) : Theme.caution.opacity(0.35), lineWidth: 1))
        .animation(.easeInOut(duration: 0.2), value: granted)
    }

    private var trashDetail: String {
        guard let access else { return "退出 Clero 后检查废纸篓，需要单独授权" }
        switch access.home {
        case .readable:
            return access.unavailableExternalVolumes > 0
                ? "有 \(access.unavailableExternalVolumes) 个外接磁盘的废纸篓无法读取" : "需要单独授权；当前废纸篓可以读取"
        case .missing: return "需要单独授权；当前用户还没有废纸篓文件夹"
        case .unavailable: return "需要单独授权；当前无法读取废纸篓"
        }
    }

    private func refresh() {
        granted = FullDiskAccess.isGranted
        checkAccess()
    }

    /// Reads the Trash on every mounted volume, which can stall on a slow or sleeping disk.
    private func checkAccess() {
        Task.detached(priority: .userInitiated) {
            let report = TrashFolderWatcher.checkAccess()
            await MainActor.run { access = report }
        }
    }
}

/// Settings sidebar entry: the chosen section sits on a raised white capsule, the rest stay flat.
private struct PreferencesSidebarItem: View {
    let section: PreferencesSection
    let selected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
                    .foregroundStyle(selected ? Theme.accentText : Theme.inkSecondary)
                    .accessibilityHidden(true)
                Text(section.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.inkPrimary : Theme.inkSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.canvas)
                        .shadow(color: Theme.inkPrimary.opacity(0.08), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "selection", in: namespace)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.inkPrimary.opacity(0.05))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
