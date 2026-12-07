import SwiftUI

extension AISpaceStore {
    /// Notes which sources a removal batch cleaned, before the scan that follows measures them again.
    func noteCleanUp(_ paths: Set<String>) {
        var cleaned: [String: (freed: Int64, sizeBefore: Int64)] = [:]
        for entry in entries {
            let units = entry.selectableLeaves.flatMap(\.units).filter { paths.contains($0.url.path) }
            guard !units.isEmpty else { continue }
            cleaned[entry.id] = (AISpaceUnit.total(units), entry.size)
        }
        growth.recordCleanUp(cleaned)
    }

    /// Takes a size the running scan just measured (0 for a source that is gone) as the baseline of a source
    /// cleaned since its last measurement. Sizes carried over from an earlier scan never come through here.
    func noteMeasurement(of id: String, size: Int64) {
        guard growth.awaitsMeasurement(id) else { return }
        growth.recordMeasurement(of: id, size: size)
    }

    func growthStatus(for entry: AISpaceEntry) -> AISpaceGrowth.Status? {
        growth.status(for: entry.id, size: entry.size, measured: entry.isMeasured)
    }

    /// The part of a source's list caption about growth; nil unless it has grown back noticeably.
    func regrownCaption(for entry: AISpaceEntry) -> String? {
        growthStatus(for: entry)?.regrown.map { "已长回 \(humanSize($0))" }
    }
}

/// The line under a source's path in the inspector: when it was last cleaned and what has grown back since.
struct AISpaceGrowthLine: View {
    let entry: AISpaceEntry
    @ObservedObject var space: AISpaceStore

    var body: some View {
        if let status = space.growthStatus(for: entry) {
            let cleaned = "上次清理 \(lastOpenedDescription(status.cleanedAt))"
            Label(status.regrown.map { "\(cleaned) · 已长回 \(humanSize($0))" } ?? cleaned,
                  systemImage: "clock.arrow.circlepath")
                .font(Theme.meta).monospacedDigit().foregroundStyle(Theme.inkTertiary).lineLimit(1)
                .help("那次清理移除了 \(humanSize(status.freed))")
        }
    }
}
