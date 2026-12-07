import AppKit
import ServiceManagement
import SwiftUI

/// Everything Clero may need from macOS, read in one place so the setup sheet can ask for all of it at once
/// instead of interrupting the user feature by feature.
struct PermissionStatus: Equatable {
    /// Clero can read protected folders.
    var fullDisk = false
    /// The trash assistant's own Full Disk Access. Nil when it cannot be read (TCC needs Full Disk Access too).
    var assistantFullDisk: Bool?
    /// App Management, which lets Clero move other developers' apps to the Trash. Read from the privacy
    /// databases (TCC.db) like any app's permissions. Nil when it cannot be told: without Full Disk Access
    /// nothing is read, and without a row a "not granted" needs both the per-user and the system database
    /// to have opened. The user's own confirmation stands in then.
    var appManagement: Bool?
    /// The user said they turned App Management on. Cleared when a removal is refused for lack of it.
    var appManagementConfirmed = PermissionStatus.appManagementConfirmed

    static var appManagementConfirmed: Bool {
        get { UserDefaults.standard.bool(forKey: "permissions.appManagementConfirmed") }
        set { UserDefaults.standard.set(newValue, forKey: "permissions.appManagementConfirmed") }
    }

    /// Granted as far as Clero can tell: read from the database, or confirmed by the user when unreadable.
    var appManagementReady: Bool { appManagement ?? appManagementConfirmed }
    /// The trash assistant login item. Nil in builds without the assistant.
    var assistant: SMAppService.Status?
    /// Clero's privileged helper, which removes apps an installer left owned by the system without asking
    /// for the password each time. Nil in builds that carry no helper.
    var administrator: Bool?
    /// The helper's own Full Disk Access. It runs as a system service, so macOS does not count it as Clero:
    /// without a grant of its own it is refused any change to another developer's app, root or not.
    /// Nil when it cannot be read.
    var administratorAccess: Bool?

    /// The helper is installed and macOS lets it work on apps.
    var administratorReady: Bool { administrator == true && administratorAccess == true }

    static func read() -> PermissionStatus {
        var status = PermissionStatus()
        status.fullDisk = FullDiskAccess.isGranted
        if status.fullDisk {
            status.appManagement = grant("SystemPolicyAppBundles",
                                         for: Bundle.main.bundleIdentifier ?? "local.clero", at: Bundle.main.bundleURL,
                                         needsEveryStore: true)
            if let assistant = BackgroundAssistantService.bundleURL {
                status.assistantFullDisk = grant("SystemPolicyAllFiles", for: BackgroundAssistantService.bundleIdentifier, at: assistant)
            }
        }
        status.assistant = BackgroundAssistantService.status
        status.administrator = MaintenanceAgentInstallation.isReady(userID: getuid())
        if status.fullDisk, status.administrator == true {
            status.administratorAccess = grant("SystemPolicyAllFiles", for: MaintenanceAgentService.name,
                                               at: MaintenanceAgentInstallation.helperURL)
        }
        return status
    }

    /// A missing row only means "not granted" when every store that could hold it was read.
    private static func grant(_ service: String, for bundleID: String, at bundle: URL, needsEveryStore: Bool = false) -> Bool? {
        let snapshot = ApplicationPermissions.read(AppPermissionSubject(bundleID: bundleID, bundles: [bundle]))
        if snapshot.rows.contains(where: { $0.category.id == service }) { return true }
        let complete = needsEveryStore ? snapshot.readStores == snapshot.storeCount : snapshot.readStores > 0
        return complete ? false : nil
    }

    /// The items that still need the user. Optional features they have not turned on are not counted.
    var missingRequired: Int {
        [!fullDisk, assistantFullDisk == false && assistant == .enabled, !appManagementReady].filter { $0 }.count
    }
}

