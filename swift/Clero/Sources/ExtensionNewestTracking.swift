import Foundation

/// The extension identities observed by a scan, kept between launches so the
/// newest badges survive a relaunch.
///
/// The reference app stores an archived array of (group, item) pairs in
/// `ContentInfo/extensions.dat`, loads it before a scan and compares it with
/// the current extension identifiers after the scan. Swift keeps the same
/// identity shape, `<group>:<path>`, in a JSON file and replaces the saved
/// inventory with the content of each completed scan.
struct ExtensionInventorySnapshot: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var identifiers: [String]
    /// Folders the recorded scan could not read. Absent after a complete scan.
    var unreadable: [String]?

    init(version: Int = ExtensionInventorySnapshot.currentVersion, identifiers: [String], unreadable: [String] = []) {
        self.version = version
        self.identifiers = identifiers
        self.unreadable = unreadable.isEmpty ? nil : unreadable
    }
}

enum ExtensionTrackingKey {
    static func make(group: String, path: String) -> String {
        "\(group):\(path)"
    }
}

/// Compares a completed extension scan with the inventory saved by the
/// previous launch (or the previous scan in this launch).
final class ExtensionNewestTracker {
    enum LoadResult: Equatable {
        /// No saved inventory, or an unreadable/incompatible one. The first
        /// completed scan becomes the baseline.
        case baseline
        case loaded(Set<String>)
    }

    static var standardURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/Clero/extension-inventory.json")
    }

    let storageURL: URL
    private(set) var lastSaveError: Error?
    private var loaded = false
    private var seen: Set<String>?
    private var unreadable: Set<String> = []

    init(storageURL: URL = ExtensionNewestTracker.standardURL) {
        self.storageURL = storageURL
    }

    /// The saved inventory, loading it from disk once per process. `nil`
    /// means this process has no usable baseline yet.
    var baseline: Set<String>? {
        loadIfNeeded()
        return seen
    }

    /// Compares `identifiers` with the previous scan and persists the new
    /// inventory. Returns the identifiers that were not present before.
    ///
    /// A missing, unreadable or incompatible file establishes a baseline
    /// without marking every current item newest; the reference's per-item
    /// newest flags are also empty on its first start.
    ///
    /// `blocked` lists the folders this scan could not read. Such a scan is
    /// incomplete, so it keeps the items an earlier scan saw instead of
    /// replacing them, and the next scan does not report what turns up
    /// inside those folders: it was there before, only hidden.
    @discardableResult
    func record(_ identifiers: [String], unreadable blocked: [String] = []) -> Set<String> {
        loadIfNeeded()
        let current = Set(identifiers.filter { !$0.isEmpty })
        let hidden = unreadable.map { ":" + ($0.hasSuffix("/") ? $0 : $0 + "/") }
        let added: Set<String> = seen.map { previous in
            current.subtracting(previous).filter { key in !hidden.contains(where: key.contains) }
        } ?? []
        let inventory = blocked.isEmpty ? current : current.union(seen ?? [])
        // Most scans find what the last one did; rewriting an identical file each time only wears the disk.
        let unchanged = seen == inventory && unreadable == Set(blocked) && lastSaveError == nil
        seen = inventory
        unreadable = Set(blocked)
        if !unchanged { save(inventory) }
        return added
    }

    /// Reads the saved inventory for a caller that does not want to record a
    /// new scan. Used by the regression harness.
    @discardableResult
    func loadIfNeeded() -> LoadResult {
        guard !loaded else { return seen.map(LoadResult.loaded) ?? .baseline }
        loaded = true
        let snapshot = read()
        seen = snapshot.map { Set($0.identifiers.filter { !$0.isEmpty }) }
        unreadable = Set(snapshot?.unreadable ?? [])
        return seen.map(LoadResult.loaded) ?? .baseline
    }

    private func read() -> ExtensionInventorySnapshot? {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: storageURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let data = try? Data(contentsOf: storageURL),
              let snapshot = try? JSONDecoder().decode(ExtensionInventorySnapshot.self, from: data),
              snapshot.version == ExtensionInventorySnapshot.currentVersion else { return nil }
        return snapshot
    }

    private func save(_ identifiers: Set<String>) {
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: storageURL.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
            let snapshot = ExtensionInventorySnapshot(identifiers: identifiers.sorted(), unreadable: unreadable.sorted())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snapshot).write(to: storageURL, options: .atomic)
            lastSaveError = nil
        } catch {
            lastSaveError = error
            NSLog("扩展新增记录写入失败：%@", error.localizedDescription)
        }
    }
}
