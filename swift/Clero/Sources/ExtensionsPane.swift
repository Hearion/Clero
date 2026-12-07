import AppKit
import SwiftUI

enum ExtensionSort: String, CaseIterable, Identifiable {
    case nameAsc = "名称：A 到 Z"
    case nameDesc = "名称：Z 到 A"
    case sizeDesc = "大小：从最大到最小"
    case sizeAsc = "大小：从最小到最大"
    case selected = "所选"
    case kind = "种类"
    case newest = "最新"

    var id: Self { self }

    static func defaultOrder(for category: ExtensionKind?) -> Self {
        switch category {
        case .installer: return .sizeDesc
        case .browser, nil: return .kind
        default: return .nameAsc
        }
    }
}

struct ExtensionSection: Identifiable {
    let title: String?
    var items: [ExtensionRecord]

    var id: String { title ?? "" }

    static func display(_ items: [ExtensionRecord], order: ExtensionSort, category: ExtensionKind?,
                        selected: Set<String>, newest: Set<String>) -> [Self] {
        if order == .newest {
            let fallback = ExtensionSort.defaultOrder(for: category)
            let fresh = sorted(items.filter { newest.contains($0.id) }, by: fallback)
            let earlier = grouped(sorted(items.filter { !newest.contains($0.id) }, by: fallback), by: fallback)
            return (fresh.isEmpty ? [] : [Self(title: "最新项目", items: fresh)]) + earlier
        }

        let ordered = sorted(items, by: order)
        if order == .selected {
            return [Self(title: "所选", items: ordered.filter { selected.contains($0.id) }),
                    Self(title: "未选择", items: ordered.filter { !selected.contains($0.id) })]
                .filter { !$0.items.isEmpty }
        }
        return grouped(ordered, by: order)
    }

    private static func kindTitle(_ item: ExtensionRecord) -> String {
        if let product = item.browser?.product { return "\(product.rawValue) 扩展" }
        if item.kind == .installer { return item.path.pathExtension.lowercased() == "ipa" ? "iOS 安装" : "Mac 安装" }
        switch item.kind {
        case .screenSaver:
            return isSystem(item) ? "全局屏幕保护程序" : "用户屏幕保护程序"
        case .preferencePane:
            return isSystem(item) ? "系统面板" : "用户面板"
        case .internetPlugin:
            return isSystem(item) ? "系统插件" : "用户插件"
        case .widget:
            return isSystem(item) ? "系统小组件" : "用户小组件"
        default:
            return item.kind.rawValue
        }
    }

    private static func isSystem(_ item: ExtensionRecord) -> Bool {
        item.path.path.hasPrefix("/Library/") || item.path.path.hasPrefix("/System/")
    }

    private static func sorted(_ items: [ExtensionRecord], by order: ExtensionSort) -> [ExtensionRecord] {
        let kinds = Dictionary(uniqueKeysWithValues: ExtensionKind.allCases.enumerated().map { ($0.element, $0.offset) })
        return items.sorted { lhs, rhs in
            switch order {
            case .sizeAsc where lhs.size != rhs.size: return lhs.size < rhs.size
            case .sizeDesc where lhs.size != rhs.size: return lhs.size > rhs.size
            case .kind:
                if lhs.kind != rhs.kind { return kinds[lhs.kind, default: 0] < kinds[rhs.kind, default: 0] }
                let section = kindTitle(lhs).localizedStandardCompare(kindTitle(rhs))
                if section != .orderedSame {
                    if lhs.kind == .installer { return lhs.path.pathExtension.lowercased() != "ipa" }
                    if isSystem(lhs) != isSystem(rhs), lhs.browser == nil, rhs.browser == nil { return !isSystem(lhs) }
                    return section == .orderedAscending
                }
            default: break
            }
            let name = lhs.name.localizedStandardCompare(rhs.name)
            if name == .orderedSame { return lhs.id < rhs.id }
            return name == (order == .nameDesc ? .orderedDescending : .orderedAscending)
        }
    }

