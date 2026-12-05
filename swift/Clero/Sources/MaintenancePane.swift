import SwiftUI

struct MaintenancePane: View {
    @ObservedObject var session: MaintenanceSession
    @State private var focused: MaintenanceTask = .ram
    @State private var selected = Set<MaintenanceTask>()
    @State private var confirming = false
    @State private var showingTasks = false

    var body: some View {
        Group {
            if showingTasks || session.isRunning || !session.batch.isEmpty { taskWorkspace }
            else { introduction }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .workspaceCard()
        .task { await session.refreshStorage() }
    }

    private var introduction: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                taskIcon(Tab.maintenance.symbol)
                VStack(alignment: .leading, spacing: 6) {
                    Text("系统维护任务").font(.system(size: 25, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("选择需要运行的任务，Clero 会按顺序处理并显示每项结果。")
                        .font(.callout).foregroundStyle(Theme.inkSecondary)
                }
                VStack(alignment: .leading, spacing: 17) {
                    introRow("回收系统资源", "释放内存缓存和启动磁盘的可清除空间。", symbol: "internaldrive")
                    introRow("修复访问与连接", "修复个人文件夹权限，或刷新本机 DNS 缓存。", symbol: "wrench.and.screwdriver")
                    introRow("整理搜索索引", "整理邮件索引，或为启动磁盘重新编制 Spotlight 索引。", symbol: "magnifyingglass")
                }
                HStack(spacing: 10) {
                    Button("查看 \(MaintenanceTask.allCases.count) 项任务") { showingTasks = true }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true))
                    Button("释放 RAM") { run([.ram]) }
                        .buttonStyle(WorkspaceButtonStyle(large: true))
                }
            }
            .frame(maxWidth: 550, alignment: .leading)
            .padding(34)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func introRow(_ title: String, _ detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.accentText).frame(width: 23).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    private var taskWorkspace: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Button { showIntroduction() } label: { Label("简介", systemImage: "chevron.left") }
                            .disabled(session.isRunning)
                            .padding(.bottom, 6)
                        ForEach(MaintenanceTask.allCases) { task in taskRow(task) }
                    }
                    .padding(12)
                }
                .frame(width: 280)
                .background(Theme.surface)
                Divider()
                ScrollView {
                    Group {
                        if let task = session.current { runningDetail(task) }
                        else if !session.batch.isEmpty { batchSummary }
                        else { taskDetail }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            WorkspaceFooter {
                if !footerLabel.isEmpty { Text(footerLabel).foregroundStyle(Theme.inkSecondary) }
                Spacer()
                if session.isRunning {
                    Text("已处理 \(session.results.count) / \(session.batch.count) 项")
                        .font(.callout.monospacedDigit()).foregroundStyle(Theme.inkSecondary)
                } else if !session.batch.isEmpty {
                    Button("完成", action: showIntroduction)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                } else {
                    Button(runsRAMDirectly ? MaintenanceTask.ram.title : "运行所选任务") {
                        if runsRAMDirectly { run([.ram]) }
                        else { confirming = true }
                    }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .disabled(selected.isEmpty && !runsRAMDirectly)
                        .confirmationDialog("运行 \(selected.count) 项维护任务？", isPresented: $confirming,
                                            titleVisibility: .visible) {
                            Button("运行任务") { run(selected) }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text(confirmationMessage)
                        }
                }
            }
        }
    }

    private func showIntroduction() {
        session.dismissBatch()
        selected.removeAll()
        showingTasks = false
    }

    private var runsRAMDirectly: Bool {
        selected == [.ram] || (selected.isEmpty && focused == .ram)
    }

    private func run(_ tasks: Set<MaintenanceTask>) {
        showingTasks = true
        session.run(tasks)
        selected.removeAll()
    }

    private func taskRow(_ task: MaintenanceTask) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { selected.contains(task) }, set: { checked in
                if checked {
                    selected.insert(task)
                    focused = task
                    session.dismissBatch()
                } else {
                    selected.remove(task)
                }
            })) { Text("选择\(task.title)") }
                .labelsHidden().toggleStyle(.checkbox).controlSize(.small)
                .disabled(session.isRunning)

            Button { focused = task; session.dismissBatch() } label: {
                HStack(spacing: 8) {
                    Image(systemName: task.symbol).font(.system(size: 14, weight: .medium))
                        .frame(width: 22).foregroundStyle(Theme.accentText).accessibilityHidden(true)
                    Text(task.title).font(.system(size: 12.5, weight: (session.current ?? focused) == task ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    rowStatus(task)
                }
                .frame(height: 37)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits((session.current ?? focused) == task ? .isSelected : [])
        }
        .padding(.leading, 8)
        .background((session.current ?? focused) == task ? Theme.navigationSelection : .clear, in: RoundedRectangle(cornerRadius: 7))
    }

    private func taskIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(Theme.accentText)
            .frame(width: 45, height: 45)
            .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    private func runningDetail(_ task: MaintenanceTask) -> some View {
        let target = session.activity?.target ?? task.target
        return VStack(alignment: .leading, spacing: 13) {
            taskIcon(task.symbol)
            Text(task.title).font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Label(target, systemImage: "scope")
                .font(.callout.weight(.medium)).accessibilityLabel("当前处理目标：\(target)")
            if let activity = session.activity {
                Text(activity.description).font(.callout).foregroundStyle(Theme.inkSecondary)
                if let fraction = activity.fraction {
                    ProgressView(value: fraction).accessibilityLabel("当前任务进度")
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("当前任务进行中")
                }
            }
            Divider().padding(.vertical, 2)
            Text("批量进度").font(.callout.weight(.semibold))
            ProgressView(value: Double(session.results.count), total: Double(max(1, session.batch.count)))
                .accessibilityLabel("批量任务进度")
            if task == .storage {
                Button(session.cancellingStorageRecovery ? "正在取消…" : "取消回收", action: session.cancelStorageRecovery)
                    .disabled(session.cancellingStorageRecovery)
            }
        }
        .frame(maxWidth: 510, alignment: .leading)
    }

    private var batchSummary: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("维护结果").font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ForEach(session.batch) { task in
                if let result = session.results[task] {
                    Divider()
                    HStack(alignment: .top, spacing: 9) {
                        rowStatus(task).frame(width: 17)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title).font(.callout.weight(.semibold))
                            Text(result.message).font(.callout).foregroundStyle(Theme.inkSecondary).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 510, alignment: .leading)
    }

    @ViewBuilder private func rowStatus(_ task: MaintenanceTask) -> some View {
        if session.current == task {
            ProgressView().controlSize(.mini).accessibilityLabel("正在运行")
        } else if session.pending.contains(task) {
            Image(systemName: "clock").foregroundStyle(Theme.inkTertiary).accessibilityLabel("等待运行")
        } else if let result = session.results[task] {
            switch result {
            case .completed:
                Image(systemName: "checkmark.circle").foregroundStyle(Theme.success).accessibilityLabel("已完成")
            case .skipped:
                Image(systemName: "minus.circle").foregroundStyle(Theme.inkTertiary).accessibilityLabel("已跳过")
            case .failed:
                Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.caution).accessibilityLabel("未完成")
            }
        }
    }

    private var taskDetail: some View {
        VStack(alignment: .leading, spacing: 13) {
            taskIcon(focused.symbol)
            Text(focused.title).font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(focused.description).font(.callout).foregroundStyle(Theme.inkSecondary)
                .lineSpacing(4).frame(maxWidth: 510, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if focused == .storage, let reclaimable = session.reclaimableBytes {
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(clamping: reclaimable), countStyle: .file)
                Label("系统估计可额外回收约 \(bytes)", systemImage: "internaldrive")
                    .font(.callout).monospacedDigit()
            }

            Divider().padding(.vertical, 2)
            if let date = session.lastRun[focused.id] {
                Text("上次成功运行 \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.callout).foregroundStyle(Theme.inkSecondary)
            } else {
                Text("尚未运行").font(.callout).foregroundStyle(Theme.inkSecondary)
            }
            resultDetail
        }
    }

    @ViewBuilder private var resultDetail: some View {
        if let result = session.results[focused] {
            switch result {
            case .completed(let message):
                Label(message, systemImage: "checkmark.circle").font(.callout).foregroundStyle(Theme.success)
            case .skipped(let message):
                Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(Theme.inkSecondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.cautionText)
                    .textSelection(.enabled)
                if focused == .mail && message.contains("完全磁盘访问权限") {
                    Button("打开完全磁盘访问设置", action: FullDiskAccess.openSettings)
                }
            }
        }
    }

    private var footerLabel: String {
        if let current = session.current { return "正在运行\(current.title)…" }
        if !selected.isEmpty { return "已选择 \(selected.count) 项任务" }
        guard !session.results.isEmpty else { return runsRAMDirectly ? "" : "勾选要运行的任务" }
        var completed = 0, skipped = 0, failed = 0
        for result in session.results.values {
            switch result {
            case .completed: completed += 1
            case .skipped: skipped += 1
            case .failed: failed += 1
            }
        }
        return "\(completed) 项完成 · \(skipped) 项跳过 · \(failed) 项未完成"
    }

    private var confirmationMessage: String {
        var lines = MaintenanceTask.allCases.filter { selected.contains($0) }.map(\.title)
        if selected.contains(.mail) { lines.append("请先退出“邮件”。") }
        if selected.contains(.permissions) { lines.append("权限修复会重置当前用户个人文件夹的权限。") }
        if selected.contains(.snapshots) { lines.append("快照瘦身会移除部分本地恢复点。") }
        if selected.contains(where: \.requiresAdministrator) {
            lines.append("首次启用时，macOS 会要求授权安装 Clero 维护代理。后续维护批次将复用代理。")
        }
        return lines.joined(separator: "\n")
    }
}
