import AppKit
import SwiftUI

struct ApplicationPermissionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let app: AppRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                InspectorHeading(title: app.name, subtitle: "应用权限") {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path.path))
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
        VStack(alignment: .leading, spacing: 10) {
            if let snapshot {
                if snapshot.readStores < snapshot.storeCount {
                    HStack(alignment: .firstTextBaseline) {
                        Text(snapshot.readStores == 0 ? "无法读取此应用的权限记录。" : "部分权限记录无法读取。")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("打开完全磁盘访问权限") { openSettings("AllFiles") }
                    }
                }
                if snapshot.rows.isEmpty {
                    if snapshot.readStores > 0 {
                        Text("已读取的记录中没有此应用的授权。")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Spacer()
                    }
                } else {
                    List {
                        ForEach(AppPermissionCategory.Section.allCases, id: \.self) { section in
                            let rows = snapshot.rows.filter { $0.category.section == section }
                            if !rows.isEmpty { permissionSection(section, rows: rows) }
                        }
                    }
                    .listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
                }
            } else {
                ProgressView("正在读取权限…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                if changing { ProgressView().controlSize(.small) }
                Spacer()
                Button("刷新") { Task { await reload() } }.disabled(changing)
            }
        }
        .task(id: subject) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if snapshot != nil && !changing { Task { await reload() } }
        }
        .alert("撤销应用权限？", isPresented: $confirming) {
            Button("撤销", role: .destructive) { Task { await revoke() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("为「\(app.name)」清除\(request.map { $0.category.title }.joined(separator: "、"))的授权。应用下次访问时，macOS 可能再次询问。")
        }
    }

    private func permissionSection(_ section: AppPermissionCategory.Section, rows: [AppPermissionRow]) -> some View {
        Section {
            ForEach(rows) { row in
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.category.title)
                        if !row.recipients.isEmpty {
                            Text(row.recipients.joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(row.authorization).font(.caption).foregroundStyle(.secondary)
                    Button("系统设置") { openSettings(row.category.settings) }
                        .accessibilityLabel("打开\(row.category.title)设置")
                    if row.resetService != nil {
                        Button("撤销…") { confirm([row]) }
                            .accessibilityLabel("撤销\(row.category.title)权限")
                            .disabled(changing)
                    }
                }
                .padding(.vertical, 3)
            }
        } header: {
            HStack {
                Text(section.rawValue)
                Spacer()
                if rows.allSatisfy({ $0.resetService != nil }) {
                    Button("撤销全部…") { confirm(rows) }.disabled(changing)
                        .accessibilityLabel(section == .files ? "撤销所有文件和文件夹权限" : "撤销所有系统权限")
                }
            }
        }
    }

    private func openSettings(_ pane: String) {
        let workspace = NSWorkspace.shared
        guard let url = URL(string: AppPermissionCategory.settingsPrefix + pane),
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
              Bundle(url: app.path)?.bundleIdentifier == app.bundleID else {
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
