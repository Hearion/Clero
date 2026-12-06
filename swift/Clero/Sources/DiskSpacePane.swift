import AppKit
import SwiftUI

struct DiskSpacePane: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var space: DiskSpaceStore
    /// The breakdown row whose subfolders the list shows instead of the home folder's.
    @State private var openedFolder: String?
    /// The selected breakdown row. The large-file list narrows to the files inside it.
    @State private var focusedFolder: String?

    /// Rows of one level beyond this many are folded into a closing line: a folder of downloads can hold thousands.
    private static let childLimit = 80

    private var opened: DiskFolderEntry? {
        guard let openedFolder else { return nil }
        return space.folders.first { $0.id == openedFolder && !$0.children.isEmpty }
    }

    private var focused: DiskFolderEntry? {
        guard let focusedFolder else { return nil }
        if let folder = space.folders.first(where: { $0.id == focusedFolder }) { return folder }
        return opened?.children.first { $0.id == focusedFolder }
    }

    var body: some View {
        let opened = self.opened
        let scope = focused
        let files = space.files(matching: store.search, in: scope)
        WorkspaceSplit {
            VStack(spacing: 0) {
                PaneBar(title: space.volumeName) {
                    if let volume = space.volume {
                        Text("共 \(humanSize(volume.total))").font(.system(size: 11.5)).monospacedDigit()
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }
                WorkspaceRule()
                DiskVolumeSummary(space: space)
                if space.limitedAccess { accessNotice }
                WorkspaceRule()
                levelBar(opened)
                WorkspaceRule()
                if !space.hasListed {
                    if space.scanning {
                        DiskProgressLine(text: "正在读取主目录…")
                    } else {
                        Spacer()
                    }
                } else {
                    folderList(opened)
                }
                if space.scanning {
                    DiskScanStatus(activity: space.activity, done: space.measuredCount, total: space.folders.count) {
                        space.cancel()
                    }
                } else if space.wasCancelled {
                    WorkspaceFooter {
                        Label("扫描已取消，结果不完整", systemImage: "exclamationmark.circle")
                            .font(.system(size: 12)).foregroundStyle(Theme.cautionText).lineLimit(1)
                        Spacer(minLength: 0)
                        Button("重新扫描") { space.scan() }.buttonStyle(WorkspaceButtonStyle())
                    }
                }
            }
        } inspector: {
            VStack(spacing: 0) {
                PaneBar(title: "大文件", count: space.hasListed ? files.count.formatted() : nil) {
                    WorkspaceSegmented(selection: $space.threshold,
                                       options: DiskLargeFileThreshold.allCases.map { ($0, $0.title) }, label: "大文件下限")
                        .help("只列出不小于这个大小的文件")
                    fileOptions
                }
                WorkspaceRule()
                if let scope { scopeStrip(scope) }
                if files.isEmpty {
                    emptyFiles(scoped: scope != nil)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                                if index > 0 { Divider().padding(.leading, 78) }
                                DiskLargeFileRow(file: file, space: space)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .background(Theme.surface)
                }
                footer
            }
        }
        .onAppear {
            if !space.hasListed && !space.scanning && !space.wasCancelled { space.scan() }
        }
    }

    // MARK: Breakdown

    private var accessNotice: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "lock").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.caution)
                .accessibilityHidden(true)
            Text("没有完全磁盘访问权限，部分文件夹读不到。")
                .font(.system(size: 11.5)).foregroundStyle(Theme.cautionText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("检查权限", action: store.openDiskAccessSettings).buttonStyle(ChipButtonStyle())
        }
        .padding(.horizontal, 15).padding(.vertical, 8)
        .background(Theme.cautionSoft)
    }

    /// Which level the list shows, its size, and the way back up.
    private func levelBar(_ opened: DiskFolderEntry?) -> some View {
        HStack(spacing: 6) {
            if let opened {
                Button {
                    focusedFolder = opened.id
                    openedFolder = nil
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                        Text("主目录")
                    }
                    .foregroundStyle(Theme.accentText).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("返回主目录")
                Text("/").foregroundStyle(Theme.inkTertiary)
                Text(opened.name).foregroundStyle(Theme.inkPrimary).lineLimit(1).truncationMode(.middle)
            } else {
                Text("主目录与应用程序").foregroundStyle(Theme.inkSecondary)
            }
            Spacer(minLength: 6)
            if let opened {
                Text(humanSize(opened.size)).monospacedDigit().foregroundStyle(Theme.inkTertiary)
            } else if space.hasListed {
                Text(space.scanning ? "统计中" : humanSize(space.homeSize + space.applicationsSize))
                    .monospacedDigit().foregroundStyle(Theme.inkTertiary)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 15).frame(height: 34)
        .background(Theme.surface)
    }

    private func folderList(_ opened: DiskFolderEntry?) -> some View {
        let all = opened?.children ?? space.folders
        let rows = Array(all.prefix(Self.childLimit))
        let rest = all.dropFirst(Self.childLimit)
        let largest = rows.map(\.size).max() ?? 0
        return List(selection: $focusedFolder) {
            ForEach(rows) { folderRow($0, largest: largest, opens: opened == nil) }
            if !rest.isEmpty {
                Text("另有 \(rest.count.formatted()) 个较小的项目，共 \(humanSize(rest.reduce(0) { $0 + $1.size }))")
                    .font(.caption).foregroundStyle(Theme.inkTertiary)
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
        .id(opened?.id ?? "home")
    }

    private func folderRow(_ folder: DiskFolderEntry, largest: Int64, opens: Bool) -> some View {
        let canOpen = opens && !folder.children.isEmpty
        return HStack(spacing: 10) {
            DiskFolderIcon(folder: folder)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name).lineLimit(1).truncationMode(.middle)
                Text(caption(folder)).font(.caption).lineLimit(1)
                    .foregroundStyle(folder.state == .unreadable || folder.blocked > 0 ? Theme.cautionText : Theme.inkTertiary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 6) {
                switch folder.state {
                case .unreadable:
                    Text("—").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.inkTertiary)
                case .pending where folder.size == 0:
                    if space.scanning { ProgressView().controlSize(.mini) }
                    else { Text("—").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.inkTertiary) }
                default:
                    Text(humanSize(folder.size)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(folder.isMeasured ? Theme.inkPrimary : Theme.inkTertiary)
                        .contentTransition(.numericText())
                    DiskMeter(size: folder.size, largest: largest).opacity(folder.isMeasured ? 1 : 0.45)
                }
            }
            .frame(width: 74, alignment: .trailing)
            if opens {
                Button { open(folder) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.inkTertiary)
                        .frame(width: 18, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(canOpen ? 1 : 0).disabled(!canOpen)
                .accessibilityLabel("查看 \(folder.name) 里的文件夹")
                .help("查看里面的文件夹")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count: 2).onEnded { if canOpen { open(folder) } })
        .tag(folder.id)
        .inventoryRow(selected: focusedFolder == folder.id)
        .animation(.easeOut(duration: 0.2), value: folder.state)
        .help(folder.url.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? folder.name)
        .contextMenu {
            if canOpen { Button("查看里面的文件夹") { open(folder) } }
            if let url = folder.url { Button("在访达中显示") { FileInspectionActions.reveal(url) } }
            if focusedFolder == folder.id { Button("显示全部大文件") { focusedFolder = nil } }
        }
    }

    private func open(_ folder: DiskFolderEntry) {
        // The opened folder stays the scope of the large-file list until one of its subfolders is picked.
        focusedFolder = folder.id
        openedFolder = folder.id
    }

    private func caption(_ folder: DiskFolderEntry) -> String {
        switch folder.state {
        case .unreadable: return "无权限读取"
        case .pending:
            if !space.scanning { return "未统计" }
            return folder.size > 0 ? "正在更新…" : "正在统计…"
        case .measured:
            if folder.blocked > 0 { return "有 \(folder.blocked.formatted()) 个文件夹无权限读取" }
            switch folder.kind {
            case .hidden: return "\(folder.children.count.formatted()) 个以 . 开头的文件夹"
            case .files: return "\(folder.items.formatted()) 个文件"
            default: return folder.items == 0 ? "空" : "\(folder.items.formatted()) 个项目"
            }
        }
    }

    // MARK: Large files

    private var fileOptions: some View {
        HStack(spacing: 7) {
            Menu {
                option("全部类型", selected: space.kindFilter == nil) { space.kindFilter = nil }
                Divider()
                ForEach(space.listedKinds) { kind in
                    option(kind.title, selected: space.kindFilter == kind) { space.kindFilter = kind }
                }
            } label: { Image(systemName: "line.3.horizontal.decrease") }
            .accessibilityLabel("文件类型筛选").help(space.kindFilter?.title ?? "全部类型")
            Menu {
                ForEach(DiskFileSort.allCases) { mode in
                    option(mode.rawValue, selected: space.sort == mode) { space.sort = mode }
                }
            } label: { Image(systemName: "arrow.up.arrow.down") }
            .accessibilityLabel("排序").help(space.sort.rawValue)
        }
        .controlSize(.small)
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    private func scopeStrip(_ folder: DiskFolderEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.accentText)
                .accessibilityHidden(true)
            Text("只显示“\(folder.name)”里的大文件").font(.system(size: 12)).foregroundStyle(Theme.accentSoftText)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button("显示全部") { focusedFolder = nil }.buttonStyle(ChipButtonStyle())
        }
        .padding(.horizontal, 15).frame(height: 36)
        .background(Theme.accentSoft)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 0.5) }
    }

    @ViewBuilder private func emptyFiles(scoped: Bool) -> some View {
        if space.scanning {
            DiskProgressLine(text: space.hasListed ? "正在查找大文件…" : "正在读取主目录…")
        } else if !space.hasListed {
            EmptyState(symbol: "internaldrive", title: "还没有扫描", message: "扫描主目录后，占用分布和大文件会显示在这里。") {
                Button("开始扫描") { space.scan() }.buttonStyle(WorkspaceButtonStyle(prominent: true))
            }
        } else if !store.search.isEmpty || space.kindFilter != nil || scoped {
            EmptyState(symbol: "internaldrive", title: "没有匹配的大文件",
                       message: "换一个搜索词、文件类型或文件夹试试，或把下限调低。")
        } else {
            EmptyState(symbol: "internaldrive", title: "没有超过 \(space.threshold.title) 的文件",
                       message: "主目录里没有这么大的文件。可以把下限调低再看看。")
        }
    }

    private var footer: some View {
        let count = space.selectedFiles.count
        return WorkspaceFooter {
            if count > 0 {
                Button("清除选择") { space.clearSelection() }
                Text("已选 \(count) 项，共 \(humanSize(space.selectedSize))")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.accentSoftText).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Theme.accentSoft, in: Capsule())
            } else {
                Text("逐个勾选要移除的文件，它们会移到废纸篓").font(.system(size: 12))
                    .foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { store.removeSelected() } label: { Label("预览移除…", systemImage: "trash") }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(count == 0)
                .help("先预览要移除的文件，再确认")
        }
    }
}