/// Shown once on first launch, and from the menu or settings afterwards: every permission on one page.
struct PermissionSetupSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var status = PermissionStatus()
    @State private var openedSettings = false
    @State private var authorizing = false
    @State private var authorizationError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 10) {
                    // What Clero cannot work without, then the one optional grant that removals may need.
                    // The background assistant is asked for where it is turned on.
                    fullDiskRow
                    appManagementRow
                    if status.administrator != nil { administratorRow }
                }
                .padding(.horizontal, 24).padding(.vertical, 16)
            }
            footer
        }
        .frame(width: 560, height: 540)
        .background(Theme.canvas)
        .foregroundStyle(Theme.inkPrimary)
        .onAppear(perform: refresh)
        .onDisappear { PermissionDragPanel.shared.close() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    // MARK: Header and footer

    private var header: some View {
        ZStack {
            LinearGradient(colors: [Theme.detailWash, Theme.canvas], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 16) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: cleroBrandIcon).resizable().interpolation(.high).frame(width: 60, height: 60)
                        .shadow(color: Theme.cardShadow, radius: 6, y: 2)
                    Image(systemName: status.missingRequired == 0 ? "checkmark.circle.fill" : "lock.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(status.missingRequired == 0 ? Theme.onSuccess : Theme.onAccent,
                                         status.missingRequired == 0 ? Theme.success : Theme.accent)
                        .background(Circle().fill(Theme.canvas).padding(2))
                        .offset(x: 6, y: 5)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(status.missingRequired == 0 ? "权限都已设置好" : "Clero 需要两项权限")
                        .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("两个开关都在“系统设置 › 隐私与安全性”里。打开后回到 Clero，状态会自动更新。")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 26)
        }
        .frame(height: 128)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            HStack(spacing: 10) {
                Text(status.missingRequired == 0 ? "全部就绪" : "还有 \(status.missingRequired) 项需要在系统设置中打开")
                    .font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                Spacer()
                if openedSettings && !status.fullDisk {
                    Button("重新打开 Clero") { FullDiskAccess.relaunch() }
                        .buttonStyle(WorkspaceButtonStyle(large: true))
                        .help("有些授权要在 Clero 重新启动后才生效。")
                }
                Button(status.missingRequired == 0 ? "完成" : "稍后") { close() }
                    .buttonStyle(WorkspaceButtonStyle(prominent: status.missingRequired == 0, large: true))
                    .keyboardShortcut(status.missingRequired == 0 ? .defaultAction : .cancelAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
    }

    // MARK: Rows

    private var fullDiskRow: some View {
        PermissionRow(symbol: "externaldrive.fill.badge.checkmark", tint: Color(red: 0.16, green: 0.55, blue: 0.93),
                      title: "完全磁盘访问权限", tag: "必需",
                      detail: "读取缓存、偏好设置和废纸篓等受保护的位置，才能找全应用留下的文件。",
                      state: status.fullDisk && (status.assistant != .enabled || status.assistantFullDisk != false) ? .granted : .missing) {
            VStack(alignment: .leading, spacing: 6) {
                check("Clero", status.fullDisk)
                if status.assistant == .enabled {
                    check("CleroTrashAssistant（后台助手）", status.assistantFullDisk,
                          unknown: status.fullDisk ? "无法读取" : "Clero 获得授权后可检测")
                }
                if !fullDiskTargets.isEmpty {
                    addHint
                }
            }
        } actions: {
            Button("打开系统设置") {
                openedSettings = true
                FullDiskAccess.openSettings()
                PermissionDragPanel.shared.show(pane: "AllFiles", title: "完全磁盘访问权限", targets: allFilesTargets)
            }
            .buttonStyle(ChipButtonStyle())
        }
    }

    /// The programs still missing Full Disk Access, offered in the drag window.
    private var fullDiskTargets: [PermissionDragTarget] {
        var targets: [PermissionDragTarget] = []
        if !status.fullDisk { targets.append(.init(url: Bundle.main.bundleURL, name: "Clero")) }
        if status.assistant == .enabled, status.assistantFullDisk != true,
           let assistant = BackgroundAssistantService.bundleURL {
            targets.append(.init(url: assistant, name: "Clero 后台助手"))
        }
        return targets
    }

    private var appManagementTargets: [PermissionDragTarget] {
        status.appManagementReady ? [] : [.init(url: Bundle.main.bundleURL, name: "Clero")]
    }

    /// macOS lists a program here only after it has been added once, and the assistant lives inside Clero,
    /// so say plainly how to add it.
    private var addHint: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "info.circle").font(.system(size: 11))
            Text("列表里没有 Clero 时，按系统设置里出现的指引，把图标拖进列表。")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11)).foregroundStyle(Theme.inkSecondary)
        .padding(.top, 2)
    }

    private var appManagementRow: some View {
        PermissionRow(symbol: "app.badge.checkmark", tint: Color(red: 0.36, green: 0.42, blue: 0.95),
                      title: "App 管理", tag: "必需",
                      detail: "macOS 只允许获得此权限的应用删除或修改其他开发者的应用。",
                      state: status.appManagementReady ? .granted : status.appManagement == nil ? .unknown : .missing) {
            if status.appManagement == nil {
                Text(status.appManagementConfirmed
                     ? "你已确认开启。macOS 不提供这一项的状态，若移除应用时被拦截，Clero 会再提醒你。"
                     : "macOS 不让其他程序读取这一项的状态。在系统设置里打开 Clero 的开关后，点“我已开启”。")
                    .font(.system(size: 11)).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !status.appManagementReady {
                addHint
            }
        } actions: {
            Button("打开系统设置") {
                openedSettings = true
                open("AppBundles")
                PermissionDragPanel.shared.show(pane: "AppBundles", title: "App 管理", targets: appManagementTargets)
            }
            .buttonStyle(ChipButtonStyle())
            if status.appManagement == nil {
                Button("我已开启") {
                    PermissionStatus.appManagementConfirmed = true
                    refresh()
                }
                .buttonStyle(ChipButtonStyle())
            }
        }
    }

    /// Not a privacy switch: installing the helper takes the administrator password once.
    private var administratorRow: some View {
        PermissionRow(symbol: "lock.shield", tint: Color(red: 0.93, green: 0.55, blue: 0.16),
                      title: "管理员授权", tag: "可选",
                      detail: "由安装器安装的应用（如 OneDrive、Office）归系统所有，移除它们需要管理员权限。"
                          + "完成下面两步后由 Clero 维护代理处理，不必每次输入密码。",
                      state: status.administratorReady ? .granted : .optional) {
            VStack(alignment: .leading, spacing: 6) {
                check("安装 Clero 维护代理（输入一次管理员密码）", status.administrator == true)
                check("在“完全磁盘访问权限”里打开 \(MaintenanceAgentService.name)",
                      status.administrator == true ? status.administratorAccess : false,
                      unknown: "无法读取")
                if let authorizationError {
                    Text(authorizationError).font(.system(size: 11)).foregroundStyle(Theme.cautionText)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !status.administratorReady {
                    Text(status.administrator == true
                         ? "维护代理是独立的系统服务，macOS 不把它算作 Clero，需要单独打开它的开关。列表里没有它时，把指引里的图标拖进去。"
                         : "维护代理也用于“维护”页的任务，可在“维护”页移除。Clero 更新后这两步可能需要重做。")
                        .font(.system(size: 11)).foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } actions: {
            if status.administrator == true {
                Button("打开系统设置") {
                    openedSettings = true
                    FullDiskAccess.openSettings()
                    PermissionDragPanel.shared.show(pane: "AllFiles", title: "完全磁盘访问权限", targets: allFilesTargets)
                }
                .buttonStyle(ChipButtonStyle())
            } else {
                Button(authorizing ? "正在等待授权…" : "授权…") { authorizeAdministrator() }
                    .buttonStyle(ChipButtonStyle())
                    .disabled(authorizing)
            }
        }
    }

    private var administratorTargets: [PermissionDragTarget] {
        status.administrator == true && status.administratorAccess != true
            ? [.init(url: MaintenanceAgentInstallation.helperURL, name: "Clero 维护代理")] : []
    }

    /// Everything still waiting for its switch in the Full Disk Access list.
    private var allFilesTargets: [PermissionDragTarget] { fullDiskTargets + administratorTargets }

    private func authorizeAdministrator() {
        authorizing = true
        authorizationError = nil
        Task {
            do {
                _ = try await MaintenanceAgentClient.connect(userID: getuid()) {}
            } catch is MaintenanceAgentInstallation.Cancelled {
            } catch {
                authorizationError = error.localizedDescription
            }
            authorizing = false
            refresh()
        }
    }

    private func check(_ title: String, _ granted: Bool?, unknown: String = "") -> some View {
        HStack(spacing: 6) {
            Image(systemName: granted == true ? "checkmark.circle.fill" : granted == false ? "circle" : "questionmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(granted == true ? Theme.success : Theme.inkTertiary)
            Text(title).font(.system(size: 11.5, weight: .medium))
            if granted == nil, !unknown.isEmpty {
                Text(unknown).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Actions

    private func refresh() {
        Task.detached(priority: .userInitiated) {
            let latest = PermissionStatus.read()
            await MainActor.run {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { status = latest }
                PermissionDragPanel.shared.update(pane: "AllFiles", title: "完全磁盘访问权限", targets: allFilesTargets)
                PermissionDragPanel.shared.update(pane: "AppBundles", title: "App 管理", targets: appManagementTargets)
            }
        }
    }

    /// `pane` is the anchor without its prefix, e.g. "AppBundles".
    private func open(_ pane: String) {
        if let url = URL(string: AppPermissionCategory.settingsPrefix + pane) { NSWorkspace.shared.open(url) }
    }

    private func close() {
        PermissionDragPanel.shared.close()
        store.showDiskAccessPrompt = false
        // Folders that were locked during the last scan become readable once access is granted.
        if status.fullDisk, !store.scanAccess.blockedFolders.isEmpty { store.scan() }
    }
}

/// One permission: tile, name, why Clero needs it, its state and the button that goes to the right place.
enum PermissionState { case granted, missing, optional, unknown }

struct PermissionRow<Detail: View, Actions: View>: View {
    typealias State = PermissionState

    let symbol: String
    let tint: Color
    let title: String
    let tag: String
    let detail: String
    let state: State
    @ViewBuilder var extra: Detail
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            TintTile(symbol: symbol, tint: tint, size: 32)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Text(title).font(.system(size: 13.5, weight: .semibold))
                    Text(tag).font(Theme.metaMedium).foregroundStyle(Theme.inkTertiary)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Theme.inset, in: Capsule())
                    Spacer(minLength: 6)
                    badge
                }
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                extra
                if state != .granted {
                    HStack(spacing: 8) { actions }.padding(.top, 2)
                }
            }
        }
        .padding(14)
        .background(state == .granted ? Theme.surface : Theme.canvas,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(state == .missing ? Theme.accent.opacity(0.35) : Theme.hairline))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var badge: some View {
        switch state {
        case .granted:
            Label("已开启", systemImage: "checkmark.circle.fill").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.success)
        case .missing:
            Text("未开启").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText)
        case .optional:
            Text("未完成").font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
        case .unknown:
            Text("需确认").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText)
        }
    }
}
