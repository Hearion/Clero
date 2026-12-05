import AppKit
import SwiftUI

struct RemovalReviewRow: Identifiable {
    let id: String
    let url: URL
    let name: String
    var kind: String? = nil
    var size: Int64? = nil
    var count = 1
    var isDock = false
    var directory: RemovalTarget? = nil
    var selectionID: String? = nil
}

struct RemovalReviewGroup: Identifiable {
    struct Heading: Hashable {
        let id: String
        let title: String
        let symbol: String
        var appURL: URL? = nil

        static func application(_ url: URL, name: String) -> Self {
            .init(id: "app:" + url.absoluteString, title: name, symbol: "app", appURL: url)
        }

        static let files = Self(id: "files", title: "文件", symbol: "doc.on.doc")
        static let dock = Self(id: "dock", title: "Dock 图标", symbol: "dock.rectangle")
    }

    let heading: Heading
    let rows: [RemovalReviewRow]

    var id: String { heading.id }

    static func group(_ rows: [(Heading, RemovalReviewRow)]) -> [Self] {
        var order: [Heading] = []
        var grouped: [String: [RemovalReviewRow]] = [:]
        for (heading, row) in rows {
            if grouped[heading.id] == nil { order.append(heading) }
            grouped[heading.id, default: []].append(row)
        }
        return order.map { Self(heading: $0, rows: grouped[$0.id, default: []]) }
    }
}

private struct RemovalReviewTotals {
    var count = 0
    var dockCount = 0
    var bytes: Int64 = 0

    init(_ rows: [RemovalReviewRow], selected: Set<String>) {
        for row in rows where row.selectionID.map(selected.contains) ?? true {
            count += row.count
            if row.isDock { dockCount += row.count }
            let total = bytes.addingReportingOverflow(max(0, row.size ?? 0))
            bytes = total.overflow ? .max : total.partialValue
        }
    }
}

