import SwiftUI

// MARK: - Task metadata used by the page

extension MaintenanceTask {
    enum Group: Int, CaseIterable, Identifiable {
        case reclaim, repair, index

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .reclaim: return "回收空间与内存"
            case .repair: return "修复与刷新"
            case .index: return "重建索引"
            }
        }

        var tasks: [MaintenanceTask] { MaintenanceTask.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .ram, .storage, .snapshots: return .reclaim
        case .permissions, .dns: return .repair
        case .mail, .spotlight: return .index
        }
    }

    /// One colour per task, drawn as the same gradient tile the sidebar uses.
    var tint: Color {
        switch self {
        case .ram: return Color(red: 0.16, green: 0.55, blue: 0.93)
        case .storage: return Color(red: 0.36, green: 0.42, blue: 0.95)
        case .snapshots: return Color(red: 0.46, green: 0.38, blue: 0.86)
        case .permissions: return Color(red: 0.93, green: 0.55, blue: 0.16)
        case .dns: return Color(red: 0.10, green: 0.66, blue: 0.62)
        case .mail: return Color(red: 0.18, green: 0.62, blue: 0.93)
        case .spotlight: return Color(red: 0.52, green: 0.52, blue: 0.60)
        }
    }

    var duration: String {
        switch self {
        case .ram, .dns: return "几秒钟"
        case .storage, .snapshots: return "最多 10 分钟"
        case .permissions: return "几分钟，个人文件夹很大时更久"
        case .mail: return "取决于邮件数量"
        case .spotlight: return "提交只需几秒，重建在后台进行"
        }
    }

    /// What the user gives up, if anything. Nil when the task changes nothing they would miss.
    var caution: String? {
        switch self {
        case .storage: return "macOS 可能移除部分本地快照。"
        case .snapshots: return "被移除的本地快照无法再用于恢复。"
        case .mail: return "运行前请退出“邮件”。"
        case .spotlight: return "重建完成前，部分搜索结果可能暂时缺失。"
        case .permissions: return "会重置个人文件夹中自定义的访问权限。"
        case .ram, .dns: return nil
        }
    }
}

/// The gradient tile with a white glyph shared by the sidebar, this page and the menu bar overview.
struct TintTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.8), tint], startPoint: .top, endPoint: .bottom))
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Page

struct MaintenancePane: View {
    @ObservedObject var session: MaintenanceSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focused: MaintenanceTask = .ram
    @State private var selected = Set<MaintenanceTask>()
    @State private var confirming = false
    @State private var agentInstalled = MaintenanceAgentInstallation.isInstalled
    @State private var removingAgent = false
    @State private var agentMessage: String?

