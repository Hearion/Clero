import AppKit
import SwiftUI

@MainActor
final class UpdateCenter: ObservableObject {
    static let automaticKey = "checksApplicationUpdatesAutomatically"

    @Published private(set) var report: UpdateReport?
    @Published private(set) var reportCanApply = false
    @Published private(set) var checking = false
    @Published private(set) var working: String?
    @Published var message: String?
    @Published private(set) var exclusions: [OrganizerExclusion] = []
    var showSuccessSummary = true
    var refreshInstalledApplications: (() -> Void)?

    private var apps: [AppRecord]?
    private var inventory: [ApplicationUpdateChecker.Candidate]?
    private var revision = 0
    private var queued = false
    private var visible = false
    private var needsCheck = true

    func updateInventory(_ apps: [AppRecord], exclusions: [OrganizerExclusion]) {
        self.apps = apps
        adoptInventory(ApplicationUpdateChecker.inventory(for: apps), exclusions: exclusions)
        if queued || (visible && automatic && needsCheck) { check() }
    }

    private func adoptInventory(_ current: [ApplicationUpdateChecker.Candidate], exclusions: [OrganizerExclusion]) {
        let changed = self.exclusions != exclusions || inventory != current
        inventory = current
        if self.exclusions != exclusions { self.exclusions = exclusions }
        if changed {
            revision += 1
            needsCheck = true
            if reportCanApply { reportCanApply = false }
        }
    }

    func show() {
        visible = true
        if automatic && (needsCheck || report.map { Date().timeIntervalSince($0.checkedAt) > 3_600 } == true) {
            if !checking { check() }
        }
    }

    func hide() { visible = false }

    func shows(_ row: UpdateRecord) -> Bool {
        func excluded(_ path: URL) -> Bool { exclusions.contains { $0.contains(path.path) } }
        if case let .homebrew(cask)? = row.action,
           cask.applicationTargets?.contains(where: { excluded($0.url) }) == true { return false }
        return row.path.map { !excluded($0) } ?? true
    }

    func check() {
        guard working == nil else { queued = true; return }
        guard !checking else { return }
        guard let apps else { queued = true; return }
        let candidates = ApplicationUpdateChecker.inventory(for: apps)
        adoptInventory(candidates, exclusions: exclusions)
        queued = false
        checking = true
        let snapshot = revision
        let excluded = exclusions
        Task {
            let result = await ApplicationUpdateChecker.report(inventory: candidates, exclusions: excluded)
            checking = false
            if snapshot == revision {
                report = result
                reportCanApply = true
                needsCheck = false
            } else if queued || (visible && automatic) {
                check()
            }
        }
    }

    func apply(_ rows: [UpdateRecord]) {
        guard working == nil, !checking, !rows.isEmpty else { return }
        guard reportCanApply else {
            message = "应用列表或排除设置已变更，请重新检查更新。"
            return
        }
        let requested = rows.filter { shows($0) && report?.records.contains($0) == true && $0.action != nil }
        guard let first = requested.first, requested.count == rows.count else {
            message = "所选更新已变更，请重新选择。"
            return
        }
        let selectionRevision = revision
        working = first.name
        Task {
            var failures: [String] = []
            var installed = [String]()
            var openedStore = false
            var attemptedInstall = false
            var inventoryChanged = false
            for row in requested {
                guard selectionRevision == revision else {
                    failures.append("应用列表或排除设置已变更，请重新检查剩余更新。")
                    break
                }
                guard let action = row.action, shows(row) else { continue }
                working = row.name
                if action == .appStore && openedStore { continue }
                do {
                    attemptedInstall = attemptedInstall || action.installs
                    try await perform(action, row: row)
                    if action.installs { installed.append(row.name) }
                    if action == .appStore { openedStore = true }
                } catch {
                    failures.append("\(row.name) · \(error.localizedDescription)")
                    inventoryChanged = inventoryChanged || (error as? UpdateFailure)?.requiresInventoryRefresh == true
                }
            }
            working = nil
            let result = installed.isEmpty || !showSuccessSummary ? failures
                : ["已完成 \(installed.joined(separator: "、")) 的更新。"] + failures
            if !result.isEmpty { message = result.joined(separator: "\n") }
            if attemptedInstall || inventoryChanged {
                reportCanApply = false
                needsCheck = true
                if let refreshInstalledApplications {
                    queued = true
                    refreshInstalledApplications()
                } else {
                    check()
                }
            } else if queued {
                check()
            }
        }
    }

