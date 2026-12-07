import AppKit
import Foundation

enum OrganizerAppearance: String, Codable, CaseIterable, Identifiable {
    case automatic = "自动"
    case light = "浅色"
    case dark = "深色"

    var id: Self { self }

    @MainActor
    func apply() {
        switch self {
        case .automatic: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum OrganizerRemoval: String, Codable, CaseIterable, Identifiable {
    case trash = "移至废纸篓"
    case permanent = "永久删除项目"

    var id: Self { self }
}

enum OrganizerUnusedAge: String, Codable, CaseIterable, Identifiable {
    case any = "全部时间"
    case day = "大于 1天"
    case week = "大于 1周"
    case twoWeeks = "大于 2周"
    case month = "大于 1个月"
    case threeMonths = "大于 3个月"
    case sixMonths = "大于 6个月"
    case year = "大于 1年"
    case twoYears = "大于 2年"

    var id: Self { self }

    func matches(_ date: Date?, asOf now: Date = Date()) -> Bool {
        guard let date else { return true }
        let days: Int
        switch self {
        case .any: days = 0
        case .day: days = 1
        case .week: days = 7
        case .twoWeeks: days = 14
        case .month: days = 31
        case .threeMonths: days = 93
        case .sixMonths: days = 186
        case .year: days = 372
        case .twoYears: days = 744
        }
        return now.timeIntervalSince(date) > TimeInterval(days * 86_400)
    }
}

enum OrganizerExclusionScope: String, Codable, CaseIterable, Identifiable {
    case applications = "应用程序"

    var id: Self { self }
}

struct OrganizerExclusion: Codable, Equatable, Identifiable {
    let scope: OrganizerExclusionScope
    let path: String
    let directory: Bool

    var id: String { "\(scope.rawValue):\(path)" }

    func contains(_ path: String) -> Bool {
        self.path == path || (directory && path.hasPrefix(descendantPrefix))
    }

    private var descendantPrefix: String { path.hasSuffix("/") ? path : path + "/" }
}

struct OrganizerRemainsExclusion: Codable, Equatable, Identifiable {
    let id: String
    let name: String
}

struct OrganizerPreferences: Codable, Equatable {
    static let key = "organizerPreferences"

    var locations: [String] = []
    var exclusions: [OrganizerExclusion] = []
    private var excludedRemains: [OrganizerRemainsExclusion]?
    var showSystemApps = false
    var expertMode = false
    var showRemovalSummary = true
    var remindUnused = false
    var showMenuBar = false
    private var trashReviewEnabled: Bool?
    private var startupVolumeInstallers: Bool?
    var appearance: OrganizerAppearance = .automatic
    var removal: OrganizerRemoval = .trash
    var unusedAge: OrganizerUnusedAge = .threeMonths

    var watchesTrash: Bool {
        get { trashReviewEnabled ?? false }
        set { trashReviewEnabled = newValue }
    }

    var searchesSystemFolders: Bool {
        get { startupVolumeInstallers ?? false }
        set { startupVolumeInstallers = newValue ? true : nil }
    }

    var remainsExclusions: [OrganizerRemainsExclusion] {
        get { excludedRemains ?? [] }
        set { excludedRemains = newValue.isEmpty ? nil : newValue }
    }

    func excludesRemains(_ sourceID: String) -> Bool {
        remainsExclusions.contains { $0.id == sourceID }
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return .init() }
        return (try? JSONDecoder().decode(Self.self, from: droppingRetiredExclusions(from: data))) ?? .init()
    }

    /// Exclusions saved for a category that no longer exists would otherwise fail the whole decode.
    private static func droppingRetiredExclusions(from data: Data) -> Data {
        guard var stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let exclusions = stored["exclusions"] as? [[String: Any]] else { return data }
        stored["exclusions"] = exclusions.filter {
            ($0["scope"] as? String).flatMap(OrganizerExclusionScope.init(rawValue:)) != nil
        }
        return (try? JSONSerialization.data(withJSONObject: stored)) ?? data
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func exclusions(in scope: OrganizerExclusionScope) -> [OrganizerExclusion] {
        exclusions.filter { $0.scope == scope }
    }

    func excludes(_ url: URL, in scope: OrganizerExclusionScope) -> Bool {
        // Views call this while drawing; with no rule for the scope there is nothing to resolve on disk.
        guard exclusions.contains(where: { $0.scope == scope }) else { return false }
        let path = url.path
        let normalized: String
        if path.hasPrefix("/private/var/folders/") {
            normalized = scope == .applications ? Self.removalPath(url) : Self.canonical(url)
        } else {
            normalized = path
        }
        return exclusions.contains { $0.scope == scope && ($0.contains(path) || $0.contains(normalized)) }
    }

    func mayRemove(_ url: URL) -> Bool {
        let rules = exclusions(in: .applications)
        guard !rules.isEmpty else { return true }
        let path = Self.removalPath(url)
        return !rules.contains { rule in
            rule.contains(path) || rule.path.hasPrefix(path + "/")
        }
    }

    /// Same answer as `mayRemove`, for drawing rows: the symlink resolution behind it is remembered for a few
    /// seconds so a list does not stat every path on every render. Removal itself always calls `mayRemove`.
    func mayRemoveCached(_ url: URL) -> Bool {
        let rules = exclusions(in: .applications)
        guard !rules.isEmpty else { return true }
        let path = Self.displayRemovalPaths.value(for: url.path) { Self.removalPath(url) }
        return !rules.contains { rule in
            rule.contains(path) || rule.path.hasPrefix(path + "/")
        }
    }

    private static let displayRemovalPaths = ExpiringPathCache(lifetime: 3)

    mutating func addLocations(_ urls: [URL]) {
        let builtIn = OrganizerScanLocations.builtIn.map(OrganizerScanLocations.expand)
        for url in urls where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let path = Self.canonical(url)
            let alreadyCovered = (builtIn + locations).contains { root in
                let descendantPrefix = root.hasSuffix("/") ? root : root + "/"
                return path == root || path.hasPrefix(descendantPrefix)
            }
            if !alreadyCovered { locations.append(path) }
        }
    }

    mutating func addExclusions(_ urls: [URL], in scope: OrganizerExclusionScope) {
        for url in urls {
            if scope == .applications, let link = RemovalTarget(symbolicLinkAt: url) {
                if !exclusions.contains(where: { $0.scope == scope && $0.path == link.url.path }) {
                    exclusions.append(OrganizerExclusion(scope: scope, path: link.url.path, directory: false))
                }
                continue
            }
            let canonical = Self.canonical(url)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDirectory),
                  scope == .applications || (isDirectory.boolValue && url.pathExtension.lowercased() == "app"),
                  !exclusions.contains(where: { $0.scope == scope && $0.path == canonical }) else { continue }
            exclusions.append(OrganizerExclusion(scope: scope, path: canonical, directory: isDirectory.boolValue))
        }
    }

    static func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    private static func removalPath(_ url: URL) -> String {
        RemovalTarget(symbolicLinkAt: url)?.url.path ?? canonical(url)
    }
}

enum OrganizerScanLocations {
    static let builtIn = ["/Applications", "~/Applications", "/System/Applications"]
    static let automaticAppRoots = [
        "/System/Library/CoreServices/Applications",
        "/Library/Input Methods",
        "~/Library/Input Methods",
        "~/Library/Application Support/Google/GoogleUpdater",
        "/Library/Application Support/Google/GoogleUpdater",
    ]
    static let applicationIndexRoots = ["~", "/Applications", "/System/Applications"]

    static func expand(_ path: String) -> String {
        OrganizerPreferences.canonical(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }
}

/// A small thread-safe memo of resolved paths that forgets entries after `lifetime` seconds.
final class ExpiringPathCache: @unchecked Sendable {
    private let lifetime: TimeInterval
    private let lock = NSLock()
    private var entries: [String: (value: String, stored: Date)] = [:]

    init(lifetime: TimeInterval) { self.lifetime = lifetime }

    func value(for key: String, compute: () -> String) -> String {
        let now = Date()
        lock.lock()
        if let entry = entries[key], now.timeIntervalSince(entry.stored) < lifetime {
            lock.unlock()
            return entry.value
        }
        lock.unlock()
        let value = compute()
        lock.lock()
        if entries.count > 4096 { entries.removeAll(keepingCapacity: true) }
        entries[key] = (value, now)
        lock.unlock()
        return value
    }
}
