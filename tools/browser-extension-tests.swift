import Darwin
import Foundation

@main
struct BrowserExtensionTests {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try require(fm.homeDirectoryForCurrentUser.path == home.path,
                    "the scanner home is outside the fixture")
        let archives = home.appendingPathComponent("Library/Safari/Extensions")
        let caches = home.appendingPathComponent("Library/Caches/com.apple.Safari/Extensions")
        let withCache = archives.appendingPathComponent("WithCache.safariextz")
        let withoutCache = archives.appendingPathComponent("WithoutCache.safariextz")
        let cache = caches.appendingPathComponent("WithCache.safariextension")
        let unregistered = archives.appendingPathComponent("Unregistered.safariextz")
        let noBundleID = archives.appendingPathComponent("NoBundleID.safariextz")
        let orphanCache = caches.appendingPathComponent("NoArchive.safariextension")
        let linkedArchive = archives.appendingPathComponent("LinkedArchive.safariextz")
        let linkedCache = caches.appendingPathComponent("LinkedArchive.safariextension")
        let nestedArchive = archives.appendingPathComponent("Nested/NestedArchive.safariextz")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orphanCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedArchive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 262_144).write(to: cache.appendingPathComponent("data"))
        try Data(repeating: 1, count: 262_144).write(to: orphanCache.appendingPathComponent("data"))
        for archive in [withCache, withoutCache, unregistered, noBundleID, nestedArchive] {
            try Data(repeating: 1, count: 65_536).write(to: archive)
        }
        try fm.createSymbolicLink(at: linkedArchive, withDestinationURL: unregistered)
        try fm.createSymbolicLink(at: linkedCache, withDestinationURL: orphanCache)
        let originalEntries: [[String: Any]] = [
            ["Archive File Name": "WithCache.safariextz", "Bundle Identifier": "org.clero.fixture.with-cache"],
            ["Archive File Name": "WithoutCache.safariextz", "Bundle Identifier": "org.clero.fixture.without-cache", "Enabled": false],
            ["Archive File Name": "NoBundleID.safariextz"],
            ["Archive File Name": "NoArchive.safariextz", "Bundle Identifier": "org.clero.fixture.no-archive"],
            ["Archive File Name": "LinkedArchive.safariextz", "Bundle Identifier": "org.clero.fixture.linked-archive"],
            ["Archive File Name": "NestedArchive.safariextz", "Bundle Identifier": "org.clero.fixture.nested"],
        ]
        let plist: [String: Any] = ["Installed Extensions": originalEntries, "Unrelated Safari setting": ["version": 1]]
        let registry = archives.appendingPathComponent("Extensions.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: registry)

        let scanner = Scanner.shared
        let host = try safariHost(in: home)
        let items = scanner.safariExtensions(in: [host])
        let legacy = items.filter { $0.browser?.isLegacySafariArchive == true }
        let expected = ["WithCache": withCache, "WithoutCache": withoutCache,
                        "LinkedArchive": linkedArchive, "NestedArchive": nestedArchive]
        try require(Set(legacy.map(\.name)) == Set(expected.keys) && legacy.count == expected.count,
                    "expected registered Safari archives \(expected.keys.sorted()). Found \(legacy.map(\.name).sorted())")
        for item in legacy {
            guard let archive = expected[item.name] else { throw TestFailure("unexpected archive \(item.name)") }
            let cacheSize = item.name == "WithCache" ? scanner.allocatedSize(cache) : 0
            let archiveSize = item.name == "LinkedArchive" ? 0 : scanner.allocatedSize(archive)
            try require(item.path.path == archive.path && item.browser?.product == .safari,
                        "legacy archive path or browser is incorrect")
            try require(item.size == archiveSize + cacheSize,
                        "legacy archive size did not include exactly its own files")
        }
        print("PASS four registered Safari archives including nested and linked entries, matching cache sizes, and ignored invalid entries")

        let modern = items.filter { $0.browser?.containingApp != nil }
        try require(modern.count == 1 && modern.first?.name == "Modern Web Extension"
                    && modern.first?.browser?.containingApp?.path == host.path.path && modern.first?.size == 0
                    && modern.first?.removable == false,
                    "the app-bundled Safari extension changed")

        let duplicate = archives.appendingPathComponent("Nested/WithCache.safariextz")
        try fm.copyItem(at: withCache, to: duplicate)
        let ambiguous = scanner.safariExtensions(in: [host]).filter { $0.name == "WithCache" }
        try require(ambiguous.count == 2 && ambiguous.allSatisfy { !$0.removable },
                    "ambiguous archives were offered for removal")
        try fm.removeItem(at: duplicate)

        var duplicateIdentifier = plist
        duplicateIdentifier["Installed Extensions"] = originalEntries + [
            ["Archive File Name": "Different.safariextz", "Bundle Identifier": "org.clero.fixture.with-cache"]
        ]
        try writeRegistry(duplicateIdentifier, at: registry)
        try require(scanner.safariExtensions(in: [host]).first { $0.path == withCache }?.removable == false,
                    "a shared registration identifier was offered for removal")
        try data.write(to: registry)

        // Use a volatile preference and private history to exercise the production
        // confirmation path with fixture files and without invoking the macOS Trash.
        var preferences = OrganizerPreferences()
        preferences.removal = .permanent
        UserDefaults.standard.setVolatileDomain([OrganizerPreferences.key: try JSONEncoder().encode(preferences)],
                                                 forName: UserDefaults.argumentDomain)
        let history = RemovalHistory(path: home.appendingPathComponent("fixture-history.json"))
        let store = AppStore(history: history)
        try require(store.preferences.removal == .permanent && !store.preferences.watchesTrash,
                    "fixture removal preferences were not isolated")
        store.extensions = items
        store.tab = .extensions
        guard let regular = legacy.first(where: { $0.path == withCache }),
              let linked = legacy.first(where: { $0.path == linkedArchive }),
              let nested = legacy.first(where: { $0.path == nestedArchive }),
              let archiveOnly = legacy.first(where: { $0.path == withoutCache }) else {
            throw TestFailure("missing removal fixture rows")
        }
        try require(legacy.allSatisfy(store.canRemoveExtension) && archiveOnly.browser?.enabled == nil,
                    "legacy removal availability or enable state differs")
        try require(linked.removalTarget?.identity.isSymbolicLink == true
                    && linked.legacySafariRemoval?.cache?.identity.isSymbolicLink == true,
                    "symbolic link identities were not captured")

        store.removeExtension(regular)
        try require(store.showRemove && store.removalPreview.map(\.path) == [withCache.path, cache.path],
                    "the extension row did not preview both fixture parts")
        let oldCache = caches.appendingPathComponent("original-cache")
        try fm.moveItem(at: cache, to: oldCache)
        try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        store.confirmPreview()
        try require(store.removalProgress == nil && !store.lastRemoved.isEmpty
                    && fm.fileExists(atPath: withCache.path) && fm.fileExists(atPath: cache.path),
                    "a replaced cache allowed a partial removal")
        store.showRemove = false
        store.removeExtension(regular)
        try require(!store.showRemove, "a replaced cache reached the preview")
        try fm.removeItem(at: cache)
        try fm.moveItem(at: oldCache, to: cache)

        store.removeExtension(archiveOnly)
        try require(store.showRemove && store.removalPreview.map(\.path) == [withoutCache.path],
                    "the archive-only fixture did not produce a one-file preview")
        var changedPlist = plist
        changedPlist["Unrelated Safari setting"] = true
        let changedData = try PropertyListSerialization.data(fromPropertyList: changedPlist, format: .binary, options: 0)
        try changedData.write(to: registry)
        try require(archiveOnly.legacySafariRemoval?.registry.target.isCurrent == true,
                    "the registry fixture did not change in place")
        store.confirmPreview()
        try require(store.removalProgress == nil && !store.lastRemoved.isEmpty && fm.fileExists(atPath: withoutCache.path),
                    "a changed registry allowed removal")
        try data.write(to: registry)
        store.showRemove = false

        store.removeExtension(linked)
        let oldLink = archives.appendingPathComponent("original-link")
        try fm.moveItem(at: linkedArchive, to: oldLink)
        try fm.createSymbolicLink(at: linkedArchive, withDestinationURL: withoutCache)
        store.confirmPreview()
        try require(store.removalProgress == nil && !store.lastRemoved.isEmpty
                    && FileIdentity(symbolicLinkAt: linkedArchive) != nil && FileIdentity(symbolicLinkAt: linkedCache) != nil,
                    "a replaced archive link allowed a partial removal")
        try fm.removeItem(at: linkedArchive)
        try fm.moveItem(at: oldLink, to: linkedArchive)
        store.showRemove = false

        store.removeExtension(nested)
        let nestedFolder = nestedArchive.deletingLastPathComponent()
        let movedFolder = archives.appendingPathComponent("moved-nested")
        try fm.moveItem(at: nestedFolder, to: movedFolder)
        try fm.createSymbolicLink(atPath: nestedFolder.path, withDestinationPath: movedFolder.path)
        store.confirmPreview()
        try require(store.removalProgress == nil && !store.lastRemoved.isEmpty
                    && fm.fileExists(atPath: movedFolder.appendingPathComponent(nestedArchive.lastPathComponent).path),
                    "a linked replacement parent allowed removal")
        try fm.removeItem(at: nestedFolder)
        try fm.moveItem(at: movedFolder, to: nestedFolder)
        store.showRemove = false
        print("PASS replaced cache, changed registry, retargeted archive link, linked parent and ambiguous archive guards")

        store.setExtensionsChecked(true, items: [regular, linked, archiveOnly])
        store.removeSelected()
        let expectedRemoval = Set([withCache, cache, linkedArchive, linkedCache, withoutCache].map(\.path))
        try require(store.showRemove && Set(store.removalPreview.map(\.path)) == expectedRemoval,
                    "batch extension action did not preview exactly the selected parts")
        store.confirmPreview()
        try await waitForRemoval(store)
        try require(store.removalProgress == nil && store.removalFailures.isEmpty, "fixture removal failed")
        let recorded = try history.load()
        try require(recorded.count == expectedRemoval.count
                    && Set(recorded.compactMap { $0.original?.url.path }) == expectedRemoval
                    && recorded.allSatisfy { $0.permanent == true } && recorded.reduce(0) { $0 + $1.size } == regular.size + linked.size + archiveOnly.size,
                    "the history did not record each removed part and its own size")
        try require(expectedRemoval.allSatisfy { !fm.fileExists(atPath: $0) }
                    && fm.fileExists(atPath: unregistered.path) && fm.fileExists(atPath: orphanCache.path)
                    && fm.fileExists(atPath: nestedArchive.path),
                    "the removal touched a link destination or unselected fixture")
        let remainingEntries = [originalEntries[2], originalEntries[3], originalEntries[5]]
        var remainingRegistry = plist
        remainingRegistry["Installed Extensions"] = remainingEntries
        try require(try NSDictionary(dictionary: readRegistry(registry)).isEqual(to: remainingRegistry),
                    "batch removal did not preserve the exact unrelated registry values and entry order")
        try require(scanner.safariExtensions(in: [host]).filter { $0.browser?.isLegacySafariArchive == true }
            .map(\.path.path) == [nestedArchive.path], "the rescan retained removed archives")
        print("PASS batch removal cleared exactly the selected registry entries and archive/cache paths")

        preferences.removal = .trash
        UserDefaults.standard.setVolatileDomain([OrganizerPreferences.key: try JSONEncoder().encode(preferences)],
                                                 forName: UserDefaults.argumentDomain)
        let trashStore = AppStore(history: history)
        try require(trashStore.preferences.removal == .trash && !trashStore.preferences.watchesTrash,
                    "Trash fixture preferences were not isolated")
        let volume = home.deletingLastPathComponent()
        try require(try volume.resourceValues(forKeys: [.volumeURLKey]).volume?.resolvingSymlinksInPath().path == volume.path,
                    "the Trash fixture is not on its own mounted volume")
        trashStore.extensions = scanner.safariExtensions(in: [host])
        trashStore.tab = .extensions
        guard let trashExtension = trashStore.extensions.first(where: { $0.path == nestedArchive }) else {
            throw TestFailure("missing Trash fixture extension")
        }
        trashStore.removeExtension(trashExtension)
        try require(chflags(registry.path, UInt32(UF_IMMUTABLE)) == 0, "could not lock the fixture registry")
        defer { _ = chflags(registry.path, 0) }
        trashStore.confirmPreview()
        try await waitForRemoval(trashStore)
        let trashRecords = try history.load().filter { $0.permanent != true }
        guard trashRecords.count == 1, let entry = trashRecords.first, let trashed = entry.trashed,
              trashed.url.path.hasPrefix(volume.path + "/"), trashed.isCurrent, entry.legacySafariRegistration != nil
        else { throw TestFailure("the archive and its registration did not reach isolated history and Trash") }
        try require(!fm.fileExists(atPath: nestedArchive.path) && trashStore.canRetryRemoval && !trashStore.removalFailures.isEmpty
                    && (try NSDictionary(dictionary: readRegistry(registry)).isEqual(to: remainingRegistry)),
                    "a registry write failure did not preserve a retry after recording the file move")
        try require(chflags(registry.path, 0) == 0, "could not unlock the fixture registry")
        trashStore.retryRemoval()
        try await waitForRemoval(trashStore)
        try require(trashStore.removalFailures.isEmpty && !trashStore.canRetryRemoval && trashed.isCurrent,
                    "retry did not finish the registry update without moving the file again")
        var editedRegistry = remainingRegistry
        editedRegistry["Installed Extensions"] = Array(remainingEntries.dropLast())
        try require(try NSDictionary(dictionary: readRegistry(registry)).isEqual(to: editedRegistry),
                    "retry removed the wrong registration")
        print("PASS registry-only retry completed after the archive was already in Trash")

        let newerEntry: [String: Any] = ["Archive File Name": "Newer.safariextz", "Bundle Identifier": "org.clero.fixture.newer"]
        editedRegistry["Installed Extensions"] = Array(remainingEntries.dropLast()) + [newerEntry]
        editedRegistry["Unrelated Safari setting"] = ["version": 2]
        try writeRegistry(editedRegistry, at: registry, options: .atomic)
        trashStore.showRemove = false
        trashStore.tab = .history
        trashStore.selectedHistory = [entry.id]
        trashStore.previewRestore()
        try require(trashStore.showRemove && trashStore.restoring, "the archive was unavailable in recovery history")
        trashStore.confirmPreview()
        try await waitForRemoval(trashStore)
        let recoveredRegistry = try readRegistry(registry)
        let recoveredEntries = (recoveredRegistry["Installed Extensions"] as? [[String: Any]]) ?? []
        try require(trashStore.removalFailures.isEmpty && fm.fileExists(atPath: nestedArchive.path) && !trashed.isCurrent
                    && (try history.load().first(where: { $0.id == entry.id })?.restored) == true
                    && recoveredEntries.count == 4
                    && recoveredEntries.contains { NSDictionary(dictionary: $0).isEqual(to: originalEntries[5]) }
                    && recoveredEntries.filter { ($0["Bundle Identifier"] as? String) != "org.clero.fixture.nested" }
                        .elementsEqual(Array(remainingEntries.dropLast()) + [newerEntry], by: {
                            NSDictionary(dictionary: $0).isEqual(to: $1)
                        })
                    && (recoveredRegistry["Unrelated Safari setting"] as? [String: Int]) == ["version": 2],
                    "history did not restore the exact registration alongside Safari's newer settings and entry")
        print("PASS archive restoration merged its registration into an atomically replaced registry")

        try FileManager.default.removeItem(at: registry)
        try require(scanner.safariExtensions(in: [host]).map(\.name) == ["Modern Web Extension"],
                    "an archive was listed without the registry")
        print("PASS modern Safari extension and missing legacy registry")
    }

    @MainActor
    static func waitForRemoval(_ store: AppStore) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while store.removalProgress != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(store.removalProgress == nil, "the fixture operation did not finish")
    }

    static func readRegistry(_ url: URL) throws -> [String: Any] {
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let registry = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: &format) as? [String: Any],
              format == .binary else { throw TestFailure("the fixture registry was invalid or changed format") }
        return registry
    }

    static func writeRegistry(_ plist: [String: Any], at url: URL, options: Data.WritingOptions = []) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: url, options: options)
    }

    static func safariHost(in home: URL) throws -> AppRecord {
        let host = home.appendingPathComponent("BrowserFixture.app", isDirectory: true)
        let contents = host.appendingPathComponent("Contents/PlugIns/Modern.appex/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "org.clero.fixture.modern",
            "CFBundleDisplayName": "Modern Web Extension",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.Safari.web-extension"],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        guard let identity = FileIdentity(host) else { throw TestFailure("could not identify the Safari host fixture") }
        return AppRecord(id: host.path, name: "Fixture host", originalName: "BrowserFixture", path: host,
                         bundleID: "org.clero.fixture.host", identity: identity, bundleRevision: AppBundleRevision(info: [:]),
                         version: "", compatibility: [], size: 0, primaryLastOpened: nil, isSystem: false, isAppStore: false,
                         dependencies: [])
    }

    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message) }
    }

    struct TestFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