// MARK: - Volume

/// The startup volume as one bar: what the home folder and the applications take, the rest of what is used,
/// what macOS can purge on its own, and what is free.
private struct DiskVolumeSummary: View {
    @ObservedObject var space: DiskSpaceStore

    private struct Part: Identifiable {
        let id: String
        let title: String
        let size: Int64
        let color: Color
        var note: String? = nil
    }

    private func parts(_ volume: DiskVolumeUsage) -> [Part] {
        // Purgeable files can lie in the home folder too, so the measured parts are capped at what is used.
        let home = min(space.homeSize, volume.used)
        let applications = min(space.applicationsSize, volume.used - home)
        let rest = volume.used - home - applications
        return [
            Part(id: "home", title: "主目录", size: home, color: Theme.Storage.bundle.color,
                 note: "你的主目录里所有文件夹的占用，随扫描逐步补全"),
            Part(id: "apps", title: "应用程序", size: applications, color: Theme.Storage.copies.color),
            Part(id: "rest", title: space.hasListed && !space.scanning ? "系统与其他" : "其他已用", size: rest,
                 color: Theme.Storage.other.color, note: "macOS、其他用户以及主目录之外的文件"),
            Part(id: "purgeable", title: "可清除", size: volume.purgeable, color: Theme.meterOptional,
                 note: "本地快照、可重新下载的 iCloud 文件和缓存，空间不够时 macOS 会自动释放"),
            Part(id: "free", title: "可用", size: volume.available, color: Theme.meterTrack),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let volume = space.volume {
                let parts = parts(volume)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(humanSize(volume.available)).font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                        .monospacedDigit().contentTransition(.numericText())
                    Text("可用").font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                    Spacer(minLength: 6)
                    Text("已用 \(humanSize(volume.used))").font(.system(size: 11.5)).monospacedDigit()
                        .foregroundStyle(Theme.inkTertiary)
                }
                bar(parts.filter { $0.size > 0 }, total: volume.total)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 5) {
                    ForEach(parts) { part in
                        HStack(spacing: 5) {
                            Circle().fill(part.color).frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: part.id == "free" ? 1 : 0))
                            Text(part.title).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                            Text(humanSize(part.size)).monospacedDigit().foregroundStyle(Theme.inkTertiary).lineLimit(1)
                                .contentTransition(.numericText())
                        }
                        .font(.system(size: 11))
                        .help(part.note ?? part.title)
                        .accessibilityElement(children: .combine)
                    }
                }
            } else {
                Capsule().fill(Theme.inset).frame(height: 12)
                Text(space.scanning ? "正在读取启动磁盘…" : "无法读取启动磁盘的容量")
                    .font(.caption).foregroundStyle(Theme.inkTertiary)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.25), value: space.homeSize)
    }

    private func bar(_ parts: [Part], total: Int64) -> some View {
        GeometryReader { geometry in
            let gaps = CGFloat(max(0, parts.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(parts) { part in
                    Rectangle().fill(part.color)
                        .frame(width: max(3, (geometry.size.width - gaps) * CGFloat(part.size) / CGFloat(max(1, total))))
                }
            }
            .frame(width: geometry.size.width, alignment: .leading)
            .clipShape(Capsule())
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

// MARK: - Rows

/// One large file: a checkbox that is only ever set by hand, what the file is and where, and its two actions.
private struct DiskLargeFileRow: View {
    let file: DiskLargeFile
    @ObservedObject var space: DiskSpaceStore
    @State private var hovering = false
    @State private var showsPreview = false

    private static let dateFormat = Date.FormatStyle(date: .numeric, time: .omitted).locale(Locale(identifier: "zh-Hans"))

    private var location: String {
        (file.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private var tooltip: String {
        var lines = [file.url.path]
        if let opened = file.opened { lines.append("最后打开：\(opened.formatted(Self.dateFormat))") }
        if let modified = file.modified { lines.append("最后修改：\(modified.formatted(Self.dateFormat))") }
        if file.isPackage { lines.append("这是一个整体，里面有 \(file.items.formatted()) 个项目") }
        if file.inCloud { lines.append("在云盘里：移到废纸篓后，云端和其他设备上也会删除") }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let selection = Binding(get: { space.isSelected(file) }, set: { space.setSelected($0, file: file) })
        HStack(spacing: 10) {
            CheckBox(isOn: selection, label: "选择 \(file.name)")
            Image(nsImage: WorkspaceIcons.file(file.url)).resizable().interpolation(.high)
                .frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    DiskKindBadge(symbol: file.kind.symbol, title: file.kind.title)
                    if file.inCloud { DiskKindBadge(symbol: "icloud", title: "云盘", caution: true) }
                    Text(location).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                WorkspaceIconButton(title: "快速查看", symbol: "eye") { showsPreview = true }
                    .popover(isPresented: $showsPreview) {
                        FileQuickLookView(url: file.url).frame(width: 430, height: 330)
                    }
                WorkspaceIconButton(title: "在访达中显示", symbol: "folder") { FileInspectionActions.reveal(file.url) }
            }
            .opacity(hovering || showsPreview ? 1 : 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text(humanSize(file.size)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                Text(lastOpenedDescription(file.lastUsed)).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1)
            }
            .frame(width: 78, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(selection.wrappedValue ? Theme.accentSoft.opacity(0.6) : Color.clear)
        .onHover { hovering = $0 }
        .help(tooltip)
        .modifier(FileInspectionRow(url: file.url, removal: selection) { EmptyView() })
    }
}

private struct DiskKindBadge: View {
    let symbol: String
    let title: String
    var caution = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9, weight: .medium)).accessibilityHidden(true)
            Text(title).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(caution ? Theme.cautionText : Theme.inkSecondary)
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .background(caution ? Theme.cautionSoft : Theme.inset, in: Capsule())
        .fixedSize()
    }
}

private struct DiskFolderIcon: View {
    let folder: DiskFolderEntry

    var body: some View {
        switch folder.kind {
        case .hidden: InspectorGlyph(symbol: "eye.slash", size: 30)
        case .files: InspectorGlyph(symbol: "doc.on.doc", size: 30)
        case .trash: InspectorGlyph(symbol: "trash", size: 30)
        case .folder, .applications:
            if let url = folder.url {
                Image(nsImage: WorkspaceIcons.file(url)).resizable().interpolation(.high)
                    .frame(width: 30, height: 30).accessibilityHidden(true)
            } else {
                InspectorGlyph(symbol: "folder", size: 30)
            }
        }
    }
}

/// A folder's size next to the largest one in the list.
private struct DiskMeter: View {
    let size: Int64
    let largest: Int64

    private static let width: CGFloat = 64

    var body: some View {
        let length = largest > 0 && size > 0 ? max(4, Self.width * CGFloat(size) / CGFloat(largest)) : 0
        Capsule().fill(Theme.meterTrack)
            .overlay(alignment: .leading) { Capsule().fill(Theme.meterSessions).frame(width: length) }
            .frame(width: Self.width, height: 5)
            .accessibilityHidden(true)
    }
}

private struct DiskProgressLine: View {
    let text: String

    var body: some View {
        VStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(Theme.inkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The running scan: how far it is, a count that keeps moving while a big folder is walked, and the way to stop.
private struct DiskScanStatus: View {
    @ObservedObject var activity: DiskScanActivity
    let done: Int
    let total: Int
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            ProgressView(value: Double(done), total: Double(max(1, total)))
                .progressViewStyle(.linear).controlSize(.small).tint(Theme.accent)
                .padding(.horizontal, 15).padding(.top, 9)
                .accessibilityLabel("扫描进度")
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(total > 0 ? "已完成 \(done)/\(total) 个文件夹，检查了 \(activity.items.formatted()) 个项目"
                                   : "正在读取主目录…")
                        .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Theme.inkSecondary).lineLimit(1)
                    Text(activity.path.isEmpty ? " " : (activity.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button("取消", action: cancel).buttonStyle(WorkspaceButtonStyle())
                    .help("停止扫描，保留已经统计的部分")
            }
            .padding(.horizontal, 15).padding(.vertical, 8)
        }
        .background(Theme.toolbar)
    }
}
