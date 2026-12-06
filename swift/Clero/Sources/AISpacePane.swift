import AppKit
import SwiftUI

extension AISafety {
    var tint: Color {
        switch self {
        case .safe: return Theme.meterReclaim
        case .optional: return Theme.meterOptional
        case .sensitive: return Theme.meterSessions
        case .unknown: return Theme.meterUnknown
        case .protected: return Theme.meterKept
        }
    }

    /// One sentence under the group heading: what removing these costs.
    var explanation: String {
        switch self {
        case .safe: return "日志、缓存和旧版本，需要时会自动重新生成。"
        case .optional: return "删掉会失去一些便利，比如回退记录、输入历史，或需要重新下载。"
        case .sensitive: return "删除后无法在工具里继续这些会话。最近 24 小时内的会话不会列入。"
        case .unknown: return "Clero 还不认识这些内容，只显示占用，不提供清理。"
        case .protected: return "设置、登录凭证、技能和插件，Clero 不会清理。"
        }
    }
}

struct AISpacePane: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var space: AISpaceStore
    @State private var focusedEntry: String?

    private struct Section: Identifiable {
        let id: String
        let title: String
        let entries: [AISpaceEntry]

        var size: Int64 { entries.reduce(0) { $0 + $1.size } }
        var isMeasuring: Bool { entries.contains { !$0.isMeasured } }
    }

    private var sections: [Section] {
        let report = space.report
        let query = store.search.trimmingCharacters(in: .whitespaces)
        func matching(_ entries: [AISpaceEntry]) -> [AISpaceEntry] {
            guard !query.isEmpty else { return entries }
            return entries.filter { entry in
                entry.name.localizedCaseInsensitiveContains(query) ||
                    entry.leaves.contains { $0.title.localizedCaseInsensitiveContains(query) }
            }
        }
        return [
            Section(id: "tools", title: "AI 工具", entries: matching(report.tools)),
            Section(id: "models", title: "本地模型", entries: matching(report.models)),
            Section(id: "caches", title: "开发缓存", entries: matching(report.caches)),
        ].filter { !$0.entries.isEmpty }
    }

    var body: some View {
        let sections = self.sections
        let entries = sections.flatMap(\.entries)
        let inspected = entries.first(where: { $0.id == focusedEntry }) ?? entries.first
        let largest = entries.map(\.size).max() ?? 0
        WorkspaceSplit {
            VStack(spacing: 0) {
                PaneBar(title: "占用来源", count: space.hasDiscovered ? entries.count.formatted() : nil) {}
                WorkspaceRule()
                if !space.hasDiscovered {
                    ProgressLine(text: "正在查找 AI 工具、本地模型和开发缓存…")
                } else {
                    InventoryScroll(selection: focusedEntry) {
                        List(selection: $focusedEntry) {
                            ForEach(sections) { section in
                                SwiftUI.Section {
                                    ForEach(section.entries) { entryRow($0, largest: largest) }
                                } header: {
                                    sectionHeader(section)
                                }
                            }
                        }.listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
                    }
                }
            }
        } inspector: {
            VStack(spacing: 0) {
                PaneBar(title: "占用详情") {}
                WorkspaceRule()
                if let entry = inspected {
                    AISpaceDetails(entry: entry, space: space).id(entry.id).selectionReveal(entry.id)
                } else if space.hasDiscovered {
                    EmptyState(symbol: "cpu", title: store.search.isEmpty ? "没有找到 AI 工具或开发缓存" : "没有匹配的来源",
                               message: store.search.isEmpty
                                   ? "装了 Claude Code、Codex、Ollama，或用过 npm、Xcode 等开发工具后，它们的占用会显示在这里。"
                                   : "换一个搜索词试试。")
                } else {
                    Spacer()
                }
                footer
            }
        }
        .onChange(of: entries.map(\.id)) { ids in
            if !ids.contains(where: { $0 == focusedEntry }) { focusedEntry = ids.first }
        }
        .sheet(item: Binding(get: { space.quitRequest },
                             set: { if $0 == nil && space.quittingNames.isEmpty { space.quitRequest = nil } })) { request in
            AISpaceQuitSheet(request: request, space: space)
                .tint(Theme.accent).noFocusRing()
        }
        .onAppear {
            if focusedEntry == nil { focusedEntry = entries.first?.id }
            if !space.hasDiscovered && !space.scanning { space.scan() }
        }
    }

    // MARK: Inventory

    private func sectionHeader(_ section: Section) -> some View {
        HStack {
            Text(section.title)
            Spacer()
            if section.isMeasuring {
                Text("统计中").foregroundStyle(Theme.inkTertiary)
            } else {
                Text(humanSize(section.size)).monospacedDigit().foregroundStyle(Theme.inkTertiary)
            }
        }
    }

    private func entryRow(_ entry: AISpaceEntry, largest: Int64) -> some View {
        let leaves = entry.selectableLeaves
        return HStack(spacing: 10) {
            CheckBox(state: space.check(for: leaves), label: "选择 \(entry.name) 的全部可清理项目",
                     enabled: entry.isMeasured && !leaves.isEmpty) {
                space.setSelected(space.check(for: leaves) != .all, leaves: leaves)
            }
            AISpaceIcon(entry: entry, side: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).lineLimit(1)
                HStack(spacing: 5) {
                    if entry.running { RunningBadge() }
                    Text(rowCaption(entry)).font(.caption).foregroundStyle(Theme.inkTertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 6) {
                if entry.isMeasured || entry.size > 0 {
                    Text(humanSize(entry.size)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(entry.isMeasured ? Theme.inkPrimary : Theme.inkTertiary)
                        .contentTransition(.numericText())
                    SizeMeter(size: entry.size, removable: entry.removableSize, largest: largest)
                        .opacity(entry.isMeasured ? 1 : 0.45)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .tag(entry.id)
        .inventoryRow(selected: focusedEntry == entry.id)
        .animation(.easeOut(duration: 0.2), value: entry.isMeasured)
        .contextMenu {
            Button("在访达中显示") { FileInspectionActions.reveal(entry.path) }
        }
    }

    private func rowCaption(_ entry: AISpaceEntry) -> String {
        guard entry.isMeasured else { return entry.size > 0 ? "正在更新…" : "正在统计…" }
        return entry.removableSize > 0 ? "可清理 \(humanSize(entry.removableSize))" : "没有可清理的项目"
    }

    // MARK: Footer

    private var footer: some View {
        let count = space.selection.count
        return WorkspaceFooter {
            Button("选择可放心清理的项目") { space.selectSafe() }
                .disabled(!space.hasSafeLeaves)
                .help("勾选日志、缓存等会自动重新生成的项目")
            if count > 0 {
                Button("清除选择") { space.clearSelection() }
                Text("已选 \(count) 项，可释放 \(humanSize(space.selectedSize))")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.accentSoftText).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Theme.accentSoft, in: Capsule())
            }
            Spacer(minLength: 0)
            if !space.quittingNames.isEmpty {
                ProgressView().controlSize(.small)
                Text("正在退出 \(space.quittingNames.joined(separator: "、"))…")
                    .font(.system(size: 12)).foregroundStyle(Theme.inkSecondary).lineLimit(1)
            }
            Button { store.removeSelected() } label: { Label("预览移除…", systemImage: "trash") }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(!space.selectionReady || !space.quittingNames.isEmpty)
                .help(count > 0 && !space.selectionReady ? "勾选的来源正在重新统计，完成后就能移除" : "先预览要移除的项目，再确认")
        }
    }
}

// MARK: - Inspector

private struct AISpaceDetails: View {
    let entry: AISpaceEntry
    @ObservedObject var space: AISpaceStore
    @State private var collapsed: Set<AISafety> = [.unknown, .protected]

    private var groups: [(safety: AISafety, leaves: [AISpaceLeaf])] {
        let bySafety = Dictionary(grouping: entry.leaves, by: \.safety)
        return AISafety.allCases.compactMap { safety in bySafety[safety].map { (safety, $0) } }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heading
                    if entry.leaves.isEmpty && !entry.isMeasured {
                        ProgressLine(text: "正在统计 \(entry.name) 的占用…").frame(height: 160)
                    } else {
                        InspectorMetrics(metrics: [
                            .init(value: humanSize(entry.removableSize), caption: "可清理"),
                            .init(value: humanSize(entry.size), caption: "共占用"),
                            .init(value: lastOpenedDescription(entry.leaves.compactMap(\.modified).max()), caption: "最近修改"),
                        ])
                        composition(proxy)
                        if entry.running { runningNotice }
                        ForEach(groups, id: \.safety) { group in
                            section(group.safety, leaves: group.leaves).id(group.safety)
                        }
                    }
                }
                .padding(Theme.inspectorPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var heading: some View {
        HStack(alignment: .center, spacing: 13) {
            AISpaceIcon(entry: entry, side: 52)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(entry.name).font(Theme.detailTitle).tracking(-0.45).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    if entry.running { RunningBadge() }
                    if !entry.isMeasured && !entry.leaves.isEmpty { ProgressView().controlSize(.mini) }
                }
                Text((entry.path.path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout).foregroundStyle(Theme.inkTertiary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button { FileInspectionActions.reveal(entry.path) } label: { Label("在访达中显示", systemImage: "folder") }
                .buttonStyle(WorkspaceButtonStyle())
        }
    }

    /// How the space splits by safety: one bar, one legend entry per level. A legend entry scrolls to its group.
    private func composition(_ proxy: ScrollViewProxy) -> some View {
        let parts = groups.map { (safety: $0.safety, size: $0.leaves.reduce(Int64(0)) { $0 + $1.size }) }.filter { $0.size > 0 }
        let total = max(1, parts.reduce(Int64(0)) { $0 + $1.size })
        return VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let gaps = CGFloat(max(0, parts.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(parts, id: \.safety) { part in
                        Rectangle().fill(part.safety.tint)
                            .frame(width: max(4, (geometry.size.width - gaps) * CGFloat(part.size) / CGFloat(total)))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(parts, id: \.safety) { part in
                    Button {
                        collapsed.remove(part.safety)
                        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(part.safety, anchor: .top) }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(part.safety.tint).frame(width: 8, height: 8)
                            Text(part.safety.title).foregroundStyle(Theme.inkSecondary)
                            Text(humanSize(part.size)).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                        }
                        .font(.system(size: 11.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("跳到“\(part.safety.title)”")
                }
            }
        }
    }

    private var runningNotice: some View {
        Label("\(entry.name) 正在运行。旧会话可以直接清理；其余项目清理前，Clero 会先询问并帮你退出 \(entry.name)。",
              systemImage: "power")
            .font(.system(size: 12)).foregroundStyle(Theme.cautionText)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cautionSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: Groups

    private func section(_ safety: AISafety, leaves: [AISpaceLeaf]) -> some View {
        let selectable = leaves.flatMap(\.selectableLeaves)
        let isCollapsed = collapsed.contains(safety)
        // A group made of one heading with children (sessions by project or month) lists the children directly.
        let rows = leaves.count == 1 && !leaves[0].children.isEmpty ? leaves[0].children : leaves
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if safety.isRemovable {
                    CheckBox(state: space.check(for: selectable), label: "选择\(safety.title)", enabled: !selectable.isEmpty) {
                        space.setSelected(space.check(for: selectable) != .all, leaves: selectable)
                    }
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isCollapsed { collapsed.remove(safety) } else { collapsed.insert(safety) }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle().fill(safety.tint).frame(width: 8, height: 8)
                        Text(safety.title).font(.system(size: 13, weight: .semibold))
                        Text(rows.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                        Spacer()
                        Text(humanSize(leaves.reduce(0) { $0 + $1.size })).font(.caption).monospacedDigit()
                            .foregroundStyle(Theme.inkSecondary)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.inkTertiary).rotationEffect(.degrees(isCollapsed ? -90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(safety.title)
                .accessibilityValue(isCollapsed ? "已折叠" : "已展开")
            }
            if !isCollapsed {
                Text(safety.explanation).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, leaf in
                        if index > 0 { Divider().padding(.leading, 62) }
                        if leaf.children.isEmpty {
                            AISpaceLeafRow(leaf: leaf, space: space)
                        } else {
                            ForEach(leaf.children) { AISpaceLeafRow(leaf: $0, space: space) }
                        }
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardEdge))
            }
        }
    }
}

private struct AISpaceLeafRow: View {
    let leaf: AISpaceLeaf
    @ObservedObject var space: AISpaceStore

    private var secondary: String {
        if let detail = leaf.detail { return detail }
        if !leaf.units.isEmpty { return "\(leaf.units.count.formatted()) 个项目" }
        return (leaf.path.path as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        let selection = Binding(get: { space.isSelected(leaf) }, set: { space.setSelected($0, leaves: [leaf]) })
        HStack(spacing: 10) {
            if leaf.safety.isRemovable {
                CheckBox(isOn: selection, label: leaf.title, enabled: leaf.isSelectable)
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Image(systemName: AISpaceIcons.symbol(for: leaf))
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.inkSecondary)
                .frame(width: 26, height: 26)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(leaf.title).lineLimit(1).truncationMode(.middle)
                Text(secondary).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1).truncationMode(.middle)
                if let program = leaf.quitsProgram, leaf.isSelectable {
                    Label("清理时会先退出 \(program)", systemImage: "power").font(.system(size: 11))
                        .foregroundStyle(Theme.cautionText).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(humanSize(leaf.size)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.inkSecondary)
                if leaf.safety.isRemovable && leaf.removableSize > 0 && leaf.removableSize < leaf.size {
                    Text("可清理 \(humanSize(leaf.removableSize))").font(.system(size: 10.5)).monospacedDigit()
                        .foregroundStyle(Theme.inkTertiary)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .help(leaf.note.isEmpty ? leaf.path.path : "\(leaf.note)\n\(leaf.path.path)")
        .modifier(FileInspectionRow(url: leaf.path, removal: leaf.isSelectable ? selection : nil) { EmptyView() })
    }
}

// MARK: - Small parts

/// A source's size next to the largest one on the page: the bar's length is the size, its green part what
/// can be cleaned, the rest what stays.
private struct SizeMeter: View {
    let size: Int64
    let removable: Int64
    let largest: Int64

    private static let width: CGFloat = 64

    var body: some View {
        let length = largest > 0 ? max(4, Self.width * CGFloat(size) / CGFloat(largest)) : 0
        let share = size > 0 ? CGFloat(min(removable, size)) / CGFloat(size) : 0
        Capsule().fill(Theme.meterTrack)
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.meterReclaim).frame(width: length * share)
                    Rectangle().fill(Theme.meterKept)
                }
                .frame(width: length)
                .clipShape(Capsule())
            }
            .frame(width: Self.width, height: 5)
            .accessibilityLabel("占用比例")
            .accessibilityValue("可清理 \(Int((share * 100).rounded()))%")
    }
}

private struct RunningBadge: View {
    var body: some View {
        Text("运行中").font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.cautionText)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Theme.cautionSoft, in: Capsule())
    }
}

private struct ProgressLine: View {
    let text: String

    var body: some View {
        VStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(Theme.inkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Quit before cleaning

/// Asks before Clero quits the programs that hold some of the checked rows, and shows the wait while they quit.
private struct AISpaceQuitSheet: View {
    let request: AISpaceQuitRequest
    @ObservedObject var space: AISpaceStore

    private var quitting: Bool { !space.quittingNames.isEmpty }
    private var others: [AISpaceRemoval] { request.removals.filter { !$0.needsQuit } }

    var body: some View {
        VStack(spacing: 0) {
            heading
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 0) {
                    ForEach(Array(request.programs.enumerated()), id: \.element.id) { index, program in
                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 58) }
                        row(program)
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardEdge, lineWidth: 1))

                if request.programs.contains(where: { $0.appURL == nil }) {
                    Label("结束命令行进程会中断正在进行的会话，包括在终端里运行的 Claude Code 或 Codex。",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Theme.cautionText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !others.isEmpty {
                    Label("另有 \(others.count) 个项目（\(humanSize(Self.size(others)))）不需要退出程序，可以直接清理。",
                          systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Theme.inspectorPadding)
            Spacer(minLength: 0)
            SheetFooter {
                if quitting {
                    ProgressView().controlSize(.small)
                    Text("正在等待 \(space.quittingNames.joined(separator: "、")) 退出…")
                        .font(.callout).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                }
                Spacer()
                Button("取消") { space.quitRequest = nil }
                    .buttonStyle(WorkspaceButtonStyle(large: true)).keyboardShortcut(.cancelAction)
                if !others.isEmpty {
                    Button("只清理其余 \(others.count) 项") { Task { await space.resolveQuit(false) } }
                        .buttonStyle(WorkspaceButtonStyle(large: true))
                }
                Button(quitting ? "正在退出…" : "退出并继续") { Task { await space.resolveQuit(true) } }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
            }
            .disabled(quitting)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Theme.inkPrimary)
        .background(Theme.canvas)
        .interactiveDismissDisabled(quitting)
    }

    private var heading: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: "power").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.cautionText)
                    .frame(width: 46, height: 46)
                    .background(Theme.cautionSoft, in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.programs.count == 1 ? "清理前先退出 \(request.programs[0].name)"
                                                     : "清理前先退出 \(request.programs.count) 个程序")
                        .font(Theme.pageTitle).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Text("勾选的部分项目正被它们使用。Clero 会先让它们退出，清理完再重新打开。")
                        .font(.callout).foregroundStyle(Theme.inkSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, Theme.inspectorPadding)
            .frame(height: 81)
            .background(LinearGradient(colors: [Theme.detailWash, Theme.canvas],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            WorkspaceRule()
        }
    }

    private func row(_ program: AISpaceProgram) -> some View {
        let held = request.removals.filter { $0.needsQuit && program.owners.contains($0.owner) }
        let waiting = space.quittingNames.contains(program.name)
        return HStack(spacing: 12) {
            icon(program)
            VStack(alignment: .leading, spacing: 3) {
                Text(program.appURL == nil ? "\(program.name) 命令行" : program.name)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(program.appURL == nil
                     ? "\(program.pids.count) 个进程会被结束，清理后不会自动重启"
                     : "清理完会重新打开；有未保存的内容时，它会先问你")
                    .font(.caption).foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if waiting {
                ProgressView().controlSize(.small)
            } else if !held.isEmpty {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(humanSize(Self.size(held))).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    Text("\(held.count) 个项目").font(.caption).foregroundStyle(Theme.inkTertiary).monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func icon(_ program: AISpaceProgram) -> some View {
        if let url = program.appURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().interpolation(.high).frame(width: 34, height: 34)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "terminal.fill").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: 34, height: 34)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
        }
    }

    private static func size(_ removals: [AISpaceRemoval]) -> Int64 { removals.reduce(0) { $0 + $1.unit.size } }
}
