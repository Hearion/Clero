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
    @State private var collapsed = Set<String>()
    @State private var managementFailure: ManagementFailure?
    @State private var openingManagement = false

    var body: some View {
        let visible = store.visibleExtensions
        let groups = Dictionary(grouping: visible, by: \.kind)
        let sections = store.extensionSections
        HSplitView {
            List {
                categoryRow("全部类别", kind: nil, items: visible)
                ForEach(ExtensionKind.allCases) { kind in
                    categoryRow(kind.rawValue, kind: kind, items: groups[kind, default: []])
                }
            }
            .listStyle(.inset)
            .frame(minWidth: 218, idealWidth: 238, maxWidth: 295)
            VStack(spacing: 0) {
                HStack {
                    Text(store.extensionCategory?.rawValue ?? "全部类别").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(sections.reduce(0) { $0 + $1.items.count }) 个项目")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 14).frame(height: 34)
                Divider()
                if sections.isEmpty {
                    Text("没有匹配的扩展").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(sections) { section in
                            if let title = section.title {
                                Section {
                                    if !collapsed.contains(title) { ForEach(section.items) { extensionRow($0) } }
                                } header: {
                                    sectionHeader(title)
                                }
                            } else {
                                ForEach(section.items) { extensionRow($0) }
                            }
                        }
                    }.listStyle(.inset)
                }
            }.frame(minWidth: 360)
        }
        .alert(managementFailure?.title ?? "", isPresented: Binding(
            get: { managementFailure != nil }, set: { if !$0 { managementFailure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(managementFailure?.message ?? "")
        }
    }

    private func categoryRow(_ title: String, kind: ExtensionKind?, items: [ExtensionRecord]) -> some View {
        let active = store.extensionCategory == kind
        let selected = items.filter { store.selectedExtensionIDs.contains($0.id) }.count
        let newest = items.filter { store.newestExtensionIDs.contains($0.id) }.count
        let size = items.reduce(0) { $0 + $1.size }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                store.extensionCategory = kind
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 7) {
                        Text(items.isEmpty ? "无项目" : "\(items.count) 个项目")
                        if size > 0 { Text(humanSize(size)) }
                    }.font(.caption).foregroundStyle(.secondary)
                    if selected > 0 { Text("已选 \(selected)").font(.caption).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(active ? [.isSelected] : [])
            if newest > 0 {
                Button("新增 \(newest)") { store.markExtensionsSeen(items) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("将此分类的新增项目标为已查看")
                    .accessibilityLabel("将\(title)的 \(newest) 个新增项目标为已查看")
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(alignment: .center) {
            RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentColor.opacity(0.17) : .clear)
        }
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

    private func extensionRow(_ item: ExtensionRecord) -> some View {
        let selection = Binding(get: { store.selectedExtensionIDs.contains(item.id) },
                                set: { store.setExtensionsChecked($0, items: [item]) })
        let removable = store.canRemoveExtension(item)
        let isLegacySafari = item.browser?.isLegacySafariArchive == true
        let showsSize = item.browser?.product != .safari || (isLegacySafari && item.size > 0)
        let title = store.extensionSort == .kind ? item.name : item.displayName
        let subtitle = item.browser.map { browser in
            if isLegacySafari { return "Safari · 旧版扩展" }
            return browser.context.isEmpty ? browser.product.rawValue : "\(browser.product.rawValue) · \(browser.context)"
        } ?? item.path.deletingLastPathComponent().path
        return HStack(spacing: 10) {
            if removable {
                Toggle(item.name, isOn: selection).labelsHidden().toggleStyle(.checkbox)
                    .accessibilityLabel("选择\(item.name)")
            }
            Image(systemName: item.kind == .installer ? "externaldrive" : "puzzlepiece.extension")
                .foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(title).lineLimit(1)
                    if store.newestExtensionIDs.contains(item.id) {
                        Button("新增") { store.markExtensionsSeen([item]) }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .help("将此项目标为已查看")
                            .accessibilityLabel("将\(item.name)标为已查看")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let enabled = item.browser?.enabled ?? item.localEnabled {
                Text(enabled ? "已启用" : "已停用").font(.caption).foregroundStyle(.secondary)
                    .help(item.browser == nil ? "按插件所在的资料库目录显示" : "按浏览器个人资料中的偏好记录显示")
            }
            Text(showsSize ? humanSize(item.size) : "—").font(.caption)
            if let browser = item.browser, !isLegacySafari,
               let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.product.bundleID) {
                Button(browser.product == .safari ? "打开 Safari" : "在浏览器中管理") {
                    openManagement(errorTitle: "无法打开浏览器") { try await browser.openManagement(at: app) }
                }
                    .buttonStyle(.borderless)
                    .disabled(openingManagement)
                    .help(managementHint(for: browser.product))
            } else if let pane = item.preferencePane {
                preferencePaneButton(pane).buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 5)
        .help(item.path.path)
        .modifier(FileInspectionRow(url: item.browser?.containingApp ?? item.path, removal: removable ? selection : nil) {
            Divider()
            if let pane = item.preferencePane { preferencePaneButton(pane) }
            Button("添加到排除列表") { store.preferences.addExclusions([item.path], in: .applications) }
            if removable {
                Button(isLegacySafari ? "预览移除扩展文件…" : "预览移除…") { store.removeExtension(item) }
            }
        })
    }

    private func managementHint(for product: ExtensionRecord.Browser.Product) -> String {
        switch product {
        case .safari: return "在 Safari 的「设置 › 扩展」中管理"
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