    private static func grouped(_ items: [ExtensionRecord], by order: ExtensionSort) -> [Self] {
        var sections: [Self] = []
        for item in items {
            let title: String?
            switch order {
            case .kind: title = kindTitle(item)
            case .sizeAsc, .sizeDesc: title = fileSizeRangeTitle(item.size)
            default: title = nil
            }
            if let last = sections.indices.last, sections[last].title == title {
                sections[last].items.append(item)
            } else {
                sections.append(Self(title: title, items: [item]))
            }
        }
        return sections
    }
}

struct ExtensionsPane: View {
    private struct ManagementFailure {
        let title: String
        let message: String
    }

    private static let preferencePaneAction = "在系统设置中管理"
    @EnvironmentObject private var store: AppStore
    @Environment(\.isEnabled) private var isActive
    @FocusState private var isInventoryFocused: Bool
    @State private var collapsed = Set<String>()
    @State private var selectedID: ExtensionRecord.ID?
    @State private var managementFailure: ManagementFailure?
    @State private var openingManagement = false

    var body: some View {
        let sections = store.extensionSections
        let count = sections.reduce(0) { $0 + $1.items.count }
        let visibleRows = sections.filter { $0.title.map(collapsed.contains) != true }.flatMap(\.items)
        let visibleIDs = visibleRows.map(\.id)
        // Read once per update: every row needs both, and each lookup is too slow to repeat per row.
        let sort = store.extensionSort
        let browsers = browserApplications(for: sections)
        WorkspaceSplit {
            VStack(spacing: 0) {
                PaneBar(title: store.extensionCategory?.rawValue ?? "全部扩展", count: count.formatted()) {
                    categoryMenu
                    InventoryOptions(tab: .extensions)
                }
                WorkspaceRule()
                if sections.isEmpty {
                    EmptyState(symbol: "puzzlepiece.extension", title: store.scanning ? "正在读取扩展…" : "没有匹配的扩展")
                } else {
                    InventoryScroll(selection: selectedID) {
                        inventoryFocus(List(selection: $selectedID) {
                            ForEach(sections) { section in
                                if let title = section.title {
                                    Section {
                                        if !collapsed.contains(title) { ForEach(section.items) { extensionRow($0, sort: sort, browsers: browsers) } }
                                    } header: {
                                        sectionHeader(title)
                                    }
                                } else {
                                    ForEach(section.items) { extensionRow($0, sort: sort, browsers: browsers) }
                                }
                            }
                        }
                        .listStyle(.inset).scrollContentBackground(.hidden))
                        .background(FileInspectionKeys(focused: isActive && isInventoryFocused) { key in
                            moveSelection(key, among: visibleIDs)
                        })
                    }
                }
                selectionFooter
            }
        } inspector: {
            VStack(spacing: 0) {
                PaneBar(title: "扩展详情") {}
                WorkspaceRule()
                if let item = visibleRows.first(where: { $0.id == selectedID }) {
                    extensionDetails(item, browsers: browsers).id(item.id).selectionReveal(item.id)
                } else {
                    EmptyState(symbol: "puzzlepiece.extension", title: "选择一个扩展",
                               message: "查看它的来源、状态和管理选项。")
                }
                BottomBar(tab: .extensions)
            }
        }
        .onAppear { updateSelection(visibleIDs) }
        .onChange(of: visibleIDs, perform: updateSelection)
        .onChange(of: isActive) { active in
            if !active { isInventoryFocused = false }
        }
        .alert(managementFailure?.title ?? "", isPresented: Binding(
            get: { managementFailure != nil }, set: { if !$0 { managementFailure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(managementFailure?.message ?? "")
        }
    }

    /// Checking rows happens in this list, so its select-all lives under the list rather than beside the details.
    private var selectionFooter: some View {
        let removable = store.extensionMatches.filter(store.canRemoveExtension)
        let checked = removable.filter { store.selectedExtensionIDs.contains($0.id) }.count
        let state: AppRemovalCheck = checked == 0 ? .none : checked == removable.count ? .all : .some
        return WorkspaceFooter {
            CheckBox(state: state, label: "全选可移除的扩展", enabled: !removable.isEmpty) {
                store.setExtensionsChecked(state != .all, items: removable)
            }
            Text(removable.isEmpty ? "没有可移除的扩展" : checked == 0 ? "全选（\(removable.count) 项可移除）"
                 : "已选 \(checked) / \(removable.count) 项")
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .foregroundStyle(checked == 0 ? Theme.inkSecondary : Theme.accentText)
                .onTapGesture { if !removable.isEmpty { store.setExtensionsChecked(state != .all, items: removable) } }
                .accessibilityAddTraits(removable.isEmpty ? [] : .isButton)
                .accessibilityAction { if !removable.isEmpty { store.setExtensionsChecked(state != .all, items: removable) } }
            Spacer(minLength: 0)
        }
    }

    private var categoryMenu: some View {
        let visible = store.visibleExtensions
        let active = store.extensionCategory
        let fresh = visible.filter { item in
            (active == nil || active == item.kind) && store.newestExtensionIDs.contains(item.id)
        }
        return Menu {
            Picker("扩展类别", selection: $store.extensionCategory) {
                Text("全部类别（\(visible.count)）").tag(nil as ExtensionKind?)
                ForEach(ExtensionKind.allCases) { kind in
                    Text("\(kind.rawValue)（\(visible.filter { $0.kind == kind }.count)）").tag(Optional(kind))
                }
            }
            if !fresh.isEmpty {
                Divider()
                Button("将此类别的 \(fresh.count) 个新增项目标记为已查看") { store.markExtensionsSeen(fresh) }
            }
        } label: { Image(systemName: "line.3.horizontal.decrease") }
        .menuStyle(.borderlessButton).controlSize(.small)
        .accessibilityLabel("扩展类别").help(active?.rawValue ?? "全部类别")
    }

    private func updateSelection(_ ids: [ExtensionRecord.ID]) {
        if !ids.contains(where: { $0 == selectedID }) { selectedID = ids.first }
    }

    @ViewBuilder private func inventoryFocus(_ list: some View) -> some View {
        let list = list.focusable().focused($isInventoryFocused)
        if #available(macOS 14.0, *) { list.focusEffectDisabled() }
        else { list }
    }

    private func moveSelection(_ key: FileInspectionKey, among ids: [ExtensionRecord.ID]) -> Bool {
        guard !ids.isEmpty, key == .moveUp || key == .moveDown else { return false }
        let step = key == .moveUp ? -1 : 1
        let current = ids.firstIndex { $0 == selectedID } ?? (step < 0 ? ids.count : -1)
        let next = current + step
        if ids.indices.contains(next) { selectedID = ids[next] }
        return true
    }

    private func sectionHeader(_ title: String) -> some View {
        let closed = collapsed.contains(title)
        return Button {
            if closed { collapsed.remove(title) }
            else { collapsed.insert(title) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: closed ? "chevron.right" : "chevron.down").accessibilityHidden(true)
                Text(title)
                Spacer()
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(closed ? "已折叠" : "已展开")
    }

    private typealias BrowserApplications = [ExtensionRecord.Browser.Product: URL]

    private func browserApplications(for sections: [ExtensionSection]) -> BrowserApplications {
        var applications: BrowserApplications = [:]
        for product in Set(sections.flatMap(\.items).compactMap { $0.browser?.product }) {
            applications[product] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: product.bundleID)
        }
        return applications
    }

    private func extensionRow(_ item: ExtensionRecord, sort: ExtensionSort,
                              browsers: BrowserApplications) -> some View {
        let selection = Binding(get: { store.selectedExtensionIDs.contains(item.id) },
                                set: { store.setExtensionsChecked($0, items: [item]) })
        let removable = store.canRemoveExtension(item)
        let title = sort == .kind ? item.name : item.displayName
        return HStack(spacing: 8) {
            if removable {
                CheckBox(isOn: selection, label: "选择\(item.name)")
                    .help("将此项加入移除预览")
            }
            HStack(spacing: 8) {
                InspectorGlyph(symbol: symbol(for: item), size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(extensionSource(item)).font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 3)
                if store.newestExtensionIDs.contains(item.id) {
                    Text("新增").font(Theme.meta).foregroundStyle(Theme.accentText)
                }
                if showsSize(item) {
                    Text(humanSize(item.size)).font(Theme.meta).monospacedDigit()
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                selectedID = item.id
                isInventoryFocused = true
            })
        }
        .tag(item.id)
        .inventoryRow(selected: selectedID == item.id)
        .help(item.path.path)
        .modifier(FileInspectionRow(url: item.browser?.containingApp ?? item.path, removal: removable ? selection : nil,
                                    handlesListKeys: isInventoryFocused && selectedID == item.id) {
            Divider()
            managementButton(item, browsers: browsers)
            Button("添加到排除列表") { store.preferences.addExclusions([item.path], in: .applications) }
            if removable { Button("预览移除…") { store.removeExtension(item) } }
        })
    }

    private func extensionDetails(_ item: ExtensionRecord, browsers: BrowserApplications) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                extensionSummary(item)
                extensionLocation(item)
                FlowRow(spacing: 8) {
                    managementButton(item, browsers: browsers).buttonStyle(WorkspaceButtonStyle(prominent: true))
                    if store.newestExtensionIDs.contains(item.id) {
                        Button("标记为已查看") { store.markExtensionsSeen([item]) }
                    }
                    if store.canRemoveExtension(item) {
                        Button("预览移除此项…") { store.removeExtension(item) }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
            }
            .padding(Theme.inspectorPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func extensionSummary(_ item: ExtensionRecord) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            InspectorHeading(title: item.name, subtitle: item.browser.map { _ in extensionSource(item) }) {
                Image(systemName: symbol(for: item))
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Theme.accentText)
                    .frame(width: 51, height: 51)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
            }
            WorkspaceRule()
            HStack(alignment: .top, spacing: 15) {
                extensionMetric("类别", value: item.kind.rawValue)
                if let enabled = item.browser?.enabled ?? item.localEnabled {
                    extensionMetric("状态", value: enabled ? "已启用" : "已停用", enabled: enabled)
                        .help(item.browser == nil ? "来自插件所在的资料库目录" : "来自浏览器个人资料中的偏好记录")
                }
                if showsSize(item) {
                    extensionMetric("占用空间", value: humanSize(item.size))
                }
            }
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.detailWash, in: RoundedRectangle(cornerRadius: 15))
    }

    private func extensionMetric(_ label: String, value: String, enabled: Bool? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.meta).foregroundStyle(Theme.inkSecondary)
            HStack(spacing: 5) {
                if let enabled {
                    Circle().fill(enabled ? Theme.success : Theme.inkTertiary)
                        .frame(width: 6, height: 6).accessibilityHidden(true)
                }
                Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Theme.inkPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func extensionLocation(_ item: ExtensionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("文件位置").font(Theme.sectionTitle).foregroundStyle(Theme.inkPrimary)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "folder").foregroundStyle(Theme.inkTertiary)
                    .accessibilityHidden(true)
                Text((item.path.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.inkSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                WorkspaceIconButton(title: "在访达中显示", symbol: "arrow.up.right.square") {
                    FileInspectionActions.reveal(item.path)
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.hairline, lineWidth: 1))
        }
    }

    private func symbol(for item: ExtensionRecord) -> String {
        item.kind == .installer ? "externaldrive" : "puzzlepiece.extension"
    }

    private func extensionSource(_ item: ExtensionRecord) -> String {
        guard let browser = item.browser else {
            return (item.path.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        }
        if browser.isLegacySafariArchive { return "Safari 旧版扩展" }
        return browser.context.isEmpty ? browser.product.rawValue : "\(browser.product.rawValue) · \(browser.context)"
    }

    private func showsSize(_ item: ExtensionRecord) -> Bool {
        item.browser?.product != .safari || (item.browser?.isLegacySafariArchive == true && item.size > 0)
    }

    @ViewBuilder private func managementButton(_ item: ExtensionRecord, browsers: BrowserApplications) -> some View {
        if let browser = item.browser, !browser.isLegacySafariArchive, let app = browsers[browser.product] {
            Button(browser.product == .safari ? "打开 Safari" : "在浏览器中管理") {
                openManagement(errorTitle: "无法打开浏览器") { try await browser.openManagement(at: app) }
            }
            .disabled(openingManagement)
            .help(managementHint(for: browser.product))
        } else if let pane = item.preferencePane {
            preferencePaneButton(pane)
        }
    }

    private func managementHint(for product: ExtensionRecord.Browser.Product) -> String {
        switch product {
        case .safari: return "在 Safari 的“设置 › 扩展”中管理"
        case .opera: return "在 Opera 的扩展页面中管理"
        case .chrome: return "在此个人资料中打开 Chrome 扩展页面"
        case .firefox: return "在此个人资料中打开 Firefox 扩展页面"
        }
    }

    private func preferencePaneButton(_ pane: ExtensionRecord.PreferencePane) -> some View {
        Button(Self.preferencePaneAction) {
            openManagement(errorTitle: "无法打开设置面板") { try await pane.openManagement() }
        }.disabled(openingManagement)
    }

    private func openManagement(errorTitle: String, _ open: @escaping @MainActor () async throws -> Void) {
        guard !openingManagement else { return }
        openingManagement = true
        Task {
            defer { openingManagement = false }
            do {
                try await open()
            } catch {
                managementFailure = .init(title: errorTitle, message: error.localizedDescription)
            }
        }
    }
}

extension ExtensionRecord.PreferencePane {
    @MainActor func openManagement() async throws {
        guard target.isCurrent else { throw ManagementError.paneChanged }
        let settings = URL(fileURLWithPath: "/System/Applications/System Settings.app", isDirectory: true)
        guard Bundle(url: settings)?.bundleIdentifier == "com.apple.systempreferences" else {
            throw ManagementError.settingsUnavailable
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.open([target.url], withApplicationAt: settings, configuration: configuration)
    }

    private enum ManagementError: LocalizedError {
        case paneChanged, settingsUnavailable

        var errorDescription: String? {
            switch self {
            case .paneChanged: return "设置面板文件已变更，请重新扫描。"
            case .settingsUnavailable: return "找不到 macOS 系统设置。"
            }
        }
    }
}

extension ExtensionRecord.Browser {
    @MainActor func openManagement(at app: URL) async throws {
        let workspace = NSWorkspace.shared
        if product == .firefox, let page {
            guard let profile, profile.isCurrent else { throw ManagementError.profileChanged }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.allowsRunningApplicationSubstitution = false
            configuration.createsNewApplicationInstance = true
            // Firefox remotes these arguments to the instance using the selected profile.
            configuration.arguments = ["--profile", profile.url.path, "--new-tab", page.absoluteString]
            _ = try await workspace.openApplication(at: app, configuration: configuration)
            return
        }
        if product == .chrome, let profile, page != nil {
            guard profile.isCurrent else { throw ManagementError.profileChanged }
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: product.bundleID)
                .contains { !$0.isTerminated && $0.bundleURL?.standardizedFileURL == app.standardizedFileURL }
            let alreadySelected = await Task.detached { Self.lastUsedChromeProfile(for: profile) }.value
            if !running || !alreadySelected {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.allowsRunningApplicationSubstitution = false
                // Chrome accepts the profile switch at startup and the internal page as a separate open-URL event.
                configuration.createsNewApplicationInstance = true
                configuration.arguments = ["--profile-directory=\(profile.url.lastPathComponent)",
                                           "--ignore-profile-directory-if-not-exists"]
                _ = try await workspace.openApplication(at: app, configuration: configuration)

                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(12))
                while !(await Task.detached { Self.lastUsedChromeProfile(for: profile) }.value) {
                    guard profile.isCurrent else { throw ManagementError.profileChanged }
                    guard clock.now < deadline else { throw ManagementError.profileNotActive }
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            guard profile.isCurrent else { throw ManagementError.profileChanged }
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        if let page {
            _ = try await workspace.open([page], withApplicationAt: app, configuration: configuration)
        } else {
            _ = try await workspace.openApplication(at: app, configuration: configuration)
        }
    }

    static func lastUsedChromeProfile(for profile: RemovalTarget) -> Bool {
        let path = profile.url.deletingLastPathComponent().appendingPathComponent("Local State")
        guard profile.isCurrent, let identity = FileIdentity(path), !identity.isDirectory,
              let data = try? Data(contentsOf: path),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profiles = state["profile"] as? [String: Any],
              FileIdentity(path) == identity else { return false }
        return profiles["last_used"] as? String == profile.url.lastPathComponent
    }

    private enum ManagementError: LocalizedError {
        case profileChanged, profileNotActive

        var errorDescription: String? {
            switch self {
            case .profileChanged: return "此浏览器个人资料已变更，请重新扫描。"
            case .profileNotActive: return "请在 Chrome 中切换到此个人资料，再打开扩展页面。"
            }
        }
    }
}
