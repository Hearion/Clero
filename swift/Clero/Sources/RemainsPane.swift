import SwiftUI

struct RemainsOrigin: Hashable {
    static let brokenAliases = "finder-aliases"
    let identifier: String
    let modified: Date?
    var sourceName: String? = nil
    var shortPreferenceSource: String? = nil

    private static let reverseDNS = try! NSRegularExpression(pattern: #"^[a-z]+(\.[a-z0-9-]+){2,}$"#)
    private static let shortPreference = try! NSRegularExpression(pattern: #"^[a-z]+\.[a-z0-9-]+$"#)
    private static let temporarySuffix = try! NSRegularExpression(pattern: #"^[A-Za-z0-9]{6}$"#)

    static func isServiceIdentifier(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return value == "io.sentry" || reverseDNS.firstMatch(in: value, range: range)?.range == range
    }

    static func isShortPreferenceIdentifier(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return shortPreference.firstMatch(in: value, range: range)?.range == range
    }

    static func shortPreferenceDomain(of identifier: String) -> String? {
        let domain = identifier.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
            .prefix(2).joined(separator: ".")
        return isShortPreferenceIdentifier(domain) ? domain : nil
    }

    static func preferenceVendor(of domain: String) -> String? {
        domain.split(separator: ".").last.map(String.init)
    }

    static func matchedShortPreferenceDomain(_ identifier: String, anchors: Set<String>,
                                             installed: Set<String>) -> String? {
        if installed.contains(identifier) { return nil }
        if anchors.contains(identifier) { return identifier }
        guard let vendor = preferenceVendor(of: identifier),
              !installed.contains(where: { preferenceVendor(of: $0) == vendor }) else { return nil }
        let matches = anchors.filter { preferenceVendor(of: $0) == vendor }
        return matches.count == 1 ? matches.first : nil
    }

    static func serviceAncestors(of identifier: String) -> [String] {
        var ancestors: [String] = []
        var parent = identifier
        while let separator = parent.lastIndex(of: ".") {
            parent.removeSubrange(separator...)
            guard isServiceIdentifier(parent) || isShortPreferenceIdentifier(parent) else { break }
            ancestors.append(parent)
        }
        return ancestors
    }

    static func isSharedIdentifier(_ id: String) -> Bool {
        let shared = ["com.apple", "systemgroup.com.apple", "group", "org.swift.swiftpm",
                      "com.hackemist.sdimagecache", "com.tencent.bugly"]
        return shared.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    static func installedOwner(of id: String) -> String? {
        switch id {
        case "com.electron.dockerdesktop": return "com.docker.docker"
        case "com.nektony.app-cleaner-sii": return "com.nektony.app-cleaner-siii"
        default: return nil
        }
    }

    /// Some vendors keep shared state under their bare name, outside any app's identifier: JetBrains' daemon and
    /// Toolbox write `jetbrains.*` preferences for every IDE. Such a domain belongs to the vendor while any of its
    /// apps (`com.<vendor>.*`) is installed; the daemon rewrites it right after it is removed anyway.
    static func installedVendorPrefix(of id: String) -> String? {
        let vendors = ["jetbrains"]
        guard let vendor = id.split(separator: ".").first.map(String.init), vendors.contains(vendor) else { return nil }
        return "com.\(vendor)."
    }

    static func namedLibraryIdentifier(folder: String, name: String) -> String? {
        switch (folder, name.lowercased()) {
        case ("Application Support", "chromium"): return "org.chromium.chromium"
        case ("Application Support", "cleanmymac x healthmonitor"), ("Logs", "cleanmymac x menu"):
            return "com.macpaw.cleanmymac4"
        default: return nil
        }
    }

    static func temporaryFileIdentifier(_ name: String, acceptsUnprefixed: Bool = false) -> String? {
        let basename = name.hasPrefix(".") ? name.dropFirst() : name[...]
        guard (name.hasPrefix(".") || acceptsUnprefixed), let separator = basename.lastIndex(of: "."),
              separator > basename.startIndex else { return nil }
        let suffix = String(name[name.index(after: separator)...])
        let range = NSRange(suffix.startIndex..., in: suffix)
        guard temporarySuffix.firstMatch(in: suffix, range: range)?.range == range else { return nil }
        return basename[..<separator].lowercased()
    }

    var domain: String {
        if let shortPreferenceSource { return shortPreferenceSource }
        if identifier == Self.brokenAliases { return identifier }
        if identifier == "io.sentry" || identifier.hasPrefix("io.sentry.") { return "io.sentry" }
        if identifier == "com.macpaw.cleanmymac4" { return identifier }
        return identifier.split(separator: ".").prefix(2).joined(separator: ".")
    }

    var displayName: String {
        switch domain {
        case Self.brokenAliases: return "损坏的别名"
        case "com.macpaw.cleanmymac4": return "CleanMyMac X"
        case "io.sentry": return "Sentry"
        default: break
        }
        let parts = domain.split(separator: ".")
        guard parts.count == 2, ["com", "org", "net", "io", "co"].contains(parts[0]) else {
            return domain
        }
        var vendor = parts[1]
        if let labels = sourceName?.split(separator: ".").prefix(2),
           labels.joined(separator: ".").lowercased() == domain,
           let spelledVendor = labels.last {
            vendor = spelledVendor
        }
        return vendor.prefix(1).uppercased() + vendor.dropFirst()
    }
}

enum RemainsFilter: String, CaseIterable, Identifiable {
    case all = "所有残留文件"
    case selected = "所选残留文件"

    var id: Self { self }
}

enum RemainsOrder: Equatable {
    case standard(SortMode)
    case newest

    var sort: SortMode {
        switch self {
        case .standard(let sort): return sort
        case .newest: return .sizeDesc
        }
    }

    var title: String {
        switch self {
        case .standard(let sort): return sort.rawValue
        case .newest: return "最新"
        }
    }
}

enum RemainsGrouping: String, CaseIterable, Identifiable {
    case unused = "未使用"
    case selected = "所选"

    var id: Self { self }
}

struct RemainsGroup: Identifiable {
    static let sortModes: [SortMode] = [.nameAsc, .nameDesc, .sizeDesc, .sizeAsc, .dateDesc, .dateAsc]
    static let kindOrder = ["应用程序支持", "缓存", "偏好设置", "日志", "窗口状态"]

    let id: String
    let name: String
    let files: [DepRecord]
    let size: Int64
    let modified: Date?
    private var hasDuplicateName = false

    var displayName: String { hasDuplicateName ? "\(name) (\(id))" : name }

    static func sourceID(_ file: DepRecord) -> String { file.remainsOrigin?.domain ?? file.id }

    private init(id: String, files: [DepRecord]) {
        self.id = id
        name = files.first?.remainsOrigin?.displayName ?? files.first?.name ?? id
        self.files = files.sorted { $0.path.path.localizedStandardCompare($1.path.path) == .orderedAscending }
        size = files.reduce(0) { $0 + $1.size }
        modified = files.compactMap { $0.remainsOrigin?.modified }.max()
    }

    static func visibleGroups(from files: [DepRecord], query: String, filter: RemainsFilter,
                              selected: Set<String>, sort: SortMode) -> [Self] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = Dictionary(grouping: files, by: sourceID).map { Self(id: $0.key, files: $0.value) }
        let nameCounts = groups.reduce(into: [String: Int]()) { counts, group in
            counts[group.name, default: 0] += 1
        }
        return groups
            .filter { group in
                if filter == .selected && !group.files.contains(where: { selected.contains($0.id) }) { return false }
                return search.isEmpty || group.name.localizedCaseInsensitiveContains(search)
            }
            .sorted { lhs, rhs in
                let leftDate = lhs.modified ?? .distantPast
                let rightDate = rhs.modified ?? .distantPast
                switch sort {
                case .sizeAsc where lhs.size != rhs.size: return lhs.size < rhs.size
                case .sizeDesc where lhs.size != rhs.size: return lhs.size > rhs.size
                case .dateAsc where leftDate != rightDate: return leftDate < rightDate
                case .dateDesc where leftDate != rightDate: return leftDate > rightDate
                default: break
                }
                let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
                if nameOrder == .orderedSame { return lhs.id < rhs.id }
                return nameOrder == (sort == .nameDesc ? .orderedDescending : .orderedAscending)
            }
            .map { group in
                var namedGroup = group
                namedGroup.hasDuplicateName = nameCounts[group.name, default: 0] > 1
                return namedGroup
            }
    }
}

struct RemainsSection: Identifiable {
    let title: String?
    var groups: [RemainsGroup]

    var id: String { title ?? "" }

    static func make(from groups: [RemainsGroup], order: RemainsOrder, grouping: RemainsGrouping?,
                     selected: Set<String>, newest: Set<String>, unusedAge: OrganizerUnusedAge,
                     now: Date = .now, calendar: Calendar = .current) -> [Self] {
        switch grouping {
        case .selected:
            return split(groups, first: "所选", second: "未选择") { group in
                group.files.contains { selected.contains($0.id) }
            }
        case .unused:
            return split(groups, first: "未使用", second: "其他") {
                unusedAge.matches($0.modified, asOf: now)
            }
        case nil:
            break
        }

        switch order {
        case .newest:
            let previous = groups.filter { !newest.contains($0.id) }
            let added = groups.filter { newest.contains($0.id) }
            return (added.isEmpty ? [] : [Self(title: "最新项目", groups: added)])
                + sections(previous) { fileSizeRangeTitle($0.size) }
        case .standard(.sizeAsc), .standard(.sizeDesc):
            return sections(groups) { fileSizeRangeTitle($0.size) }
        case .standard(.dateAsc), .standard(.dateDesc):
            return sections(groups) { fileDateRangeTitle($0.modified, now: now, calendar: calendar) }
        default:
            return groups.isEmpty ? [] : [Self(title: nil, groups: groups)]
        }
    }

    private static func split(_ groups: [RemainsGroup], first: String, second: String,
                              matching: (RemainsGroup) -> Bool) -> [Self] {
        var matchingGroups: [RemainsGroup] = []
        var otherGroups: [RemainsGroup] = []
        for group in groups {
            if matching(group) { matchingGroups.append(group) }
            else { otherGroups.append(group) }
        }
        return [Self(title: first, groups: matchingGroups), Self(title: second, groups: otherGroups)]
            .filter { !$0.groups.isEmpty }
    }

    private static func sections(_ groups: [RemainsGroup], titled title: (RemainsGroup) -> String) -> [Self] {
        var sections: [Self] = []
        for group in groups {
            let heading = title(group)
            if sections.last?.title == heading {
                sections[sections.count - 1].groups.append(group)
            } else {
                sections.append(Self(title: heading, groups: [group]))
            }
        }
        return sections
    }

}

struct RemainsPane: View {
    private static let modifiedFormat = Date.FormatStyle().year().month().day().locale(Locale(identifier: "zh-Hans"))
    @EnvironmentObject private var store: AppStore
    @State private var focusedGroup: String?
    @State private var collapsedSections = Set<String>()

    var body: some View {
        let sections = store.remainsSections
        let groups = sections.flatMap(\.groups)
        let inspected = groups.first(where: { $0.id == focusedGroup }) ?? groups.first
        // Remains are only known once every app is listed, so the first scan shows its shape instead of nothing.
        let firstScan = store.scanning && store.remains.isEmpty
        WorkspaceSplit {
            VStack(spacing: 0) {
                PaneBar(title: "残留来源", count: firstScan ? nil : groups.count.formatted()) { InventoryOptions(tab: .remains) }
                WorkspaceRule()
                if firstScan {
                    RemainsSkeleton()
                } else {
                    InventoryScroll(selection: focusedGroup) {
                        List(selection: $focusedGroup) {
                            ForEach(sections) { section in
                                if let title = section.title {
                                    Section {
                                        if !collapsedSections.contains(section.id) {
                                            ForEach(section.groups) { groupRow($0) }
                                        }
                                    } header: {
                                        sectionHeader(title, id: section.id)
                                    }
                                } else {
                                    ForEach(section.groups) { groupRow($0) }
                                }
                            }
                        }.listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
                    }
                }
            }
        } inspector: {
            VStack(spacing: 0) {
                PaneBar(title: "残留详情") {}
                WorkspaceRule()
                if firstScan {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.regular).padding(.bottom, 6)
                        Text("正在查找残留文件").font(Theme.sectionTitle)
                        Text(store.scanText).font(.callout).foregroundStyle(Theme.inkSecondary)
                            .contentTransition(.opacity).animation(.easeOut(duration: 0.2), value: store.scanText)
                        Text("Clero 会先列出已安装的应用，再找出不属于任何应用的文件，第一次通常需要十几秒。")
                            .font(Theme.meta).foregroundStyle(Theme.inkTertiary).multilineTextAlignment(.center)
                            .frame(maxWidth: 300).padding(.top, 4)
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let group = inspected {
                    groupDetails(group).selectionReveal(group.id)
                } else {
                    EmptyState(symbol: "tray", title: store.search.isEmpty ? "没有残留文件" : "没有匹配的残留文件",
                               message: store.search.isEmpty ? "已卸载应用留下的文件会显示在这里。" : "换一个搜索词试试。")
                }
                BottomBar(tab: .remains, remainsGroup: inspected)
            }
        }
        .onChange(of: groups.map(\.id)) { ids in
            if !ids.contains(where: { $0 == focusedGroup }) { focusedGroup = ids.first }
        }
        .onAppear { if focusedGroup == nil { focusedGroup = groups.first?.id } }
    }

    private func sectionHeader(_ title: String, id: String) -> some View {
        let collapsed = collapsedSections.contains(id)
        return Button {
            if collapsed { collapsedSections.remove(id) }
            else { collapsedSections.insert(id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .accessibilityHidden(true)
                Text(title)
                Spacer()
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(collapsed ? "已折叠" : "已展开")
    }

    private func groupRow(_ group: RemainsGroup) -> some View {
        let removable = group.files.filter(store.canRemoveRemains)
        return HStack(spacing: 10) {
            CheckBox(state: store.remainsSourceCheck(group, removable: removable),
                     label: "选择整个来源 \(group.displayName)", enabled: !removable.isEmpty) {
                store.toggleRemainsSource(group)
            }
            SourceBadge(name: group.displayName)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.displayName).lineLimit(1)
                if let date = group.modified {
                    Text(date.formatted(Self.modifiedFormat))
                        .font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(humanSize(group.size)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                Text("\(group.files.count) 个项目").font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
            }
        }
        .padding(.vertical, 4)
        .tag(group.id)
        .inventoryRow(selected: focusedGroup == group.id)
        .contextMenu {
            Button("将“\(group.displayName)”添加到排除列表") { store.excludeRemains(group) }
        }
    }

    private func groupDetails(_ group: RemainsGroup) -> some View {
        let byKind = Dictionary(grouping: group.files, by: \.kind)
        let kinds = RemainsGroup.kindOrder.filter { byKind[$0] != nil }
        let extra = byKind.keys.filter { !RemainsGroup.kindOrder.contains($0) }.sorted()
        let counts = group.files.reduce(into: FileCounts()) { $0.add($1.counts) }
        // Lazy: a cache folder's source can hold thousands of files, and only the visible rows need building.
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                InspectorHeading(title: group.displayName, subtitle: group.id) {
                    SourceBadge(name: group.displayName, side: 52)
                }
                InspectorMetrics(metrics: [
                    .init(value: humanSize(group.size), caption: "占用空间"),
                    .init(value: counts.total.formatted(), caption: "文件项目"),
                    .init(value: lastOpenedDescription(group.modified), caption: "最近修改"),
                ])
                HStack(spacing: 6) {
                    selectionButton(group.displayName, files: group.files)
                    Text("选择这个来源的全部文件").font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                    Spacer()
                }
                ForEach(kinds + extra, id: \.self) { kind in
                    if let files = byKind[kind] {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                selectionButton(kind, files: files)
                                Text(kind).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.inkTertiary)
                                    .accessibilityAddTraits(.isHeader)
                                Spacer()
                                Text(files.count.formatted()).font(Theme.meta).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                            }
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                                    if index > 0 { Divider() }
                                    if file.isDirectory && file.counts.total > 1 {
                                        DirectoryDisclosure(url: file.path, showsPaths: true) { fileRow(file) }
                                    } else {
                                        fileRow(file)
                                    }
                                }
                            }.padding(.leading, 8)
                        }
                    }
                }
            }
            .padding(Theme.inspectorPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(group.id)
    }

    private func selectionButton(_ name: String, files: [DepRecord]) -> some View {
        let removable = files.filter(store.canRemoveRemains)
        let selected = removable.filter { store.selectedDeps.contains($0.id) }
        let state: AppRemovalCheck = selected.isEmpty ? .none : selected.count == removable.count ? .all : .some
        return CheckBox(state: state, label: "选择\(name)", enabled: !removable.isEmpty) {
            store.setRemainsChecked(state != .all, files: removable)
        }
    }

    private func fileRow(_ file: DepRecord) -> some View {
        let selection = Binding(
            get: { store.selectedDeps.contains(file.id) },
            set: { store.setRemainsChecked($0, files: [file]) })
        let removable = store.canRemoveRemains(file)
        return HStack(spacing: 9) {
            CheckBox(isOn: selection, label: file.name, enabled: removable)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                Text((file.path.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(humanSize(file.size)).font(Theme.meta).monospacedDigit().foregroundStyle(Theme.inkTertiary)
        }
        .help(file.path.path)
        .modifier(FileInspectionRow(url: file.path, removal: removable ? selection : nil) {
            Divider()
            Button("添加到排除列表") {
                store.preferences.addExclusions([file.path], in: .applications)
            }
        })
    }
}

/// Placeholder rows shaped like source rows, shown while the first scan has nothing to list yet.
private struct RemainsSkeleton: View {
    private static let widths: [(CGFloat, CGFloat)] = [(118, 70), (86, 62), (140, 70), (102, 54), (74, 66), (128, 58),
                                                      (94, 70), (112, 62)]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.widths.indices, id: \.self) { index in
                let (name, size) = Self.widths[index]
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Theme.inset).frame(width: 16, height: 16)
                        .padding(3)
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.inset).frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 7) {
                        Capsule().fill(Theme.inset).frame(width: name, height: 9)
                        Capsule().fill(Theme.inset.opacity(0.7)).frame(width: 64, height: 7)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 7) {
                        Capsule().fill(Theme.inset).frame(width: size, height: 9)
                        Capsule().fill(Theme.inset.opacity(0.7)).frame(width: 44, height: 7)
                    }
                }
                .padding(.horizontal, 14).frame(height: 52)
                // Fades toward the bottom, so it reads as "more coming" rather than as a list of blanks.
                .opacity(1 - Double(index) / Double(Self.widths.count) * 0.85)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在查找残留文件")
    }
}
