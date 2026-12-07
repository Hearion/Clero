import AppKit
import SwiftUI

struct ApplicationPermissionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let app: AppRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                InspectorHeading(title: app.name, subtitle: "应用权限") {
                    Image(nsImage: WorkspaceIcons.file(app.path))
                        .resizable().frame(width: 46, height: 46).accessibilityHidden(true)
                }
                Button("关闭") { dismiss() }
                    .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut(.cancelAction)
            }
            WorkspaceRule()
            ApplicationPermissionsPane(app: app)
        }
        .padding(Theme.inspectorPadding)
        .frame(width: 640, height: 460)
        .background(Theme.canvas)
        .foregroundStyle(Theme.inkPrimary)
    }
}

struct ApplicationPermissionsPane: View {
    @EnvironmentObject private var store: AppStore
    let app: AppRecord

    @State private var snapshot: AppPermissionSnapshot?
    @State private var request: [AppPermissionRow] = []
    @State private var confirming = false
    @State private var changing = false
    @State private var feedback: String?
    @State private var generation = 0

    private var subject: AppPermissionSubject {
        AppPermissionSubject(bundleID: app.bundleID, bundles: app.installations.map(\.path))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let snapshot {
                if snapshot.readStores < snapshot.storeCount {
                    notice(symbol: "lock", tone: .caution,
                           text: snapshot.readStores == 0 ? "没有完全磁盘访问权限，读不到此应用的权限记录。"
                                                          : "没有完全磁盘访问权限，部分权限记录读不到。") {
                        Button("打开完全磁盘访问权限") { openSettings("AllFiles") }.buttonStyle(ChipButtonStyle())
                    }
                }
                if snapshot.rows.isEmpty {
                    Spacer(minLength: 0)
                    if snapshot.readStores > 0 {
                        EmptyState(symbol: "hand.raised", title: "没有找到授权",
                                   message: snapshot.personalStoreMissing
                                       ? "辅助功能、屏幕录制、完全磁盘访问权限等系统级授权里没有这个应用。"
                                       : "macOS 的权限记录里没有这个应用的授权。")
                    }
                    Spacer(minLength: 0)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(AppPermissionCategory.Section.allCases, id: \.self) { section in
                                let rows = snapshot.rows.filter { $0.category.section == section }
                                if !rows.isEmpty { permissionSection(section, rows: rows) }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                if snapshot.personalStoreMissing {
                    notice(symbol: "info.circle", tone: .plain,
                           text: "摄像头、麦克风、照片和文件夹等个人授权，这个版本的 macOS 只在系统设置里显示。") {
                        Button("打开隐私与安全性") { openSettings("") }.buttonStyle(ChipButtonStyle())
                    }
                }
            } else {
                ProgressView("正在读取权限…").controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: subject) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if snapshot != nil && !changing { Task { await reload() } }
        }
        .alert("撤销应用权限？", isPresented: $confirming) {
            Button("撤销", role: .destructive) { Task { await revoke() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("为“\(app.name)”清除\(request.map { $0.category.title }.joined(separator: "、"))的授权。应用下次访问时，macOS 可能再次询问。")
        }
    }

    /// What was found, what just happened, and the way to read the records again.
    private var header: some View {
        HStack(spacing: 8) {
            if let feedback {
                Text(feedback).font(.system(size: 12)).foregroundStyle(Theme.inkSecondary).lineLimit(2)
            } else if let snapshot, !snapshot.rows.isEmpty {
                Text("\(snapshot.rows.count.formatted()) 项授权").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)
            }
            if changing { ProgressView().controlSize(.mini) }
            Spacer(minLength: 8)
            WorkspaceIconButton(title: "重新读取", symbol: "arrow.clockwise") { Task { await reload() } }
                .disabled(changing)
        }
        .frame(height: 24)
    }

    private enum NoticeTone { case plain, caution }

    private func notice<Action: View>(symbol: String, tone: NoticeTone, text: String,
                                      @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(tone == .caution ? Theme.caution : Theme.accentText).accessibilityHidden(true)
            Text(text).font(.system(size: 12))
                .foregroundStyle(tone == .caution ? Theme.cautionText : Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(tone == .caution ? Theme.cautionSoft : Theme.surface,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func permissionSection(_ section: AppPermissionCategory.Section, rows: [AppPermissionRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.inkTertiary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if rows.count > 1, rows.allSatisfy({ $0.resetService != nil }) {
                    Button("全部撤销…") { confirm(rows) }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.destructiveText)
                        .disabled(changing)
                        .accessibilityLabel(section == .files ? "撤销所有文件和文件夹权限" : "撤销所有系统权限")
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { WorkspaceRule().padding(.leading, 44) }
                    permissionRow(row)
                }
            }
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.workspaceRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.workspaceRadius, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false))
        }
    }

    private func permissionRow(_ row: AppPermissionRow) -> some View {
        let managed = row.authorization == "由组织管理"
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: Self.symbols[row.category.id] ?? "hand.raised")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accentText)
                .frame(width: 24, height: 24)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.category.title).font(.system(size: 13, weight: .medium))
                if !row.recipients.isEmpty {
                    Text(row.recipients.joined(separator: "、")).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1).truncationMode(.middle).help(row.recipients.joined(separator: "\n"))
                }
            }
            Spacer(minLength: 8)
            Text(row.authorization).font(.system(size: 11, weight: .medium))
                .foregroundStyle(managed ? Theme.inkSecondary : Theme.success)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(managed ? Theme.inset : Theme.successSoft, in: Capsule())
            WorkspaceIconButton(title: "在系统设置中查看\(row.category.title)", symbol: "gearshape") {
                openSettings(row.category.settings)
            }
            if row.resetService != nil {
                Button("撤销…") { confirm([row]) }
                    .buttonStyle(ChipButtonStyle())
                    .accessibilityLabel("撤销\(row.category.title)权限")
                    .disabled(changing)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private static let symbols: [String: String] = [
        "Camera": "camera", "Microphone": "mic", "ScreenCapture": "rectangle.dashed.badge.record",
        "AudioCapture": "waveform", "Photos": "photo", "AddressBook": "person.crop.circle", "Calendar": "calendar",
        "Reminders": "checklist", "MediaLibrary": "music.note", "Accessibility": "accessibility",
        "ListenEvent": "keyboard", "AppleEvents": "gearshape.2", "BluetoothAlways": "dot.radiowaves.left.and.right",
        "SpeechRecognition": "waveform.badge.mic", "DeveloperTool": "hammer", "FocusStatus": "moon",
        "Motion": "figure.walk", "WebBrowserPublicKeyCredential": "person.badge.key",
        "SystemPolicyAllFiles": "internaldrive", "SystemPolicyDesktopFolder": "menubar.dock.rectangle",
        "SystemPolicyDocumentsFolder": "doc", "SystemPolicyDownloadsFolder": "arrow.down.circle",
        "SystemPolicyNetworkVolumes": "network", "SystemPolicyRemovableVolumes": "externaldrive",
        "SystemPolicyAppBundles": "app.badge",
    ]

    private func openSettings(_ pane: String) {
        let workspace = NSWorkspace.shared
        // An empty pane opens Privacy & Security itself.
        let address = pane.isEmpty ? "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
            : AppPermissionCategory.settingsPrefix + pane
        guard let url = URL(string: address),
              let settingsApp = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") else {
            feedback = "无法打开系统设置。"
            return
        }
        feedback = nil
        workspace.open([url], withApplicationAt: settingsApp, configuration: .init()) { application, error in
            Task { @MainActor in
                guard error == nil, let application else {
                    feedback = "无法打开系统设置。"
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                if application.isTerminated { feedback = "系统设置启动后退出。" }
            }
        }
    }

    private func confirm(_ rows: [AppPermissionRow]) {
        request = rows.filter { $0.resetService != nil }
        confirming = !request.isEmpty
    }

    @MainActor
    private func reload() async {
        generation += 1
        let current = generation
        let appSubject = subject
        let report = await Task.detached(priority: .utility) { ApplicationPermissions.read(appSubject) }.value
        if generation == current && !Task.isCancelled { snapshot = report }
    }

    @MainActor
    private func revoke() async {
        guard !changing, subject.canReset,
              FileIdentity(app.path) == app.identity,
              BundleInfo.identifier(at: app.path) == app.bundleID else {
            feedback = "应用位置或标识符已变化。"
            return
        }
        changing = true
        feedback = nil
        defer { changing = false }
        let selections = request
        let client = app.bundleID
        var failures: [String] = []
        await reload()
        for row in selections {
            guard let service = row.resetService,
                  snapshot?.rows.contains(where: { $0.id == row.id && $0.resetService == service }) == true,
                  FileIdentity(app.path) == app.identity else {
                failures.append(row.category.title)
                continue
            }
            do {
                let result = try await ProcessCommand.run(URL(fileURLWithPath: "/usr/bin/tccutil"),
                                                         arguments: ["reset", service, client], timeout: 12)
                if result.status != 0 { failures.append(row.category.title) }
            } catch {
                failures.append(row.category.title)
            }
        }
        await reload()
        if failures.count < selections.count { store.refreshPermissionsSort(afterChange: true) }
        feedback = failures.isEmpty ? "已向 macOS 提交撤销请求。" : "未能撤销：\(failures.joined(separator: "、"))。"
    }
}
