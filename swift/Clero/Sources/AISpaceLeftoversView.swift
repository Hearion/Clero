import AppKit
import SwiftUI

enum AISpaceLeftoverText {
    /// The sentence under a group heading of the worktrees source, in place of the tools' wording.
    static func worktreeExplanation(_ safety: AISafety) -> String {
        switch safety {
        case .optional: return "没有未提交的改动，也没有未合并的提交。移除后进废纸篓，分支仍留在仓库里。"
        case .protected: return "有未提交的改动、未合并的提交、正在使用，或最近 24 小时内改过的工作树，Clero 不会清理。"
        default: return safety.explanation
        }
    }

    static let processRule = "这些开发服务器还在监听本地端口，但启动它们的终端或智能体已经不在了：没有控制终端，"
        + "往上找不到应用、登录项或终端复用器，并且已经运行超过 1 小时。数据库、Docker 和应用自带的进程不会列在这里。"
}

// MARK: - Store

extension AISpaceStore {
    /// Looks for leftover development servers again; called with every scan of the page.
    func refreshLeftovers() {
        Task { [weak self] in
            let found = await AgentLeftovers.scan()
            guard let self, !self.leftovers.ending else { return }
            self.leftovers.processes = found
            self.leftovers.selection.formIntersection(found.map(\.pid))
        }
    }

    /// Ends the given processes: asks them to quit, or kills them when `force`. The ones that ignore the
    /// request are kept in `leftovers.stubborn`, so the page can offer to force them.
    func endLeftovers(_ targets: [AgentLeftoverProcess], force: Bool) async {
        guard !leftovers.ending, !targets.isEmpty else { return }
        leftovers.ending = true
        leftovers.stubborn = []
        leftovers.message = nil
        let running = await AgentLeftovers.end(targets, force: force)
        let found = await AgentLeftovers.scan()
        leftovers.ending = false
        leftovers.processes = found
        leftovers.selection.formIntersection(found.map(\.pid))
        let remaining = AgentLeftovers.stillLeftover(targets, in: found)
        let stubborn = AgentLeftovers.stillLeftover(running, in: found)
        var message = targets.count > remaining.count ? "已结束 \(targets.count - remaining.count) 个进程。" : ""
        if force, !stubborn.isEmpty { message += "有 \(stubborn.count) 个进程没能结束。" }
        leftovers.message = message.isEmpty ? nil : message
        if !force { leftovers.stubborn = stubborn }
    }
}

// MARK: - Source row

/// The leftover processes in the source list: no checkbox and no size, a count and the memory they hold.
struct AISpaceLeftoverSourceRow: View {
    let entry: AISpaceEntry
    @ObservedObject var space: AISpaceStore
    let selected: Bool

