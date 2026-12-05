import AppKit
import Combine
import Darwin
import Foundation

enum MaintenanceTask: String, CaseIterable, Identifiable {
    case ram, storage, dns, mail, spotlight, permissions, snapshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ram: return "释放 RAM"
        case .storage: return "释放可清除空间"
        case .dns: return "刷新 DNS 缓存"
        case .mail: return "加速邮件"
        case .spotlight: return "为“聚焦”重建索引"
        case .permissions: return "修复磁盘权限"
        case .snapshots: return "时间机器快照瘦身"
        }
    }

    var symbol: String {
        switch self {
        case .ram: return "memorychip"
        case .storage: return "internaldrive"
        case .dns: return "network"
        case .mail: return "envelope"
        case .spotlight: return "magnifyingglass"
        case .permissions: return "wrench.and.screwdriver"
        case .snapshots: return "clock.arrow.circlepath"
        }
    }

    var description: String {
        switch self {
        case .ram: return "让 macOS 回收可释放的内存缓存。完成后会显示空闲内存的变化。"
        case .storage: return "让 macOS 回收启动磁盘上可清除的空间。系统会选择可回收的数据，可能会提示是否移除一些本地快照。"
        case .dns: return "清除本机已缓存的 DNS 查询结果。域名刚更换地址，或同一网站只有这台 Mac 无法访问时，可以尝试刷新。"
        case .mail: return "整理“邮件”的 Envelope Index 数据库，并将邮件文件重新提交给 Spotlight。运行前请退出“邮件”。Clero 可能需要完全磁盘访问权限才能读取索引。"
        case .spotlight: return "请求 macOS 重新编制启动磁盘的搜索索引。索引会在后台继续重建，期间部分搜索结果可能暂时缺失。"
        case .permissions: return "使用 macOS 的权限修复工具重置当前用户个人文件夹的权限。遇到无法打开、移动或删除自己文件的情况时，可以运行此任务。"
        case .snapshots: return "请求 Time Machine 从启动磁盘的本地快照回收约 1 GB。系统会决定保留哪些快照，移除快照后将无法从该本地时间点恢复。"
        }
    }

    var requiresAdministrator: Bool {
        switch self {
        case .dns, .spotlight, .permissions: return true
        case .ram, .storage, .mail, .snapshots: return false
        }
    }

    var target: String {
        switch self {
        case .ram: return "系统内存缓存"
        case .storage: return "启动磁盘的可清除空间"
        case .dns: return "macOS DNS 缓存"
        case .mail: return "邮件的 Envelope Index 数据库"
        case .spotlight: return "启动磁盘的 Spotlight 索引"
        case .permissions: return "当前用户的个人文件夹"
        case .snapshots: return "启动磁盘的 Time Machine 本地快照"
        }
    }

    var runningDescription: String {
        switch self {
        case .ram: return "正在读取系统内存状态…"
        case .storage: return "正在读取磁盘可用空间…"
        case .dns: return "正在请求 macOS 刷新 DNS 缓存…"
        case .mail: return "正在检查并整理邮件索引…"
        case .spotlight: return "正在检查启动磁盘的索引状态…"
        case .permissions: return "正在请求 macOS 重置个人文件夹的权限…"
        case .snapshots: return "正在查找 Time Machine 本地快照…"
        }
    }
}

@MainActor
final class MaintenanceSession: ObservableObject {
    struct Activity {
        let description: String
        let fraction: Double?
        let target: String?

        init(_ description: String, fraction: Double? = nil, target: String? = nil) {
            self.description = description
            self.fraction = fraction.map { min(1, max(0, $0)) }
            self.target = target
        }
    }

    enum Result {
        case completed(String), skipped(String), failed(String)

        var message: String {
            switch self {
            case .completed(let message), .skipped(let message), .failed(let message): return message
            }
        }
    }

    @Published private(set) var current: MaintenanceTask?
    @Published private(set) var activity: Activity?
    @Published private(set) var batch: [MaintenanceTask] = []
    @Published private(set) var pending = Set<MaintenanceTask>()
    @Published private(set) var results: [MaintenanceTask: Result] = [:]
    @Published private(set) var lastRun: [String: Date]
    @Published private(set) var reclaimableBytes: UInt64?
    @Published private(set) var cancellingStorageRecovery = false
    private var storageRecovery: PurgeableSpaceRecovery?
    private var readingStorage = false

    private let defaults: UserDefaults
    private static let historyKey = "maintenance.lastRun"