    private var automatic: Bool {
        UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true
    }

    private func perform(_ action: UpdateAction, row: UpdateRecord) async throws {
        let workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        if action == .appStore {
            guard let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.AppStore") else {
                throw UpdateFailure("找不到 App Store。")
            }
            _ = try await workspace.openApplication(at: app, configuration: configuration)
            return
        }
        if case let .homebrew(cask) = action {
            try await UpdateHomebrew.upgrade(cask) {
                try self.validateHomebrewSelection(row)
            }
            return
        }
        let app = try row.currentApplication()
        switch action {
        case .chrome:
            guard let address = URL(string: "chrome://settings/help") else { return }
            _ = try await workspace.open([address], withApplicationAt: app, configuration: configuration)
        case .docker:
            let cli = app.appendingPathComponent("Contents/Resources/cli-plugins/docker-desktop")
            guard let executable = RemovalTarget(cli), !executable.identity.isDirectory,
                  FileManager.default.isExecutableFile(atPath: cli.path) else {
                throw UpdateFailure("找不到 Docker 自带的更新命令。")
            }
            let dockerRequirement = #"anchor apple generic and identifier "docker-desktop" and certificate leaf[subject.OU] = "9BNSXJN65R""#
            let valid = await Task.detached(priority: .utility) {
                ApplicationInspection.matchesSigningRequirement(dockerRequirement, at: cli)
            }.value
            guard valid else { throw UpdateFailure("无法验证 Docker 更新工具的开发者签名。") }
            guard let installation = AppInstallation(at: app), reportCanApply, shows(row),
                  try row.currentApplication() == app, executable.isCurrent else {
                throw UpdateFailure("Docker 更新工具已变更，请重新检查。")
            }
            let locations = NSRunningApplication.runningApplications(withBundleIdentifier: "com.docker.docker")
                .filter { !$0.isTerminated }.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path }
            guard locations.allSatisfy({ $0 == app.path }) else {
                throw UpdateFailure("另一份 Docker 安装正在运行。请在所选副本中检查更新。")
            }
            let result = try await UpdateCommand.run(cli, arguments: ["desktop", "update", "--quiet"]) {
                guard installation.isCurrent, executable.isCurrent else {
                    throw UpdateFailure("Docker 安装或更新工具已变更，请重新检查。")
                }
            }
            if result.status != 0 {
                throw UpdateFailure(result.error.isEmpty ? "Docker 未能完成更新，可在 Docker 菜单中检查。" : result.error)
            }
            guard let release = row.finding.release,
                  ApplicationUpdateChecker.confirmedDockerInstallation(at: app, release: release) else {
                throw UpdateFailure("Docker 已处理更新请求，安装版本仍待确认。请在 Docker 中查看更新状态。")
            }
        case .openApp:
            _ = try await workspace.openApplication(at: app, configuration: configuration)
        case .appStore, .homebrew:
            break
        }
    }

    private func validateHomebrewSelection(_ row: UpdateRecord) throws {
        guard reportCanApply, shows(row), report?.records.contains(row) == true else {
            throw UpdateFailure("应用列表或排除设置已变更，请重新检查更新。")
        }
    }
}

