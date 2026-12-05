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

    private var showsResult: Bool {
        store.removalProgress == nil && store.runningRemovalApps.isEmpty && !store.lastRemoved.isEmpty
    }

    private var resultSucceeded: Bool {
        store.lastRemovalSucceeded && store.removalFailures.isEmpty && !store.canRetryRemoval && !store.canRetryRestore
    }

    /// A clean result is a short confirmation, so the sheet shrinks instead of leaving a blank page.
    private var compactResult: Bool { showsResult && resultSucceeded }
    private var compactSheet: Bool { compactResult || store.removalProgress != nil }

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
        .frame(width: compactSheet ? 460 : 718, height: store.removalProgress != nil ? 360 : compactResult ? 300 : 510)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.9), value: compactSheet)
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

            SheetFooter {
                previewTotals(totals)
                Spacer(minLength: 10)
                cancelButton("取消")
                if store.restoring {
                    Button("恢复到原位置", action: store.confirmPreview)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
                        .keyboardShortcut(.defaultAction).disabled(totals.count == 0)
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
        let permanent = !store.restoring && store.previewRemovalMethod == .permanent
        let title = store.restoring ? "正在放回原位置" : resetting ? "正在重置应用程序"
            : permanent ? "正在永久删除" : "正在移到废纸篓"
        let fraction = progress.total > 0 ? min(1, Double(progress.processed) / Double(progress.total)) : 0
        let currentName = progress.currentPath.map { (($0 as NSString).lastPathComponent) }
        return VStack(spacing: 0) {
            RemovalScene(mode: store.restoring ? .restore : permanent ? .erase : .trash,
                         currentPath: progress.currentPath, paused: progress.stopRequested)
                .frame(height: 150)
                .padding(.top, 18)
            VStack(spacing: 6) {
                Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                if progress.total == 0 {
                    Text(store.restoring ? "正在保存恢复记录…" : "正在保存移除记录…")
                        .font(.callout).foregroundStyle(Theme.inkTertiary)
                } else {
                    Text(progress.stopRequested ? "正在停止，当前项目处理完后结束"
                         : currentName ?? "正在准备…")
                        .font(.callout).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 340)
                        .help(progress.currentPath ?? "")
                }
            }
            if progress.total > 0 {
                HStack(spacing: 10) {
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.inset)
                            Capsule().fill(LinearGradient(colors: [Theme.accent.opacity(0.75), Theme.accent],
                                                          startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(6, bar.size.width * fraction))
                                .animation(.easeOut(duration: 0.25), value: fraction)
                        }
                    }
                    .frame(height: 6)
                    Text("\(progress.processed.formatted()) / \(progress.total.formatted())")
                        .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize()
                }
                .padding(.horizontal, 46).padding(.top, 16)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("已处理 \(progress.processed) 项，共 \(progress.total) 项")
            }
            Spacer(minLength: 0)
            if progress.total > 0 {
                Button("停止", action: store.stopRemoval)
                    .buttonStyle(WorkspaceButtonStyle(large: true)).keyboardShortcut(.cancelAction)
                    .disabled(progress.stopRequested)
                    .padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity)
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
            SheetFooter {
                Button("强制退出并移除", role: .destructive, action: store.forceQuitForRemoval)
                    .buttonStyle(.borderless).foregroundStyle(Theme.destructiveText)
                    .disabled(store.quittingRemovalApps)
                Spacer()
                Button("取消", action: store.cancelRunningRemoval)
                    .buttonStyle(WorkspaceButtonStyle(large: true)).keyboardShortcut(.cancelAction)
                Button("继续移除", action: store.confirmPreview)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
                    .keyboardShortcut(.defaultAction).disabled(store.quittingRemovalApps)
            }
        }
    }

    @ViewBuilder private var result: some View {
        if resultSucceeded { successResult } else { detailedResult }
    }

    /// A finished batch with nothing left to do: one centred confirmation instead of an empty report page.
    private var successResult: some View {
        let lines = store.lastRemoved.split(separator: "\n").map(String.init)
        let toTrash = !store.restoring && store.previewRemovalMethod != .permanent
        let title = store.restoring ? "恢复完成" : resetting ? "重置完成" : "移除完成"
        return VStack(spacing: 0) {
            Spacer(minLength: 18)
            Image(systemName: "checkmark").font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.success)
                .frame(width: 58, height: 58)
                .background(Theme.successSoft, in: Circle())
                .accessibilityHidden(true)
            Text(title).font(Theme.pageTitle).padding(.top, 14).accessibilityAddTraits(.isHeader)
            VStack(spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).foregroundStyle(Theme.inkSecondary)
                }
                if store.restoring {
                    Text("项目已回到原来的位置。").foregroundStyle(Theme.inkTertiary)
                } else if toTrash {
                    Text("可在「移除历史」中恢复到原位置。").foregroundStyle(Theme.inkTertiary)
                }
            }
            .font(.callout).multilineTextAlignment(.center).textSelection(.enabled)
            .padding(.top, 6).padding(.horizontal, 28)
            Spacer(minLength: 18)
            HStack(spacing: 10) {
                if toTrash {
                    Button("查看移除历史") {
                        store.showRemove = false
                        store.tab = .history
                    }
                    .buttonStyle(WorkspaceButtonStyle(large: true))
                }
                doneButton(prominent: true)
            }
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }

    private var detailedResult: some View {
        let succeeded = false
        let lines = store.lastRemoved.split(separator: "\n").map(String.init)
        let title = store.restoring ? (succeeded ? "恢复完成" : "恢复未全部完成")
            : resetting ? (succeeded ? "重置完成" : "重置未全部完成")
            : succeeded ? "移除完成" : "移除未全部完成"
        let toTrash = !store.restoring && store.previewRemovalMethod != .permanent
        return VStack(spacing: 0) {
            heading(title, subtitle: lines.first,
                    symbol: succeeded ? "checkmark" : "exclamationmark.triangle",
                    tone: succeeded ? .success : .warning)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                        Label(line, systemImage: "info.circle").font(.callout)
                            .foregroundStyle(Theme.inkSecondary).textSelection(.enabled)
                    }
                    if succeeded && toTrash {
                        Label("可在「移除历史」中把这些项目恢复到原位置。", systemImage: "clock.arrow.circlepath")
                            .font(.callout).foregroundStyle(Theme.inkSecondary)
                    }
                    if store.removalFailures.contains(where: { $0.message == RestoreStatus.trashAccessDenied.rawValue }) {
                        HStack(spacing: 10) {
                            Image(systemName: "lock.shield").foregroundStyle(Theme.cautionText).accessibilityHidden(true)
                            Text("Clero 没有“完全磁盘访问权限”，无法从废纸篓取回文件。授权后重新打开 Clero 再试。")
                                .font(.callout).foregroundStyle(Theme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("检查权限") {
                                store.showRemove = false
                                // Let this sheet finish closing before the settings sheet opens.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.openDiskAccessSettings() }
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                        }
                        .padding(12)
                        .background(Theme.cautionSoft, in: RoundedRectangle(cornerRadius: Theme.workspaceRadius))
                    }
                    if !store.removalFailures.isEmpty {
                        Text("未完成的项目（\(store.removalFailures.count.formatted())）").font(Theme.sectionTitle)
                            .padding(.top, lines.count > 1 ? 4 : 0)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(store.removalFailures) { failure in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.cautionText)
                                        .font(.system(size: 13)).padding(.top, 1).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(failure.url.lastPathComponent).font(.system(size: 13, weight: .medium))
                                        Text(displayPath(failure.url.deletingLastPathComponent()))
                                            .font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                                            .lineLimit(1).truncationMode(.middle)
                                        Text(failure.message).font(.caption).foregroundStyle(Theme.cautionText)
                                    }
                                    .textSelection(.enabled)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9).help(failure.url.path)
                                if failure.id != store.removalFailures.last?.id { WorkspaceRule().padding(.leading, 35) }
                            }
                        }
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.workspaceRadius))
                        .overlay(RoundedRectangle(cornerRadius: Theme.workspaceRadius)
                            .strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.inspectorPadding)
            }
            .frame(maxHeight: .infinity)
            .background(store.removalFailures.isEmpty ? Theme.canvas : Theme.surface)
            SheetFooter {
                if succeeded && toTrash {
                    Button("查看移除历史") {
                        store.showRemove = false
                        store.tab = .history
                    }
                    .buttonStyle(WorkspaceButtonStyle(large: true))
                }
                Spacer()
                if store.canRetryRestore {
                    let title = store.needsRestoreHistorySave && store.previewItemCount == 0 ? "重试保存恢复记录"
                        : store.wasRestoreStopped ? "继续恢复" : "重试恢复"
                    doneButton(prominent: false)
                    Button(title, action: store.retryRestore)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
                } else if store.canRetryRemoval {
                    doneButton(prominent: false)
                    if retryIsPermanent {
                        Button(retryTitle, role: .destructive, action: store.retryRemoval)
                            .buttonStyle(DestructiveButtonStyle())
                    } else {
                        Button(retryTitle, action: store.retryRemoval)
                            .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
                    }
                } else {
                    doneButton(prominent: true)
                }
            }
        }
    }

    private func doneButton(prominent: Bool) -> some View {
        Button("完成") { store.showRemove = false }
            .buttonStyle(WorkspaceButtonStyle(prominent: prominent, large: true))
            .keyboardShortcut(prominent ? .defaultAction : .cancelAction)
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

    private enum HeadingTone {
        case standard, danger, success, warning

        var ink: Color {
            switch self {
            case .standard: return Theme.accentText
            case .danger: return Theme.destructiveText
            case .success: return Theme.success
            case .warning: return Theme.cautionText
            }
        }

        var wash: Color {
            switch self {
            case .standard: return Theme.accentSoft
            case .danger: return Theme.destructiveSoft
            case .success: return Theme.successSoft
            case .warning: return Theme.cautionSoft
            }
        }
    }

    private func heading(_ title: String, subtitle: String?, symbol: String, warning: Bool = false) -> some View {
        heading(title, subtitle: subtitle, symbol: symbol, tone: warning ? .danger : .standard)
    }

    private func heading(_ title: String, subtitle: String?, symbol: String, tone: HeadingTone) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(tone.ink)
                    .frame(width: 46, height: 46)
                    .background(tone.wash, in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Theme.pageTitle).accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.callout)
                            .foregroundStyle(tone == .danger ? Theme.destructiveText : Theme.inkSecondary)
                            .textSelection(.enabled)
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
            .buttonStyle(WorkspaceButtonStyle(large: true)).keyboardShortcut(.cancelAction)
    }

    private func notice(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.callout).foregroundStyle(Theme.inkSecondary)
    }

    private func displayPath(_ url: URL) -> String { displayPath(url.path) }

    private func displayPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