    var isRunning: Bool { current != nil || !pending.isEmpty }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.lastRun = defaults.dictionary(forKey: Self.historyKey) as? [String: Date] ?? [:]
    }

    func refreshStorage() async {
        guard !readingStorage else { return }
        readingStorage = true
        reclaimableBytes = await Task.detached(priority: .utility) { PurgeableSpaceRecovery.estimate() }.value
        readingStorage = false
    }

    func run(_ selection: Set<MaintenanceTask>) {
        let tasks = MaintenanceTask.allCases.filter { selection.contains($0) }
        guard !isRunning, !tasks.isEmpty else { return }
        let standard = tasks.filter { !$0.requiresAdministrator }
        let administrative = tasks.filter(\.requiresAdministrator)
        batch = standard + administrative
        pending = Set(tasks)
        results.removeAll()
        Task {
            for task in standard {
                begin(task)
                complete(task, with: await execute(task))
            }
            await runAdministrativeTasks(administrative)
            current = nil
            activity = nil
            await refreshStorage()
        }
    }

    private func begin(_ task: MaintenanceTask) {
        current = task
        activity = Activity(task.runningDescription)
        pending.remove(task)
    }

    private func complete(_ task: MaintenanceTask, with result: Result) {
        pending.remove(task)
        results[task] = result
        if case .completed = result {
            lastRun[task.id] = Date()
            defaults.set(lastRun, forKey: Self.historyKey)
        }
    }

    private func runAdministrativeTasks(_ tasks: [MaintenanceTask]) async {
        let userID = getuid()
        var ready: [MaintenanceTask] = []
        for task in tasks {
            current = task
            activity = Activity("正在检查此任务是否需要运行…")
            do {
                switch task {
                case .spotlight:
                    let status = try await command("/usr/bin/mdutil", ["-s", "/"], timeout: 15)
                    if String(decoding: status.data, as: UTF8.self).contains("Indexing disabled") {
                        complete(task, with: .skipped("启动磁盘的 Spotlight 索引已关闭。请先在系统设置中检查 Spotlight 的搜索隐私设置。"))
                        continue
                    }
                case .permissions where userID == 0:
                    complete(task, with: .skipped("请从要修复权限的用户账户运行此任务。"))
                    continue
                default: break
                }
                ready.append(task)
            } catch {
                complete(task, with: .failed(error.localizedDescription))
            }
        }
        guard let first = ready.first else { return }
        current = first
        activity = Activity("正在连接 Clero 维护代理…")

        do {
            let agent = try await MaintenanceAgentClient.connect(userID: userID) {
                activity = Activity("正在等待 macOS 授权安装 Clero 维护代理…")
            }
            for task in ready {
                begin(task)
                guard let operation = MaintenanceAgentService.Operation(rawValue: task.rawValue) else {
                    complete(task, with: .failed("维护代理不支持此项任务。"))
                    continue
                }
                if task == .spotlight { activity = Activity("正在向 macOS 提交索引重建请求…") }
                do {
                    let output = try await agent.perform(operation)
                    complete(task, with: administrativeResult(for: task, status: output.status, detail: output.detail))
                } catch {
                    complete(task, with: .failed("维护代理连接中断。\(error.localizedDescription)"))
                }
            }
        } catch is MaintenanceAgentInstallation.Cancelled {
            for task in ready { complete(task, with: .skipped("已取消安装维护代理。")) }
        } catch {
            for task in ready { complete(task, with: .failed(error.localizedDescription)) }
        }
    }

    private func administrativeResult(for task: MaintenanceTask, status: Int32, detail: String = "") -> Result {
        if status != 0 {
            let message = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? "系统工具执行失败（\(status)）。" : message)
        }
        switch task {
        case .dns: return .completed("DNS 缓存已刷新。")
        case .spotlight: return .completed("重建请求已提交。索引由 macOS 在后台更新。")
        case .permissions: return .completed("当前用户个人文件夹的权限已修复。")
        default: return .failed("系统工具返回了意外的维护任务。")
        }
    }

    func dismissBatch() {
        if !isRunning { batch.removeAll() }
    }

    func cancelStorageRecovery() {
        guard let storageRecovery, !cancellingStorageRecovery else { return }
        cancellingStorageRecovery = true
        activity = Activity("正在等待 macOS 停止空间回收…")
        storageRecovery.cancel()
    }

    private func execute(_ task: MaintenanceTask) async -> Result {
        do {
            switch task {
            case .ram:
                let outcome = try await RAMRecovery.run { [weak self] progress in
                    await self?.updateRAMProgress(progress)
                }
                guard let outcome else {
                    return .skipped("系统内存压力偏高或余量不足，已跳过。")
                }
                let threshold = Int64(1_024 * 1_024)
                if outcome.cacheDecrease >= threshold {
                    let bytes = ByteCountFormatter.string(fromByteCount: outcome.cacheDecrease, countStyle: .memory)
                    return .completed("系统内存缓存减少约 \(bytes)。")
                }
                if outcome.freeMemoryIncrease >= threshold {
                    let bytes = ByteCountFormatter.string(fromByteCount: outcome.freeMemoryIncrease, countStyle: .memory)
                    return .completed("空闲内存增加约 \(bytes)。")
                }
                return .completed("回收已结束，内存缓存无明显减少。")
            case .storage:
                let recovery = PurgeableSpaceRecovery()
                storageRecovery = recovery
                defer {
                    storageRecovery = nil
                    cancellingStorageRecovery = false
                }
                let outcome = try await recovery.run { [weak self] progress in
                    guard let self, !self.cancellingStorageRecovery else { return }
                    let current = ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.recovered), countStyle: .file)
                    let target = ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.requested), countStyle: .file)
                    self.activity = Activity("可用空间已增加 \(current)，预计可回收 \(target)。",
                                             fraction: Double(progress.recovered) / Double(progress.requested))
                }
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(clamping: outcome.recovered), countStyle: .file)
                if outcome.cancelled {
                    return .skipped(outcome.recovered > 0 ? "回收已停止，取消前释放了约 \(bytes)。" : "已取消储存空间回收。")
                }
                guard outcome.recovered > 0 else { return .skipped("本次未回收更多空间。") }
                return .completed(outcome.reachedTarget ? "已回收约 \(bytes) 可清除空间。" : "已回收约 \(bytes)，低于系统的初始估算。")
            case .mail:
                if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty {
                    return .skipped("请退出“邮件”，然后重新运行加速邮件。")
                }
                guard try await MailIndexMaintenance.optimize(in: FileManager.default.homeDirectoryForCurrentUser, report: { [weak self] mailDirectory in
                    self?.activity = Activity("邮件数据库已整理，正在将邮件文件提交给 Spotlight…",
                                              fraction: 0.5, target: mailDirectory.path)
                }) else {
                    return .skipped("找不到“邮件”的 Envelope Index。请先在“邮件”中设置账户。")
                }
                return .completed("邮件数据库已整理，邮件文件已提交给 Spotlight。")
            case .snapshots:
                return try await thinLocalSnapshots()
            case .dns, .spotlight, .permissions:
                return .failed("此维护任务需要通过管理员批次执行。")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func updateRAMProgress(_ progress: RAMRecovery.Progress) {
        if progress.measuring {
            activity = Activity("正在释放临时缓冲区并核对回收结果…")
        } else {
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(progress.allocated), countStyle: .memory)
            let limit = ByteCountFormatter.string(fromByteCount: Int64(progress.limit), countStyle: .memory)
            activity = Activity("正在请求系统回收缓存，已处理 \(bytes) 临时缓冲区，上限为 \(limit)。",
                                fraction: Double(progress.allocated) / Double(progress.limit))
        }
    }

    private func localSnapshots() async throws -> Set<Substring> {
        let listing = try await command("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 30)
        let lines = String(decoding: listing.data, as: UTF8.self).split(whereSeparator: \.isNewline)
        return Set(lines.filter { $0.hasPrefix("com.apple.TimeMachine.") })
    }

    private func thinLocalSnapshots() async throws -> Result {
        let before = try await localSnapshots()
        guard !before.isEmpty else { return .skipped("启动磁盘上没有可清理的 Time Machine 本地快照。") }
        activity = Activity("正在请求 Time Machine 从启动磁盘回收约 1 GB…")
        try await command("/usr/bin/tmutil", ["thinlocalsnapshots", "/", "1073741824", "3"], timeout: 600)
        activity = Activity("正在核对剩余的本地快照…")
        guard let after = try? await localSnapshots() else {
            return .skipped("已提交快照瘦身请求，暂时无法核实结果。")
        }
        let removed = before.subtracting(after).count
        guard removed > 0 else { return .skipped("系统未报告移除本地快照。") }
        return .completed("系统已移除 \(removed) 个本地快照。")
    }

    @discardableResult
    private func command(_ path: String, _ arguments: [String], timeout: TimeInterval? = nil) async throws -> CommandResult {
        let result = try await ProcessCommand.run(URL(fileURLWithPath: path), arguments: arguments,
                                                  environment: ["LC_ALL": "C"], timeout: timeout)
        guard result.status == 0 else {
            let log = result.error.isEmpty ? String(decoding: result.data.suffix(2_048), as: UTF8.self) : result.error
            let detail = log.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandFailure(detail.isEmpty ? "系统工具执行失败（\(result.status)）。" : detail)
        }
        return result
    }
}
