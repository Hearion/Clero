import AppKit
import CoreFoundation
import Darwin

struct DockItem: Hashable, Codable, Identifiable {
    let url: URL
    let name: String

    var id: String { "dock:" + url.path }
}

enum DockSection: String, CaseIterable, Codable {
    case pinned = "persistent-apps"
    case recent = "recent-apps"
}

struct DockRemoval: Codable {
    struct Position: Codable {
        let section: DockSection
        let index: Int
        let previousGUID: UInt64?
        let nextGUID: UInt64?
        let propertyList: Data
    }

    let item: DockItem
    let positions: [Position]
}

private enum DockError: LocalizedError {
    case preferences, managed, changed, alreadyPresent, missingApplication, invalidBackup, identifierInUse

    var errorDescription: String? {
        switch self {
        case .preferences: return "无法读取或保存 Dock 设置。"
        case .managed: return "此 Dock 列表由组织管理。"
        case .changed: return "Dock 设置已变化，请重新扫描后再试。"
        case .alreadyPresent: return "此应用已在 Dock 中。"
        case .missingApplication: return "请先将应用程序恢复到原位置。"
        case .invalidBackup: return "无法读取 Dock 图标的恢复数据。"
        case .identifierInUse: return "Dock 图标的标识已被占用。"
        }
    }
}

struct DockPreferences: Sendable {
    static let standard = Self(domain: "com.apple.dock")
    let domain: String

    private typealias Tile = [String: Any]
    private typealias Lists = [DockSection: [Tile]]

    func applicationPaths() -> Set<String> {
        guard let lists = try? read() else { return [] }
        return Set(lists.values.flatMap { $0 }.compactMap { Self.applicationPath(in: $0) })
    }

    func remove(_ items: [DockItem], archive: ([DockRemoval]) throws -> Void) throws -> [DockRemoval] {
        let before = try read()
        let paths = Set(items.map { $0.url.path })
        var after = before
        var positions: [String: [DockRemoval.Position]] = [:]
        var changed = Set<DockSection>()
        for (section, tiles) in before {
            var retained: [Tile] = []
            for (index, tile) in tiles.enumerated() {
                guard let path = Self.applicationPath(in: tile), paths.contains(path) else {
                    retained.append(tile)
                    continue
                }
                let data = try PropertyListSerialization.data(fromPropertyList: tile, format: .binary, options: 0)
                let previous = index > 0 ? Self.guid(in: tiles[index - 1]) : nil
                let next = index + 1 < tiles.count ? Self.guid(in: tiles[index + 1]) : nil
                positions[path, default: []].append(.init(section: section, index: index, previousGUID: previous,
                                                          nextGUID: next, propertyList: data))
                changed.insert(section)
            }
            after[section] = retained
        }
        let removals = items.compactMap { item in
            positions[item.url.path].map { DockRemoval(item: item, positions: $0) }
        }
        guard !removals.isEmpty else { return [] }
        try checkEditable(changed, before: before)
        try archive(removals)
        try write(after, changed: changed, before: before)
        return removals
    }

    func restoreStatus(_ removal: DockRemoval) -> RestoreStatus {
        guard !removal.positions.isEmpty, let lists = try? read() else { return .dockUnavailable }
        return missingSections(for: removal, in: lists).isEmpty ? .dockPresent : .dockRemoved
    }

    func restore(_ removal: DockRemoval) throws {
        guard !removal.positions.isEmpty else { throw DockError.invalidBackup }
        let url = removal.item.url
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw DockError.missingApplication
        }
        let before = try read()
        let missing = missingSections(for: removal, in: before)
        guard !missing.isEmpty else { throw DockError.alreadyPresent }

        var after = before
        for position in removal.positions where missing.contains(position.section) {
            guard let tile = try PropertyListSerialization.propertyList(from: position.propertyList, options: [], format: nil) as? Tile,
                  Self.applicationPath(in: tile) == url.path else { throw DockError.invalidBackup }
            var tiles = after[position.section, default: []]
            if let guid = Self.guid(in: tile),
               tiles.contains(where: { Self.guid(in: $0) == guid }) { throw DockError.identifierInUse }
            let next = position.nextGUID.flatMap { guid in tiles.firstIndex { Self.guid(in: $0) == guid } }
            let previous = position.previousGUID.flatMap { guid in tiles.firstIndex { Self.guid(in: $0) == guid } }
            let index = next ?? previous.map { $0 + 1 } ?? min(max(0, position.index), tiles.count)
            tiles.insert(tile, at: index)
            after[position.section] = tiles
        }
        try write(after, changed: missing, before: before)
    }

    func reloadIfRunning() -> Bool {
        guard domain == Self.standard.domain else { return true }
        let dockPath = "/System/Library/CoreServices/Dock.app"
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: domain)
        return apps.filter { !$0.isTerminated && $0.bundleURL?.path == dockPath }.reduce(true) { success, app in
            let result = kill(app.processIdentifier, SIGTERM)
            return (result == 0 || errno == ESRCH) && success
        }
    }

    private func missingSections(for removal: DockRemoval, in lists: Lists) -> Set<DockSection> {
        Set(removal.positions.map(\.section)).filter { section in
            !lists[section, default: []].contains { Self.applicationPath(in: $0) == removal.item.url.path }
        }
    }

    private func read() throws -> Lists {
        let app = domain as CFString
        guard CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw DockError.preferences
        }
        return try Dictionary(uniqueKeysWithValues: DockSection.allCases.map { section in
            guard let value = CFPreferencesCopyValue(section.rawValue as CFString, app,
                                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return (section, []) }
            guard let tiles = value as? [Tile] else { throw DockError.preferences }
            return (section, tiles)
        })
    }

    private func checkEditable(_ changed: Set<DockSection>, before: Lists) throws {
        let app = domain as CFString
        guard !changed.contains(where: { CFPreferencesAppValueIsForced($0.rawValue as CFString, app) }) else {
            throw DockError.managed
        }
        let current = try read()
        guard changed.allSatisfy({ section in
            NSArray(array: before[section, default: []]).isEqual(to: current[section, default: []])
        }) else { throw DockError.changed }
    }

    private func write(_ lists: Lists, changed: Set<DockSection>, before: Lists) throws {
        try checkEditable(changed, before: before)
        let values = Dictionary(uniqueKeysWithValues: changed.map { ($0.rawValue, lists[$0, default: []]) })
        let app = domain as CFString
        CFPreferencesSetMultiple(values as CFDictionary, nil, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw DockError.preferences
        }
    }

    private static func guid(in tile: Tile) -> UInt64? {
        (tile["GUID"] as? NSNumber)?.uint64Value
    }

    private static func applicationPath(in tile: Tile) -> String? {
        guard tile["tile-type"] as? String == "file-tile",
              let data = tile["tile-data"] as? Tile, let file = data["file-data"] as? Tile,
              let value = file["_CFURLString"] as? String else { return nil }
        let url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(string: value)
        guard let url, url.isFileURL, url.path.hasPrefix("/"), url.pathExtension.lowercased() == "app" else { return nil }
        return url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