struct RemoveSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedGroups: Set<String>?

    private var resetting: Bool { store.appRemovalReview?.origin == .reset }

    var body: some View {
        Group {
            if let progress = store.removalProgress {
                removalInProgress(progress)
            } else if !store.runningRemovalApps.isEmpty {
                runningApplications
            } else if !store.lastRemoved.isEmpty {
                result
            } else {
                preview
            }
        }
        .frame(width: 718, height: 510)
        .foregroundStyle(Theme.inkPrimary)
        .background(Theme.canvas)
    }

    private var preview: some View {
        let groups = store.removalReviewGroups
        let totals = RemovalReviewTotals(groups.flatMap(\.rows), selected: store.reviewSelection)
        let permanent = !store.restoring && totals.count > totals.dockCount && store.previewRemovalMethod == .permanent

        return VStack(spacing: 0) {
            heading(
                store.restoring ? "预览要恢复的项目" : resetting ? "重置应用程序" : "预览要移除的项目",
                subtitle: previewDestination(totals, permanent: permanent),
                symbol: store.restoring ? "arrow.uturn.backward" : permanent ? "exclamationmark.triangle" : "trash",
                warning: permanent
            )
            VStack(alignment: .leading, spacing: 6) {
                if store.appRemovalReview?.origin == .trash {
                    notice("应用已在废纸篓。请核对要移除的关联文件。")
                }
                if resetting {
                    notice("应用程序及其「应用程序支持」目录会保留。")
                }
                if store.previewUpdatesSafariRegistration {
                    notice("移除扩展文件时，也会清除对应的 Safari 注册条目。")
                }
                if let warning = store.resetReviewError {
                    Text(warning).font(.callout).foregroundStyle(Theme.destructiveText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.inspectorPadding)
            .padding(.top, store.appRemovalReview?.origin == .trash || resetting ||
                     store.previewUpdatesSafariRegistration || store.resetReviewError != nil ? 10 : 0)

            HStack {
                Text(store.restoring ? "恢复清单" : "移除清单").font(Theme.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if groups.count > 1 {
                    let allExpanded = groups.allSatisfy { isExpanded($0, totalGroups: groups.count) }
                    Button(allExpanded ? "折叠全部" : "展开全部") {
                        withAnimation(expansionAnimation) { expandedGroups = allExpanded ? [] : Set(groups.map(\.id)) }
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, Theme.inspectorPadding)
            .frame(height: 42)
            WorkspaceRule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groups) { group in
                        groupCard(group, totalGroups: groups.count)
                    }
                }
                .padding(.horizontal, Theme.inspectorPadding)
                .padding(.vertical, 12)
            }
            .frame(maxHeight: .infinity)
            .background(Theme.surface)

            WorkspaceFooter {
                cancelButton("取消")
                Spacer(minLength: 10)
                previewTotals(totals)
                Spacer(minLength: 10)
                if store.restoring {
                    Button("恢复到原位置", action: store.confirmPreview)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true)).disabled(totals.count == 0)
                } else {
                    let action = permanent ? "永久删除" : totals.dockCount > 0 ? "移除" : resetting ? "重置" : "移到废纸篓"
                    Button(role: .destructive, action: store.confirmPreview) {
                        Label(action, systemImage: "trash")
                    }
                    .buttonStyle(DestructiveButtonStyle()).disabled(totals.count == 0)
                }
            }
        }
    }

    private func previewDestination(_ totals: RemovalReviewTotals, permanent: Bool) -> String {
        if store.restoring { return "确认后将把所选项目恢复到原位置。" }
        if permanent { return "确认后将永久删除所选文件，无法恢复。" }
        if totals.count > 0 && totals.count == totals.dockCount { return "确认后将从 Dock 移除所选图标。" }
        return "确认后将把所选文件移到废纸篓。"
    }

    private func previewTotals(_ totals: RemovalReviewTotals) -> some View {
        HStack(spacing: 15) {
            VStack(alignment: .leading, spacing: 2) {
                Text(totals.count.formatted()).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                Text(totals.dockCount > 0 ? "所选项目（含 \(totals.dockCount) 个 Dock 图标）" : "所选项目")
                    .font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
            }
            Theme.hairline.frame(width: 1, height: 25).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(humanSize(totals.bytes)).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                Text("文件大小").font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var expansionAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    private func isExpanded(_ group: RemovalReviewGroup, totalGroups: Int) -> Bool {
        expandedGroups?.contains(group.id) ?? (totalGroups == 1)
    }

    private func groupCard(_ group: RemovalReviewGroup, totalGroups: Int) -> some View {
        let totals = RemovalReviewTotals(group.rows, selected: store.reviewSelection)
        let expanded = isExpanded(group, totalGroups: totalGroups)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(expansionAnimation) {
                    var groups = expandedGroups ?? (totalGroups == 1 ? [group.id] : [])
                    if expanded { groups.remove(group.id) } else { groups.insert(group.id) }
                    expandedGroups = groups
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 12)
                        .foregroundStyle(Theme.inkTertiary).accessibilityHidden(true)
                    if let url = group.heading.appURL {
                        Image(nsImage: WorkspaceIcons.file(url)).resizable().frame(width: 38, height: 38)
                            .accessibilityHidden(true)
                    } else {
                        InspectorGlyph(symbol: group.heading.symbol, size: 34)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.heading.title).font(.system(size: 14, weight: .semibold))
                            .lineLimit(2).truncationMode(.middle)
                        Text("\(totals.count.formatted()) 个所选项目")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                    }
                    Spacer(minLength: 12)
                    if totals.count > totals.dockCount {
                        Text(humanSize(totals.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .help(group.heading.appURL?.path ?? group.heading.title)
            if expanded {
                WorkspaceRule()
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(group.rows) { row in
                        reviewRow(row)
                        if row.id != group.rows.last?.id { WorkspaceRule().padding(.leading, 11) }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.workspaceRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.workspaceRadius)
            .strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false))
    }

    @ViewBuilder private func reviewRow(_ row: RemovalReviewRow) -> some View {
        if let directory = row.directory {
            DirectoryDisclosure(url: row.url, expectedIdentity: directory.identity, showsPaths: true) {
                rowLabel(row)
            }
        } else {
            rowLabel(row)
        }
    }

    @ViewBuilder private func rowLabel(_ row: RemovalReviewRow) -> some View {
        let selection = row.selectionID.map { id in
            Binding(get: { store.reviewSelection.contains(id) }, set: { checked in
                if checked { store.reviewSelection.insert(id) }
                else { store.reviewSelection.remove(id) }
            })
        }
        let content = HStack(spacing: 8) {
            if let selection { CheckBox(isOn: selection, label: "选择 " + row.name) }
            Image(systemName: row.isDock ? "dock.rectangle" : row.directory != nil ? "folder" : "doc")
                .font(.system(size: 12)).foregroundStyle(Theme.inkTertiary)
                .frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(.system(size: 13, weight: .medium))
                    .lineLimit(2).truncationMode(.middle)
                Text(displayPath(row.url)).font(.system(size: 11))
                    .foregroundStyle(Theme.inkTertiary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 10)
            if let kind = row.kind {
                Text(kind).font(.caption).foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            if let size = row.size {
                Text(humanSize(size)).font(.system(size: 11.5, weight: .medium)).monospacedDigit().fixedSize()
                    .foregroundStyle(Theme.inkSecondary).frame(minWidth: 59, alignment: .trailing)
            }
        }
        .frame(minHeight: 47).help(row.url.path)
        if !store.restoring && !row.isDock {
            content.modifier(FileInspectionRow(url: row.url, removal: selection) { EmptyView() })
        } else {
            content
        }
    }

    private func removalInProgress(_ progress: RemovalProgress) -> some View {
        let title = store.restoring ? "正在恢复项目" : resetting ? "正在重置应用程序" : "正在移除项目"
        let saving = store.restoring ? "正在保存恢复记录…" : "正在保存移除记录…"
        let percent = progress.total > 0 ? min(100, Int(100 * Double(progress.processed) / Double(progress.total))) : 0
        return VStack(spacing: 0) {
            heading(title, subtitle: nil, symbol: store.restoring ? "arrow.uturn.backward" : "trash")
            VStack(alignment: .leading, spacing: 16) {
                if progress.total == 0 {
                    ProgressView(saving).progressViewStyle(.linear)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("处理进度").font(Theme.sectionTitle)
                            Text("已处理 \(progress.processed.formatted()) / \(progress.total.formatted()) 项")
                                .font(.callout).foregroundStyle(Theme.inkTertiary).monospacedDigit()
                        }
                        Spacer()
                        Text("\(percent)%").font(.system(size: 25, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Theme.accentText)
                    }
                    ProgressView(value: Double(progress.processed), total: Double(progress.total))
                        .progressViewStyle(.linear)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前项目").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.inkSecondary)
                        Text(progress.currentPath.map(displayPath) ?? "正在准备…")
                            .font(.callout).foregroundStyle(Theme.inkTertiary)
                            .lineLimit(1).truncationMode(.middle)
                            .help(progress.currentPath ?? "")
                    }
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 62, maxHeight: 62, alignment: .leading)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.radius))
                }
            }
            .padding(Theme.inspectorPadding)
            .frame(maxHeight: .infinity)
            if progress.total > 0 {
                WorkspaceFooter {
                    if progress.stopRequested {
                        Label("正在停止，等待当前项目处理完成。", systemImage: "pause.circle")
                            .font(.callout).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                    }
                    Spacer()
                    Button("停止", action: store.stopRemoval)
                        .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut(.cancelAction)
                        .disabled(progress.stopRequested)
                }
            }
        }
    }

    private var runningApplications: some View {
        VStack(spacing: 0) {
            heading("移除前请退出应用程序", subtitle: "退出所列应用后，可以继续移除。", symbol: "pause.circle")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 11) {
                    ForEach(store.runningRemovalApps) { app in
                        HStack(spacing: 10) {
                            Image(nsImage: app.process.icon ?? WorkspaceIcons.file(app.target.url))
                                .resizable().frame(width: 30, height: 30).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).font(.body.weight(.medium))
                                Text(displayPath(app.target.url)).font(.caption).foregroundStyle(Theme.inkTertiary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    if store.quittingRemovalApps {
                        ProgressView("正在等待应用退出…").controlSize(.small)
                    } else if let message = store.removalQuitError {
                        Text(message).foregroundStyle(Theme.destructiveText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.inspectorPadding)
            }
            WorkspaceFooter {
                Button("取消", action: store.cancelRunningRemoval)
                    .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("强制退出并移除", role: .destructive, action: store.forceQuitForRemoval)
                    .disabled(store.quittingRemovalApps)
                Button("继续移除", action: store.confirmPreview)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true)).disabled(store.quittingRemovalApps)
            }
        }
    }

    private var result: some View {
        let title = store.restoring ? "恢复结果" : resetting ? "重置结果" : "移除结果"
        return VStack(spacing: 0) {
            heading(title, subtitle: nil, symbol: "list.bullet.clipboard")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(store.lastRemoved).textSelection(.enabled)
                    ForEach(store.removalFailures) { failure in
                        WorkspaceRule()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(displayPath(failure.url)).font(.callout).textSelection(.enabled)
                            Text(failure.message).font(.caption).foregroundStyle(Theme.inkTertiary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.inspectorPadding)
            }
            WorkspaceFooter {
                cancelButton("完成")
                Spacer()
                if store.canRetryRestore {
                    let title = store.needsRestoreHistorySave && store.previewItemCount == 0 ? "重试保存恢复记录"
                        : store.wasRestoreStopped ? "继续恢复" : "重试恢复"
                    Button(title, action: store.retryRestore).buttonStyle(WorkspaceButtonStyle(prominent: true))
                } else if store.canRetryRemoval {
                    if retryIsPermanent {
                        Button(retryTitle, role: .destructive, action: store.retryRemoval)
                            .buttonStyle(DestructiveButtonStyle())
                    } else {
                        Button(retryTitle, action: store.retryRemoval).buttonStyle(WorkspaceButtonStyle(prominent: true))
                    }
                }
            }
        }
    }

    private var retryTitle: String {
        if store.needsRemovalHistorySave && store.previewItemCount == 0 { return "重试保存移除记录" }
        if store.wasRemovalStopped {
            if retryIsPermanent { return "继续永久删除" }
            return resetting ? "继续重置" : "继续移除"
        }
        if retryIsPermanent { return "重试永久删除" }
        return resetting ? "重试重置" : "重试移除"
    }

    private var retryIsPermanent: Bool {
        store.previewItemCount > store.previewDockCount && store.previewRemovalMethod == .permanent
    }

    private func heading(_ title: String, subtitle: String?, symbol: String, warning: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                    .foregroundStyle(warning ? Theme.destructiveText : Theme.accentText)
                    .frame(width: 46, height: 46)
                    .background(warning ? Theme.destructiveSoft : Theme.accentSoft,
                                in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Theme.pageTitle).accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.callout).foregroundStyle(warning ? Theme.destructiveText : Theme.inkSecondary)
                    }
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

    private func cancelButton(_ title: String) -> some View {
        Button(title) { store.showRemove = false }
            .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut(.cancelAction)
    }

    private func notice(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.callout).foregroundStyle(Theme.inkSecondary)
    }

    private func displayPath(_ url: URL) -> String { displayPath(url.path) }

    private func displayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}