    var body: some View {
        let processes = space.leftovers.processes
        HStack(spacing: 10) {
            Color.clear.frame(width: 16, height: 16)
            AISpaceIcon(entry: entry, side: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).lineLimit(1)
                Text("仍在监听本地端口").font(.caption).foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(processes.count) 个").font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                Text(humanSize(processes.reduce(0) { $0 + $1.memory })).font(.caption).monospacedDigit()
                    .foregroundStyle(Theme.inkTertiary)
            }
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .tag(entry.id)
        .inventoryRow(selected: selected)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Inspector

/// The leftover development servers with what each one runs, and the button that ends the checked ones.
struct AISpaceLeftoversView: View {
    @ObservedObject var space: AISpaceStore
    @State private var confirming = false

    private var state: AgentLeftoverState { space.leftovers }

    var body: some View {
        let processes = state.processes
        let selected = state.selected
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heading(selected)
                InspectorMetrics(metrics: [
                    .init(value: processes.count.formatted(), caption: "进程"),
                    .init(value: humanSize(processes.reduce(0) { $0 + $1.memory }), caption: "占用内存"),
                    .init(value: processes.map(\.elapsed).max().map(AgentLeftovers.durationText), caption: "最久运行"),
                ])
                Text(AISpaceLeftoverText.processRule).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = state.message {
                    Label(message, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                }
                list(processes)
            }
            .padding(Theme.inspectorPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert(selected.count == 1 ? "结束 \(selected[0].name)？" : "结束 \(selected.count) 个进程？", isPresented: $confirming) {
            Button("结束", role: .destructive) { Task { await space.endLeftovers(selected, force: false) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("Clero 会请它们正常退出。没保存到磁盘的状态会丢失，占用的端口会空出来。\n\n"
                 + selected.prefix(8).map(\.title).joined(separator: "\n"))
        }
    }

    private func heading(_ selected: [AgentLeftoverProcess]) -> some View {
        HStack(alignment: .center, spacing: 13) {
            if let entry = state.entries(home: FileManager.default.homeDirectoryForCurrentUser).first {
                AISpaceIcon(entry: entry, side: 52)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("遗留进程").font(Theme.detailTitle).tracking(-0.45).lineLimit(1).accessibilityAddTraits(.isHeader)
                Text("没人管的开发服务器").font(.callout).foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if state.ending {
                ProgressView().controlSize(.small)
                Text("正在结束…").font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
            }
            Button { confirming = true } label: {
                Label(selected.isEmpty ? "结束所选" : "结束所选 \(selected.count) 个", systemImage: "xmark.circle")
            }
            .buttonStyle(WorkspaceButtonStyle(prominent: true))
            .disabled(selected.isEmpty || state.ending)
            .help("让勾选的进程正常退出；几秒后还在运行的，可以再选择强制结束")
        }
        // The second question hangs on its own view: one view shows one alert.
        .alert("有 \(state.stubborn.count) 个进程没有退出", isPresented: Binding(
            get: { !state.stubborn.isEmpty }, set: { if !$0 { space.leftovers.stubborn = [] } })) {
            Button("强制结束", role: .destructive) {
                let targets = state.stubborn
                Task { await space.endLeftovers(targets, force: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("它们没有响应退出请求。强制结束不给进程收尾的机会。\n\n" + state.stubborn.prefix(8).map(\.title).joined(separator: "\n"))
        }
    }

    private func list(_ processes: [AgentLeftoverProcess]) -> some View {
        let chosen = state.selection.count
        let check: AppRemovalCheck = chosen == 0 ? .none : chosen == processes.count ? .all : .some
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CheckBox(state: check, label: "选择全部遗留进程", enabled: !processes.isEmpty && !state.ending) {
                    space.leftovers.selection = check == .all ? [] : Set(processes.map(\.pid))
                }
                Text("开发服务器").font(.system(size: 13, weight: .semibold))
                Text(processes.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                Spacer()
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(processes.enumerated()), id: \.element.id) { index, process in
                    if index > 0 { Divider().padding(.leading, 62) }
                    row(process)
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardEdge))
        }
    }

    private func row(_ process: AgentLeftoverProcess) -> some View {
        let selection = Binding(get: { state.selection.contains(process.pid) }, set: { isOn in
            if isOn { space.leftovers.selection.insert(process.pid) } else { space.leftovers.selection.remove(process.pid) }
        })
        let folder = process.directory.map { ($0 as NSString).abbreviatingWithTildeInPath }
        return HStack(spacing: 10) {
            CheckBox(isOn: selection, label: process.title, enabled: !state.ending)
            Image(systemName: "terminal")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.inkSecondary)
                .frame(width: 26, height: 26)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(process.title).lineLimit(1).truncationMode(.middle)
                Text(folder ?? "工作目录未知").font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text("已运行 \(AgentLeftovers.durationText(process.elapsed))").font(.system(size: 12))
                    .monospacedDigit().foregroundStyle(Theme.inkSecondary)
                Text("内存 \(humanSize(process.memory))").font(.system(size: 10.5)).monospacedDigit()
                    .foregroundStyle(Theme.inkTertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contentShape(Rectangle())
        .help("进程 \(process.pid)\n\(process.command)")
        .contextMenu {
            if let directory = process.directory {
                Button("在访达中显示项目目录") { FileInspectionActions.reveal(URL(fileURLWithPath: directory)) }
            }
            Button("拷贝命令行") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(process.command, forType: .string)
            }
        }
    }
}