struct UpdatesPane: View {
    private enum Order: String, CaseIterable, Identifiable {
        case source = "更新来源"
        case name = "名称：A 到 Z"
        case reverse = "名称：Z 到 A"
        case size = "大小：从最大到最小"
        case small = "大小：从最小到最大"
        case date = "更新日期"
        var id: Self { self }
    }

    @EnvironmentObject private var store: AppStore
    @ObservedObject var center: UpdateCenter
    @State private var order: Order = .source
    @State private var onlyAvailable = true
    @State private var selection: Set<UpdateRecord> = []
    @State private var detail: UpdateRecord.ID?
    @State private var confirmation: [UpdateRecord] = []
    @State private var showingConfirmation = false

    private var rows: [UpdateRecord] {
        let query = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (center.report?.records ?? []).filter { row in
            center.shows(row) && (!onlyAvailable || row.finding.release != nil) &&
                (query.isEmpty || row.name.localizedCaseInsensitiveContains(query) ||
                    row.bundleID?.localizedCaseInsensitiveContains(query) == true ||
                    row.origin.localizedCaseInsensitiveContains(query))
        }.sorted { left, right in
            switch order {
            case .source, .name, .reverse: break
            case .size, .small:
                if left.size != right.size { return order == .size ? left.size > right.size : left.size < right.size }
            case .date:
                let first = left.finding.release?.published ?? .distantPast
                let second = right.finding.release?.published ?? .distantPast
                if first != second { return first > second }
            }
            let orderByName = left.name.localizedStandardCompare(right.name)
            return orderByName == .orderedSame ? left.id < right.id
                : order == .reverse ? orderByName == .orderedDescending : orderByName == .orderedAscending
        }
    }

