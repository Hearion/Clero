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
        let plist: [String: Any] = ["Installed Extensions": [
            ["Archive File Name": "WithCache.safariextz", "Bundle Identifier": "org.clero.fixture.with-cache"],
            ["Archive File Name": "WithoutCache.safariextz", "Bundle Identifier": "org.clero.fixture.without-cache", "Enabled": false],
            ["Archive File Name": "NoBundleID.safariextz"],
            ["Archive File Name": "NoArchive.safariextz", "Bundle Identifier": "org.clero.fixture.no-archive"],
            ["Archive File Name": "LinkedArchive.safariextz", "Bundle Identifier": "org.clero.fixture.linked-archive"],
            ["Archive File Name": "NestedArchive.safariextz", "Bundle Identifier": "org.clero.fixture.nested"],
        ]]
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
        let deadline = ContinuousClock.now + .seconds(5)
        while store.removalProgress != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(store.removalProgress == nil && store.removalFailures.isEmpty, "fixture removal failed")
        let recorded = try history.load()
        try require(recorded.count == expectedRemoval.count
                    && Set(recorded.compactMap { $0.original?.url.path }) == expectedRemoval
                    && recorded.allSatisfy { $0.permanent == true } && recorded.reduce(0) { $0 + $1.size } == regular.size + linked.size + archiveOnly.size,
                    "the history did not record each removed part and its own size")
        try require(expectedRemoval.allSatisfy { !fm.fileExists(atPath: $0) }
                    && fm.fileExists(atPath: unregistered.path) && fm.fileExists(atPath: orphanCache.path)
                    && fm.fileExists(atPath: nestedArchive.path)
                    && (try? Data(contentsOf: registry)) == data,
                    "the removal touched a link destination, unselected fixture or the registry")
        try require(scanner.safariExtensions(in: [host]).filter { $0.browser?.isLegacySafariArchive == true }
            .map(\.path.path) == [nestedArchive.path], "the rescan retained removed archives")
        print("PASS row preview and batch confirmation removed only selected archive/cache paths, with per-file history")

        try FileManager.default.removeItem(at: registry)
        try require(scanner.safariExtensions(in: [host]).map(\.name) == ["Modern Web Extension"],
                    "an archive was listed without the registry")
        print("PASS modern Safari extension and missing legacy registry")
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