    var body: some View {
        WorkspaceSplit {
            inventory
        } inspector: {
            inspector
        }
        .task { await session.refreshStorage() }
        // Picking another task after a finished batch shows that task instead of the old results.
        .onChange(of: focused) { _ in
            if !session.isRunning { session.dismissBatch() }
        }
        .onChange(of: session.isRunning) { running in
            if !running { agentInstalled = MaintenanceAgentInstallation.isInstalled }
        }
        .confirmationDialog(confirmationTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button("运行") { run(selected) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(confirmationMessage)
        }
    }

    // MARK: Inventory

    private var inventory: some View {
        VStack(spacing: 0) {
            PaneBar(title: "维护任务", count: MaintenanceTask.allCases.count.formatted()) {
                Button(selected.count == MaintenanceTask.allCases.count ? "清除" : "全选") {
                    if selected.count == MaintenanceTask.allCases.count { selected.removeAll() }
                    else { selected = Set(MaintenanceTask.allCases) }
                    session.dismissBatch()
                }
                .buttonStyle(.borderless).font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accentText)
                .opacity(session.isRunning ? 0.4 : 1)
                .disabled(session.isRunning)
            }
            WorkspaceRule()
            List(selection: Binding<MaintenanceTask?>(get: { focused }, set: { task in
                guard let task else { return }
                focused = task
            })) {
                ForEach(MaintenanceTask.Group.allCases) { group in
                    Section {
                        ForEach(group.tasks) { task in
                            taskRow(task)
                                .tag(task)
                                .inventoryRow(selected: focused == task)
                        }
                    } header: {
                        Text(group.title).font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }
            }
            .listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
            if agentInstalled { agentStrip }
            WorkspaceFooter {
                Text(footerLabel).font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button(selected.isEmpty ? "运行" : "运行 \(selected.count) 项") { confirming = true }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .disabled(selected.isEmpty || session.isRunning)
            }
        }
    }

    private func taskRow(_ task: MaintenanceTask) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { selected.contains(task) }, set: { checked in
                if checked { selected.insert(task) } else { selected.remove(task) }
                session.dismissBatch()
            })) { Text("选择\(task.title)") }
                .labelsHidden().toggleStyle(.checkbox)
                .disabled(session.isRunning)
            TintTile(symbol: task.symbol, tint: task.tint, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                rowCaption(task)
            }
            Spacer(minLength: 4)
            if task.requiresAdministrator {
                Image(systemName: "lock.fill").font(.system(size: 9.5))
                    .foregroundStyle(Theme.inkTertiary)
                    .help("需要管理员授权").accessibilityLabel("需要管理员授权")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func rowCaption(_ task: MaintenanceTask) -> some View {
        Group {
            if session.current == task {
                Text("正在运行…").foregroundStyle(Theme.accentText)
            } else if session.pending.contains(task) {
                Text("等待中").foregroundStyle(Theme.inkTertiary)
            } else if let result = session.results[task] {
                switch result {
                case .completed: Text("已完成").foregroundStyle(Theme.success)
                case .skipped: Text("已跳过").foregroundStyle(Theme.inkTertiary)
                case .failed: Text("未完成").foregroundStyle(Theme.cautionText)
                }
            } else if let date = session.lastRun[task.id] {
                Text("上次 " + date.formatted(.relative(presentation: .named))).foregroundStyle(Theme.inkTertiary)
            } else {
                Text("尚未运行").foregroundStyle(Theme.inkTertiary)
            }
        }
        .font(.system(size: 11)).lineLimit(1)
    }

    /// The root helper is visible and removable, so uninstalling Clero never leaves it behind unnoticed.
    private var agentStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            WorkspaceRule()
            HStack(spacing: 8) {
                Image(systemName: "lock.shield").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("维护代理已安装").font(.system(size: 11.5, weight: .semibold))
                    Text("用于需要管理员权限的任务，空闲时自动退出。")
                        .font(Theme.meta).foregroundStyle(Theme.inkTertiary).lineLimit(2)
                }
                Spacer(minLength: 4)
                Button(removingAgent ? "正在移除…" : "移除…") { removeAgent() }
                    .buttonStyle(ChipButtonStyle())
                    .disabled(removingAgent || session.isRunning)
                    .help("停止并删除 /Library 中的 Clero 维护代理")
            }
            if let agentMessage {
                Text(agentMessage).font(Theme.meta).foregroundStyle(Theme.cautionText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 9)
        .background(Theme.surface)
    }

    private func removeAgent() {
        removingAgent = true
        agentMessage = nil
        Task {
            do {
                try await MaintenanceAgentInstallation.uninstall()
            } catch is MaintenanceAgentInstallation.Cancelled {
            } catch {
                agentMessage = error.localizedDescription
            }
            removingAgent = false
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                agentInstalled = MaintenanceAgentInstallation.isInstalled
            }
        }
    }

    // MARK: Inspector

    @ViewBuilder private var inspector: some View {
        if !session.batch.isEmpty {
            runSheet
        } else {
            taskDetail(focused)
                .id(focused)
                .selectionReveal(focused)
        }
    }

    private func taskDetail(_ task: MaintenanceTask) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    InspectorHeading(title: task.title, subtitle: task.target) {
                        TintTile(symbol: task.symbol, tint: task.tint, size: 48)
                    }
                    Text(task.description).font(.system(size: 13)).foregroundStyle(Theme.inkSecondary)
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    MaintenanceReading(task: task, session: session)
                    facts(task)
                    if let result = session.results[task] { resultBanner(result, task: task) }
                }
                .padding(Theme.inspectorPadding)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            WorkspaceFooter {
                Spacer()
                Button("立即运行") {
                    if task.requiresAdministrator || task.caution != nil {
                        selected = [task]
                        confirming = true
                    } else {
                        run([task])
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(session.isRunning)
            }
        }
    }

    private func facts(_ task: MaintenanceTask) -> some View {
        VStack(spacing: 0) {
            fact("clock", "所需时间", task.duration)
            WorkspaceRule().padding(.leading, 38)
            fact(task.requiresAdministrator ? "lock" : "person", "权限",
                 task.requiresAdministrator ? "需要管理员授权，由维护代理执行" : "以当前用户身份运行")
            if let caution = task.caution {
                WorkspaceRule().padding(.leading, 38)
                fact("exclamationmark.triangle", "注意", caution, tone: Theme.cautionText)
            }
            WorkspaceRule().padding(.leading, 38)
            fact("checkmark.circle", "上次成功运行",
                 session.lastRun[task.id].map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "尚未运行")
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline))
    }

    private func fact(_ symbol: String, _ title: String, _ value: String, tone: Color = Theme.inkPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.inkTertiary).frame(width: 16).accessibilityHidden(true)
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                .frame(width: 82, alignment: .leading)
            Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func resultBanner(_ result: MaintenanceSession.Result, task: MaintenanceTask) -> some View {
        let (symbol, tint, wash): (String, Color, Color) = {
            switch result {
            case .completed: return ("checkmark.circle.fill", Theme.success, Theme.successSoft)
            case .skipped: return ("minus.circle.fill", Theme.inkSecondary, Theme.inset)
            case .failed: return ("exclamationmark.circle.fill", Theme.cautionText, Theme.cautionSoft)
            }
        }()
        VStack(alignment: .leading, spacing: 8) {
            Label(result.message, systemImage: symbol)
                .font(.system(size: 12.5)).foregroundStyle(tint).textSelection(.enabled)
            if case .failed(let message) = result, task == .mail, message.contains("完全磁盘访问权限") {
                Button("打开完全磁盘访问设置", action: FullDiskAccess.openSettings).buttonStyle(ChipButtonStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(wash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Run sheet

    /// A running or finished batch reads as a work order: each task in the order it runs, joined by a rail.
    private var runSheet: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(session.isRunning ? "正在维护" : "维护结果")
                            .font(Theme.detailTitle).tracking(-0.45).accessibilityAddTraits(.isHeader)
                        Text(runSummary).font(.callout).foregroundStyle(Theme.inkTertiary)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(session.batch.enumerated()), id: \.element) { index, task in
                            RunStep(task: task, number: index + 1, isLast: index == session.batch.count - 1,
                                    session: session)
                        }
                    }
                }
                .padding(Theme.inspectorPadding)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            WorkspaceFooter {
                if session.isRunning {
                    ProgressView(value: Double(session.results.count), total: Double(max(1, session.batch.count)))
                        .frame(width: 140).accessibilityLabel("批量进度")
                    Text("\(session.results.count) / \(session.batch.count)")
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.inkSecondary)
                    Spacer()
                    if session.current == .storage {
                        Button(session.cancellingStorageRecovery ? "正在停止…" : "停止回收", action: session.cancelStorageRecovery)
                            .buttonStyle(WorkspaceButtonStyle())
                            .disabled(session.cancellingStorageRecovery)
                    }
                } else {
                    Spacer()
                    Button("完成") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { session.dismissBatch() }
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var runSummary: String {
        if let current = session.current { return "正在运行“\(current.title)”，其余任务会依次进行。" }
        return footerLabel
    }

    // MARK: Actions and copy

    private func run(_ tasks: Set<MaintenanceTask>) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { session.run(tasks) }
        selected.removeAll()
    }

    private var footerLabel: String {
        if session.isRunning, let current = session.current { return "正在运行\(current.title)" }
        if !session.batch.isEmpty, !session.results.isEmpty {
            var completed = 0, skipped = 0, failed = 0
            for result in session.results.values {
                switch result {
                case .completed: completed += 1
                case .skipped: skipped += 1
                case .failed: failed += 1
                }
            }
            return [completed > 0 ? "\(completed) 项完成" : nil, skipped > 0 ? "\(skipped) 项跳过" : nil,
                    failed > 0 ? "\(failed) 项未完成" : nil].compactMap { $0 }.joined(separator: "，")
        }
        return selected.isEmpty ? "勾选要一起运行的任务" : "已选择 \(selected.count) 项"
    }

    private var confirmationTitle: String {
        selected.count == 1 ? "运行“\(selected.first!.title)”？" : "运行 \(selected.count) 项维护任务？"
    }

    private var confirmationMessage: String {
        let tasks = MaintenanceTask.allCases.filter { selected.contains($0) }
        var lines = tasks.compactMap(\.caution)
        if tasks.contains(where: \.requiresAdministrator) {
            lines.append(agentInstalled
                ? "需要管理员权限的任务由维护代理执行。Clero 更新或重新构建后，macOS 可能会再要求授权一次。"
                : "macOS 会要求授权安装 Clero 维护代理，之后的维护会复用它。")
        }
        return lines.isEmpty ? "任务会按顺序运行，完成后显示每项结果。" : lines.joined(separator: "\n")
    }
}

// MARK: - Pieces

/// A live figure that tells whether a task is worth running right now.
private struct MaintenanceReading: View {
    private struct Sampling: Hashable { let task: MaintenanceTask; let active: Bool }
    @Environment(\.isEnabled) private var isActive
    let task: MaintenanceTask
    @ObservedObject var session: MaintenanceSession
    @State private var usage: SystemUsage?

    var body: some View {
        Group {
            switch task {
            case .ram:
                meter("已用内存", capacity: usage?.memory, style: .memory)
            case .storage:
                if let bytes = session.reclaimableBytes {
                    reading(value: ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file),
                            caption: "macOS 估计可额外回收", tint: task.tint)
                }
            case .snapshots, .permissions, .spotlight:
                meter("启动磁盘", capacity: usage?.storage?.capacity, style: .file)
            case .dns, .mail:
                EmptyView()
            }
        }
        // A page once opened stays mounted but disabled when another one is in front; it stops sampling then.
        .task(id: Sampling(task: task, active: isActive)) {
            guard isActive, task == .ram || task == .snapshots || task == .permissions || task == .spotlight else { return }
            let sampler = SystemUsageSampler()
            while !Task.isCancelled {
                usage = await sampler.sample()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func reading(value: String, caption: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 30, weight: .semibold).monospacedDigit()).tracking(-0.6)
                .foregroundStyle(Theme.inkPrimary)
            Text(caption).font(.system(size: 12)).foregroundStyle(Theme.inkTertiary)
        }
    }

    @ViewBuilder private func meter(_ title: String, capacity: SystemCapacity?, style: ByteCountFormatter.CountStyle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(capacity.map { $0.fraction.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                    .font(.system(size: 30, weight: .semibold).monospacedDigit()).tracking(-0.6)
                Text(title).font(.system(size: 12)).foregroundStyle(Theme.inkTertiary)
                Spacer()
                if let capacity {
                    Text("可用 " + ByteCountFormatter.string(fromByteCount: capacity.available, countStyle: style))
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.inkSecondary)
                }
            }
            UsageBar(fraction: capacity?.fraction, tint: task.tint)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A thin capacity bar that turns amber past 85 percent.
struct UsageBar: View {
    let fraction: Double?
    var tint: Color = Theme.accent
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.inset)
                if let fraction {
                    Capsule()
                        .fill(fraction > 0.85 ? Theme.caution : tint)
                        .frame(width: max(height, geometry.size.width * min(1, fraction)))
                        .animation(.easeOut(duration: 0.4), value: fraction)
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// One step of the run sheet: number, tile, state and the live activity of the running task.
private struct RunStep: View {
    let task: MaintenanceTask
    let number: Int
    let isLast: Bool
    @ObservedObject var session: MaintenanceSession

    private enum State { case waiting, running, completed, skipped, failed }

    private var state: State {
        if session.current == task { return .running }
        switch session.results[task] {
        case .completed?: return .completed
        case .skipped?: return .skipped
        case .failed?: return .failed
        case nil: return .waiting
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                marker
                if !isLast {
                    Rectangle().fill(state == .waiting || state == .running ? Theme.hairline : Theme.success.opacity(0.35))
                        .frame(width: 2).frame(maxHeight: .infinity)
                }
            }
            .frame(width: 26)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TintTile(symbol: task.symbol, tint: task.tint, size: 22)
                        .opacity(state == .waiting ? 0.5 : 1)
                    Text(task.title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(state == .waiting ? Theme.inkTertiary : Theme.inkPrimary)
                    Spacer(minLength: 0)
                }
                detail
            }
            .padding(.bottom, isLast ? 0 : 20)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var marker: some View {
        ZStack {
            switch state {
            case .running:
                Circle().fill(Theme.accentSoft)
                ProgressView().controlSize(.small).scaleEffect(0.8)
            case .completed:
                Circle().fill(Theme.success)
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.onSuccess)
            case .failed:
                Circle().fill(Theme.caution)
                Image(systemName: "exclamationmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.onCaution)
            case .skipped:
                Circle().fill(Theme.inset)
                Image(systemName: "minus").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.inkSecondary)
            case .waiting:
                Circle().strokeBorder(Theme.hairline, lineWidth: 1.5)
                Text("\(number)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.inkTertiary)
            }
        }
        .frame(width: 26, height: 26)
    }

    @ViewBuilder private var detail: some View {
        switch state {
        case .running:
            if let activity = session.activity {
                Text(activity.description).font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let fraction = activity.fraction {
                    UsageBar(fraction: fraction, tint: task.tint, height: 5).frame(maxWidth: 360)
                }
                if let target = activity.target {
                    Text(target).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        case .waiting:
            Text(task.requiresAdministrator ? "等待中 · 需要管理员授权" : "等待中")
                .font(.system(size: 12)).foregroundStyle(Theme.inkTertiary)
        case .completed, .skipped, .failed:
            if let result = session.results[task] {
                Text(result.message).font(.system(size: 12))
                    .foregroundStyle(state == .failed ? Theme.cautionText : Theme.inkSecondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