    private var selectable: [UpdateRecord] { rows.filter { $0.finding.release != nil && $0.action != nil } }
    private var selected: [UpdateRecord] { selectable.filter(selection.contains) }
    private var busy: Bool { center.checking || center.working != nil }
    private var actionsDisabled: Bool { busy || !center.reportCanApply }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle("仅显示可用更新", isOn: $onlyAvailable)
                Picker("排序", selection: $order) {
                    ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Spacer()
                if center.checking { ProgressView().controlSize(.small) }
                Button("检查更新") { center.check() }.disabled(busy || store.scanning)
            }.padding(.horizontal, 14).frame(height: 44)
            Divider()
            HSplitView {
                if rows.isEmpty {
                    Text(emptyMessage)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $detail) {
                        if order == .source {
                            ForEach(UpdateSource.allCases) { source in
                                let section = rows.filter { $0.source == source }
                                if !section.isEmpty {
                                    Section(source.rawValue) { ForEach(section) { updateRow($0) } }
                                }
                            }
                        } else {
                            ForEach(rows) { updateRow($0) }
                        }
                    }.listStyle(.inset).frame(minWidth: 330)
                }
                detailPane.frame(minWidth: 290, idealWidth: 320)
            }
            Divider()
            HStack {
                Toggle("全选", isOn: Binding(
                    get: { !selectable.isEmpty && selected.count == selectable.count },
                    set: { all in
                        if all { selection.formUnion(selectable) }
                        else { selection.subtract(selectable) }
                    }
                )).disabled(selectable.isEmpty || actionsDisabled)
                if let running = center.working {
                    ProgressView().controlSize(.small)
                    Text(running).lineLimit(1)
                } else if center.report != nil && !center.reportCanApply && !center.checking {
                    Text("应用列表已更新，请重新检查").font(.caption).foregroundStyle(.secondary)
                } else if !onlyAvailable, let reason = center.report?.brewIssue {
                    Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(reason)
                }
                Spacer()
                if !selected.isEmpty { Text("已选 \(selected.count) 项").foregroundStyle(.secondary) }
                Button("更新所选") { request(selected) }
                    .disabled(selected.isEmpty || actionsDisabled)
            }.padding(.horizontal, 14).frame(height: 42)
        }
        .onAppear { center.show() }
        .onDisappear { center.hide() }
        .onChange(of: center.report?.records) { records in selection.formIntersection(records ?? []) }
        .alert("安装所选更新？", isPresented: $showingConfirmation) {
            Button("更新") {
                let requested = confirmation
                confirmation = []
                center.apply(requested)
            }
            Button("取消", role: .cancel) { confirmation = [] }
        } message: {
            Text(confirmation.map { row in
                if let path = row.path { return "\(row.name)\n\(path.path)" }
                return row.name
            }.joined(separator: "\n\n"))
        }
        .alert("更新结果", isPresented: Binding(
            get: { center.message != nil }, set: { if !$0 { center.message = nil } }
        )) {
            Button("好", role: .cancel) { }
        } message: {
            Text(center.message ?? "")
        }
    }

    private var emptyMessage: String {
        if store.scanning { return "正在扫描已安装的应用…" }
        if center.checking { return "正在检查更新…" }
        guard let report = center.report else { return "点击“检查更新”查看可用版本" }
        if !store.search.isEmpty { return "没有符合条件的更新" }
        let failed = report.records.contains { row in
            if case .failed = row.finding { return true }
            return false
        }
        if failed {
            return "未找到可用更新，在全部来源中查看检查结果"
        }
        return "未找到可用更新"
    }

    private func updateRow(_ row: UpdateRecord) -> some View {
        HStack(spacing: 10) {
            if row.finding.release != nil {
                Toggle(row.name, isOn: Binding(
                    get: { selection.contains(row) },
                    set: { if $0 { selection.insert(row) } else { selection.remove(row) } }
                ))
                .labelsHidden()
                .disabled(row.action == nil || actionsDisabled)
            }
            if let path = row.path {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path.path)).resizable().frame(width: 30, height: 30)
            } else {
                Image(systemName: "shippingbox").foregroundStyle(.secondary).frame(width: 30, height: 30)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name)
                HStack(spacing: 10) {
                    if !row.installed.isEmpty { Text("当前版本 \(row.installed)") }
                    Text(status(row.finding))
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(row.origin).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .tag(row.id)
        .contextMenu {
            if let path = row.path {
                Button("排除此应用的更新") { store.preferences.addExclusions([path], in: .updates) }
            }
        }
    }

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let row = rows.first(where: { $0.id == detail }) {
                Text(row.name).font(.title3.weight(.semibold))
                LabeledContent("更新来源", value: row.origin)
                if !row.installed.isEmpty { LabeledContent("当前版本", value: row.installed) }
                if let release = row.finding.release {
                    LabeledContent("可用版本", value: release.version)
                    if let build = release.build { LabeledContent("构建版本", value: build) }
                    if let date = release.published {
                        LabeledContent("更新日期", value: date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans"))))
                    }
                } else {
                    Text(status(row.finding)).foregroundStyle(.secondary)
                }
                switch row.finding {
                case let .failed(reason), let .application(reason):
                    Text(reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                default: EmptyView()
                }
                if let action = row.action, row.finding != .current {
                    Button(action.title) { request([row]) }.disabled(actionsDisabled)
                } else if let reason = row.unavailableActionReason {
                    Text(reason).foregroundStyle(.secondary)
                }
                if let address = row.releasePage {
                    Button("查看开发者发布页") { NSWorkspace.shared.open(address) }
                }
                if let path = row.path {
                    LabeledContent("安装位置") { Text(path.path).textSelection(.enabled) }
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
                }
            } else {
                Text("选择一个应用查看更新详情").foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func status(_ finding: UpdateFinding) -> String {
        switch finding {
        case let .available(release): return "可更新至 \(release.version)"
        case .current: return "已是最新"
        case .application: return "在应用内检查"
        case .failed: return "检查失败"
        }
    }

    private func request(_ rows: [UpdateRecord]) {
        if rows.contains(where: { $0.action?.installs == true }) {
            confirmation = rows
            showingConfirmation = true
        } else {
            center.apply(rows)
        }
    }
}