/// Footer for dialog sheets: taller than the workspace footer so the large buttons have room.
struct SheetFooter<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            HStack(spacing: 10) { content }
                .padding(.horizontal, Theme.inspectorPadding).padding(.vertical, 12)
                .frame(minHeight: 60)
                .background(Theme.toolbar)
        }
    }
}


/// The small scene shown while files are being moved: documents arc into the Trash, burn away when they
/// are deleted for good, or rise back out of the Trash into a folder when they are restored.
struct RemovalScene: View {
    enum Mode { case trash, erase, restore }
    let mode: Mode
    let currentPath: String?
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let period = 1.25
    private let flyers = 3

    var body: some View {
        let icon = currentPath.map { WorkspaceIcons.file(URL(fileURLWithPath: $0)) }
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || paused)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { geometry in
                let size = geometry.size
                let bin = CGPoint(x: size.width / 2 + (mode == .restore ? -70 : 60), y: size.height - 46)
                let folder = CGPoint(x: size.width / 2 + 80, y: size.height - 46)
                ZStack {
                    Ellipse().fill(Theme.accent.opacity(0.08))
                        .frame(width: 260, height: 26)
                        .position(x: size.width / 2, y: size.height - 8)
                    if mode == .restore {
                        target(symbol: "folder.fill", tint: Theme.accent, bump: bump(time))
                            .position(folder)
                    }
                    target(symbol: mode == .erase ? "flame.fill" : "trash.fill",
                           tint: mode == .erase ? Theme.destructive : Theme.accent,
                           bump: mode == .restore ? 0 : bump(time))
                        .position(bin)
                    if !reduceMotion {
                        ForEach(0..<flyers, id: \.self) { index in
                            let t = progress(time, index)
                            let lane = CGFloat(index) - 1
                            let start = mode == .restore
                                ? CGPoint(x: bin.x, y: bin.y - 20)
                                : CGPoint(x: size.width / 2 - 150 + lane * 14, y: size.height / 2 - 10 + lane * 22)
                            let end = mode == .restore ? CGPoint(x: folder.x, y: folder.y - 12) : CGPoint(x: bin.x, y: bin.y - 26)
                            document(icon: index == 0 ? icon : nil)
                                .scaleEffect(scale(t))
                                .rotationEffect(.degrees((mode == .restore ? -1 : 1) * 32 * t))
                                .opacity(opacity(t))
                                .position(arc(from: start, to: end, t: t, height: mode == .restore ? 70 : 54))
                        }
                    } else {
                        document(icon: icon).position(x: size.width / 2 - 90, y: size.height / 2)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func progress(_ time: Double, _ index: Int) -> Double {
        let shifted = time + Double(index) * period / Double(flyers)
        return shifted.truncatingRemainder(dividingBy: period) / period
    }

    /// The target gives a small bounce each time a document lands in it.
    private func bump(_ time: Double) -> CGFloat {
        let step = period / Double(flyers)
        let sinceLanding = (time + step).truncatingRemainder(dividingBy: step) / step
        return sinceLanding < 0.35 ? CGFloat(sin(sinceLanding / 0.35 * .pi)) : 0
    }

    private func arc(from start: CGPoint, to end: CGPoint, t: Double, height: CGFloat) -> CGPoint {
        let eased = CGFloat(t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2)
        let lift = height * 4 * eased * (1 - eased)
        return CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased - lift)
    }

    private func scale(_ t: Double) -> CGFloat {
        let appear = min(1, t / 0.15)
        return CGFloat(0.55 + 0.45 * appear) * CGFloat(1 - 0.5 * pow(t, 3))
    }

    private func opacity(_ t: Double) -> Double {
        if t < 0.12 { return t / 0.12 }
        if t > 0.86 { return max(0, (1 - t) / 0.14) }
        return 1
    }

    private func document(icon: NSImage?) -> some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "doc.fill").resizable().scaledToFit()
                    .foregroundStyle(Theme.inkTertiary.opacity(0.55))
                    .padding(4)
            }
        }
        .frame(width: 38, height: 38)
        .shadow(color: Theme.cardShadow, radius: 4, y: 2)
    }

    private func target(symbol: String, tint: Color, bump: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 34, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 78, height: 78)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.78), tint], startPoint: .top, endPoint: .bottom))
                    .shadow(color: tint.opacity(0.32), radius: 12, y: 6)
            }
            .scaleEffect(x: 1 + 0.06 * bump, y: 1 - 0.07 * bump, anchor: .bottom)
    }
}
