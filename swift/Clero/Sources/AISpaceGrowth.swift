import Foundation

/// What Clero remembers about the last clean-up of one source on the AI & development page.
struct AISpaceGrowthRecord: Codable, Equatable, Sendable {
    var cleanedAt: Date
    /// Bytes the source took right after the clean-up. An estimate until `settled`.
    var baseline: Int64
    /// Bytes that clean-up removed.
    var freed: Int64
    /// False until a scan that started after the clean-up has measured the source.
    var settled: Bool
}

/// How much each source has grown back since it was last cleaned. Keyed by entry id and kept in one small
/// JSON file; a source that was never cleaned has no record and shows nothing.
struct AISpaceGrowth: Sendable {
    /// What the page says about a cleaned source.
    struct Status: Equatable, Sendable {
        let cleanedAt: Date
        let freed: Int64
        /// Bytes above the baseline, when that is worth a mention; nil while the baseline or the current size
        /// is not final, and for growth below `noticeable`.
        let regrown: Int64?
    }

    /// Growth below this is noise: a tool writes a few megabytes of logs within minutes of being cleaned.
    static let noticeable: Int64 = 50_000_000
    /// Records kept; the catalog has far fewer sources, so this only bounds the file when ids come and go.
    static let limit = 200
    /// A measurement this long after the clean-up no longer shows what the clean-up left (the app quit before
    /// the scan finished), so the estimate made at clean-up time stays the baseline.
    static let settleWindow: TimeInterval = 60 * 60

    static var standardURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/Clero/ai-space-growth.json")
    }

    /// Nil keeps the records in memory only.
    let storageURL: URL?
    private(set) var records: [String: AISpaceGrowthRecord] = [:]
    private(set) var lastSaveError: String?

    private struct Snapshot: Codable {
        static let currentVersion = 1
        var version = Snapshot.currentVersion
        var records: [String: AISpaceGrowthRecord]
    }

    /// Reads the saved records. A missing, unreadable or incompatible file starts empty.
    init(storageURL: URL?) {
        self.storageURL = storageURL
        guard let storageURL, let data = try? Data(contentsOf: storageURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == Snapshot.currentVersion else { return }
        records = snapshot.records
    }

    /// Notes a clean-up of the given sources: per entry id, the bytes removed and the size the page showed
    /// before. The baseline is estimated from those until the next measurement settles it.
    mutating func recordCleanUp(_ cleaned: [String: (freed: Int64, sizeBefore: Int64)], at date: Date = Date()) {
        guard !cleaned.isEmpty else { return }
        for (id, change) in cleaned {
            var freed = max(0, change.freed)
            let baseline = max(0, change.sizeBefore - freed)
            // A second batch before the scan in between finished belongs to the same clean-up.
            if let pending = records[id], !pending.settled { freed += pending.freed }
            records[id] = AISpaceGrowthRecord(cleanedAt: date, baseline: baseline, freed: freed, settled: false)
        }
        prune()
        save()
    }

    /// Whether the next measurement of the source becomes its baseline.
    func awaitsMeasurement(_ id: String) -> Bool { records[id]?.settled == false }

    /// Takes a fresh measurement of a source (0 when it is gone) as its baseline if a clean-up is waiting for
    /// one. The caller passes only sizes measured after the clean-up, never a number kept from an older scan.
    /// Returns whether a record changed.
    @discardableResult
    mutating func recordMeasurement(of id: String, size: Int64, at date: Date = Date()) -> Bool {
        guard var record = records[id], !record.settled else { return false }
        if date.timeIntervalSince(record.cleanedAt) <= Self.settleWindow { record.baseline = max(0, size) }
        record.settled = true
        records[id] = record
        save()
        return true
    }

    /// What to show for a source of `size` bytes; nil when it was never cleaned. `measured` is false while the
    /// size is the previous scan's.
    func status(for id: String, size: Int64, measured: Bool) -> Status? {
        guard let record = records[id] else { return nil }
        let grown = size - record.baseline
        let isFinal = record.settled && measured
        return Status(cleanedAt: record.cleanedAt, freed: record.freed,
                      regrown: isFinal && grown >= Self.noticeable ? grown : nil)
    }

    /// Drops the oldest records beyond `limit`.
    private mutating func prune() {
        guard records.count > Self.limit else { return }
        let newest = records.sorted {
            $0.value.cleanedAt != $1.value.cleanedAt ? $0.value.cleanedAt > $1.value.cleanedAt : $0.key < $1.key
        }
        records = Dictionary(uniqueKeysWithValues: newest.prefix(Self.limit).map { ($0.key, $0.value) })
    }

    private mutating func save() {
        guard let storageURL else { return }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Snapshot(records: records)).write(to: storageURL, options: .atomic)
            lastSaveError = nil
        } catch {
            lastSaveError = error.localizedDescription
            NSLog("AI 与开发的清理记录写入失败：%@", error.localizedDescription)
        }
    }
}
