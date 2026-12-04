import Foundation

@main
struct BrowserExtensionTests {
    static func main() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try require(FileManager.default.homeDirectoryForCurrentUser.path == home.path,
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
        let nestedArchive = archives.appendingPathComponent("Nested/NestedArchive.safariextz")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orphanCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedArchive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 262_144).write(to: cache.appendingPathComponent("data"))
        try Data(repeating: 1, count: 262_144).write(to: orphanCache.appendingPathComponent("data"))
        for archive in [withCache, withoutCache, unregistered, noBundleID, nestedArchive] {
            try Data(repeating: 1, count: 65_536).write(to: archive)
        }
        try FileManager.default.createSymbolicLink(at: linkedArchive, withDestinationURL: withCache)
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
                    && modern.first?.browser?.containingApp?.path == host.path.path && modern.first?.size == 0,
                    "the app-bundled Safari extension changed")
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
