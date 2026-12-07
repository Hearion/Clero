import Foundation
import SwiftUI

/// The user's Trash as space that is not free yet. Files Clero moves there keep taking room until the Trash is
/// emptied, so the pages that put files there say how much is waiting and offer to empty it.
@MainActor
final class TrashBin: ObservableObject {
    /// What the Trash in the home folder holds, or nil while it has not been read or cannot be (reading it needs
    /// Full Disk Access).
    @Published private(set) var usage: Usage?
    @Published private(set) var emptying = false
    /// Why the last attempt to empty the Trash failed.
    @Published var failure: String?
    /// Called after the Trash was emptied, with the space that was in it.
    var didEmpty: ((Int64) -> Void)?

    struct Usage: Equatable {
        var size: Int64
        var items: Int
    }

    /// Below this the reminder is noise.
    static let worthMentioning: Int64 = 100 * 1_000_000

    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".Trash", isDirectory: true)

    private var reading: Task<Void, Never>?

    var isWorthEmptying: Bool { (usage?.size ?? 0) >= Self.worthMentioning && !emptying }

    func refresh() {
        reading?.cancel()
        reading = Task { [weak self] in
            let measured = await Task.detached(priority: .utility) { Self.measure() }.value
            guard !Task.isCancelled, let self else { return }
            self.usage = measured
        }
    }

    /// Empties the Trash through the Finder, the same as its own Empty Trash: every volume's Trash, locked items
    /// asked about by the Finder. The first time, macOS asks whether Clero may control the Finder.
    func empty() {
        guard !emptying else { return }
        emptying = true
        failure = nil
        let before = usage?.size ?? 0
        Task { [weak self] in
            let result = try? await ProcessCommand.run(URL(fileURLWithPath: "/usr/bin/osascript"),
                                                       arguments: ["-e", "tell application \"Finder\" to empty trash"],
                                                       timeout: 600)
            guard let self else { return }
            self.emptying = false
            let measured = await Task.detached(priority: .utility) { Self.measure() }.value
            self.usage = measured
            guard let result, result.status == 0 else {
                self.failure = Self.explain(result?.error ?? "")
                return
            }
            let freed = max(0, before - (measured?.size ?? 0))
            self.didEmpty?(freed)
        }
    }

    private static func explain(_ error: String) -> String {
        if error.contains("-1743") || error.localizedCaseInsensitiveContains("not authorized") {
            return "Clero 没有控制“访达”的权限。到“系统设置 → 隐私与安全性 → 自动化”里允许 Clero 控制“访达”，再试一次。"
        }
        if error.contains("-128") { return "已取消清空废纸篓。" }
        return "无法清空废纸篓，可以在访达里手动清空。"
    }

    /// The allocated size of everything in the home folder's Trash, or nil when it cannot be read.
    nonisolated static func measure(_ folder: URL = TrashBin.folder) -> Usage? {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard DiskSpaceScanner.canRead(folder),
              let top = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var usage = Usage(size: 0, items: top.filter { $0 != ".DS_Store" }.count)
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                          options: [], errorHandler: { _, _ in true }) else { return usage }
        for case let item as URL in walker {
            guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            usage.size += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return usage
    }
}

/// The reminder that moved files still take space, with the way to empty the Trash. Emptying asks first:
/// it cannot be undone, and what the removal history could put back is gone with it.
struct TrashReminder: View {
    @ObservedObject var trash: TrashBin
    var compact = false
    @State private var confirming = false

    var body: some View {
        if let usage = trash.usage, usage.size >= TrashBin.worthMentioning || trash.emptying || trash.failure != nil {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: trash.failure == nil ? "trash" : "exclamationmark.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(trash.failure == nil ? Theme.accentText : Theme.cautionText)
                    .accessibilityHidden(true)
                Text(message(usage))
                    .font(.system(size: 11.5))
                    .foregroundStyle(trash.failure == nil ? Theme.accentSoftText : Theme.cautionText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if trash.emptying {
                    ProgressView().controlSize(.small)
                } else if usage.size > 0 {
                    Button("清空废纸篓…") { confirming = true }.buttonStyle(ChipButtonStyle())
                }
            }
            .padding(.horizontal, compact ? 12 : 15).padding(.vertical, 8)
            .background(trash.failure == nil ? Theme.accentSoft : Theme.cautionSoft,
                        in: RoundedRectangle(cornerRadius: compact ? Theme.workspaceRadius : 0))
            .confirmationDialog("清空废纸篓？", isPresented: $confirming) {
                Button("清空废纸篓", role: .destructive) { trash.empty() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("废纸篓里的 \(usage.items.formatted()) 个项目（\(humanSize(usage.size))）会被永久删除，"
                     + "外接磁盘上的废纸篓也会一并清空，“移除历史”里也就无法再恢复它们。此操作不能撤销。")
            }
        }
    }

    private func message(_ usage: TrashBin.Usage) -> String {
        if let failure = trash.failure { return failure }
        if trash.emptying { return "正在清空废纸篓…" }
        return "废纸篓里有 \(humanSize(usage.size))，清空后才会真正释放磁盘空间。"
    }
}
