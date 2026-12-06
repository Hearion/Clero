import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct DiskSpaceTests {
    /// Large-file limit for the fixture, so no test file needs to be a real 100 MB.
    private static let minimum: Int64 = 1_000_000
    private static let big = 1_200_000
    private static let small = 8192

    static func main() {
        do {
            let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
            let apps = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
            try makeFixture(home: home, apps: apps)
            try testVolume()
            try testKinds()
            try testSorting()
            try testRoots(home: home, apps: apps)
            try testSizes(home: home, apps: apps)
            try testLargeFiles(home: home, apps: apps)
            try testUnreadable(home: home, apps: apps)
            try testCancel(home: home, apps: apps)
            print("disk-space tests passed")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    // MARK: Fixture

    private static func makeFixture(home: URL, apps: URL) throws {
        let manager = FileManager.default
        // Sizes: a hard link pair, a symbolic link to a file and one to a folder outside the measured one.
        try write(home, "Documents/a.bin", bytes: small)
        try write(home, "Documents/sub/b.bin", bytes: small)
        try manager.linkItem(at: home.appendingPathComponent("Documents/sub/b.bin"),
                             to: home.appendingPathComponent("Documents/sub/b-link.bin"))
        try manager.createDirectory(at: home.appendingPathComponent("Documents/other"), withIntermediateDirectories: true)
        try manager.linkItem(at: home.appendingPathComponent("Documents/sub/b.bin"),
                             to: home.appendingPathComponent("Documents/other/b-link.bin"))
        try write(home, "Elsewhere/huge.bin", bytes: big)
        try manager.createSymbolicLink(at: home.appendingPathComponent("Documents/to-elsewhere"),
                                       withDestinationURL: home.appendingPathComponent("Elsewhere"))
        try manager.createSymbolicLink(at: home.appendingPathComponent("Documents/to-file"),
                                       withDestinationURL: home.appendingPathComponent("Elsewhere/huge.bin"))
        try manager.createSymbolicLink(at: home.appendingPathComponent("LinkedFolder"),
                                       withDestinationURL: home.appendingPathComponent("Elsewhere"))

        // Large files and what must not be listed.
        try write(home, "Downloads/installer.dmg", bytes: big)
        try write(home, "Downloads/just-under.zip", bytes: 900_000)
        try write(home, "Downloads/.partial.download", bytes: big)
        try write(home, "Downloads/Some.app/Contents/Resources/assets.car", bytes: big)
        try write(home, "Downloads/Some.app/Contents/Frameworks/Core.framework/Core", bytes: big)
        try write(home, "Downloads/project/.repo/objects/pack/pack-1.pack", bytes: big)
        try write(home, "Downloads/project/build/output.mp4", bytes: big)
        try write(home, "Pictures/Photos Library.photoslibrary/originals/1.heic", bytes: 700_000)
        try write(home, "Pictures/Photos Library.photoslibrary/originals/2.heic", bytes: 700_000)
        try write(home, "Pictures/Photos Library.photoslibrary/database/Photos.sqlite", bytes: big)
        try write(home, "Pictures/Small.photoslibrary/originals/1.heic", bytes: small)
        try write(home, "Virtual Machines/Windows.vmwarevm/disk.vmdk", bytes: big)
        try write(home, "Library/Application Support/SomeApp/data.sqlite", bytes: big)
        try write(home, "Library/Containers/com.example.app/Data/cache.db", bytes: big)
        try write(home, "Library/loose.db", bytes: big)
        try write(home, "Library/Mobile Documents/com~apple~CloudDocs/talk.key", bytes: big)
        try write(home, ".Trash/deleted.iso", bytes: big)
        try write(home, ".cache/models/model.gguf", bytes: big)
        try write(home, ".npm/cache/a.tgz", bytes: small)
        try write(home, "top-level.iso", bytes: big)
        try write(home, "notes.txt", bytes: small)

        try write(apps, "Editor.app/Contents/MacOS/Editor", bytes: big)
        try write(apps, "Tiny.app/Contents/MacOS/Tiny", bytes: small)
    }

    private static func write(_ root: URL, _ path: String, bytes: Int) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
    }

    // MARK: Tests

    private static func testVolume() throws {
        let usage = try require(DiskVolumeUsage(total: 1000, available: 200, importantAvailable: 350), "a volume reads")
        try expect(usage.purgeable == 150, "purgeable is the gap between the two available figures")
        try expect(usage.used == 650, "used leaves out free and purgeable space")
        try expect(usage.used + usage.purgeable + usage.available == usage.total, "the parts add up to the total")
        let plain = try require(DiskVolumeUsage(total: 1000, available: 200, importantAvailable: 0), "a plain volume reads")
        try expect(plain.purgeable == 0 && plain.used == 800, "a volume without the important-usage figure has no purgeable space")
        try expect(DiskVolumeUsage(total: 0, available: 0, importantAvailable: 0) == nil, "an empty volume is not a reading")
        let startup = try require(DiskVolumeUsage.read(volume: URL(fileURLWithPath: "/")), "the startup volume reads")
        try expect(startup.total > 0 && startup.used >= 0, "the startup volume has a capacity")
    }

    private static func testKinds() throws {
        let expected: [(String, DiskFileKind)] = [
            ("macOS.dmg", .diskImage), ("ubuntu.ISO", .diskImage), ("backup.tar.gz", .archive), ("a.zip", .archive),
            ("film.mkv", .video), ("clip.MOV", .video), ("take.wav", .audio), ("scan.psd", .image),
            ("disk.vmdk", .virtualMachine), ("Windows.vmwarevm", .virtualMachine), ("Linux.utm", .virtualMachine),
            ("Setup.pkg", .installer), ("iPhone.ipsw", .installer), ("Photos Library.photoslibrary", .library),
            ("Final Cut.fcpbundle", .library), ("llama.gguf", .model), ("weights.safetensors", .model),
            ("deck.key", .document), ("report.pdf", .document), ("mystery.xyz", .other), ("no-extension", .other),
        ]
        for (name, kind) in expected {
            try expect(DiskFileKind.of(name: name) == kind, "\(name) is \(kind.rawValue) (got \(DiskFileKind.of(name: name).rawValue))")
        }
        try expect(Set(DiskFileKind.allCases.map(\.title)).count == DiskFileKind.allCases.count, "every kind has its own title")
    }

    private static func testSorting() throws {
        func file(_ name: String, _ size: Int64, opened: TimeInterval?, modified: TimeInterval?) -> DiskLargeFile {
            DiskLargeFile(id: "/" + name, url: URL(fileURLWithPath: "/" + name), name: name, size: size, items: 1,
                          modified: modified.map(Date.init(timeIntervalSince1970:)),
                          opened: opened.map(Date.init(timeIntervalSince1970:)), kind: .other, isPackage: false,
                          rootID: "/", inCloud: false)
        }
        let files = [file("b", 10, opened: 300, modified: 100), file("a", 30, opened: nil, modified: 200),
                     file("c", 20, opened: nil, modified: nil)]
        try expect(files[0].lastUsed == Date(timeIntervalSince1970: 300), "last used is the later of opened and modified")
        try expect(DiskFileSort.sizeDesc.sorted(files).map(\.name) == ["a", "c", "b"], "largest first")
        try expect(DiskFileSort.sizeAsc.sorted(files).map(\.name) == ["b", "c", "a"], "smallest first")
        try expect(DiskFileSort.oldest.sorted(files).map(\.name) == ["a", "b", "c"], "longest unused first, undated last")
        try expect(DiskFileSort.newest.sorted(files).map(\.name) == ["b", "a", "c"], "most recent first, undated last")
        try expect(DiskFileSort.name.sorted(files).map(\.name) == ["a", "b", "c"], "by name")
    }

    private static func scanner(home: URL, apps: URL) -> DiskSpaceScanner {
        var scanner = DiskSpaceScanner(home: home, applications: apps)
        scanner.largeFileMinimum = minimum
        return scanner
    }

    private static func root(_ roots: [DiskRoot], _ name: String) throws -> DiskRoot {
        try require(roots.first { $0.id.hasSuffix("/" + name) }, "\(name) is listed")
    }

    private static func testRoots(home: URL, apps: URL) throws {
        let listing = scanner(home: home, apps: apps).roots()
        let ids = listing.roots.map { $0.id.replacingOccurrences(of: home.path, with: "~") }
        try expect(Array(ids.prefix(4)) == ["~/Documents", "~/Downloads", "~/Pictures", "~/Library"],
                   "the standard folders lead in their usual order (got \(ids))")
        try expect(ids.contains("~/Elsewhere") && ids.contains("~/Virtual Machines"), "the user's own folders are listed")
        try expect(!ids.contains("~/LinkedFolder"), "a symbolic link in the home folder is not a folder to measure")
        try expect(Array(ids.suffix(3)) == [apps.path, "~#hidden", "~/.Trash"],
                   "applications, hidden folders and the Trash close the list (got \(ids))")
        let hidden = try require(listing.roots.first { $0.kind == .hidden }, "dot-folders form one row")
        try expect(Set(hidden.urls.map(\.lastPathComponent)) == [".cache", ".npm"], "the Trash is not among the hidden folders")

        let files = try require(listing.files, "files in the home folder form a row")
        try expect(files.entry.items == 2 && files.entry.isMeasured, "both loose files are counted")
        try expect(files.entry.size >= Int64(big + small), "loose files are measured while listing")
        try expect(files.largeFiles.map(\.name) == ["top-level.iso"], "a large file in the home folder itself is listed")
    }

    private static func testSizes(home: URL, apps: URL) throws {
        let scanner = scanner(home: home, apps: apps)
        let roots = scanner.roots().roots
        let documents = try require(scanner.measure(try root(roots, "Documents")), "Documents is measured")
        let block = try allocated(home.appendingPathComponent("Documents/a.bin"))
        // a.bin + b.bin once: its two further links add nothing, and neither do the links to Elsewhere.
        try expect(documents.entry.size == block * 2,
                   "hard links count once and symbolic links are not followed (got \(documents.entry.size), want \(block * 2))")
        try expect(documents.entry.isMeasured && documents.entry.blocked == 0, "a readable folder is measured in full")
        try expect(documents.largeFiles.isEmpty, "a file behind a symbolic link is not listed")
        let children = Dictionary(uniqueKeysWithValues: documents.entry.children.map { ($0.name, $0) })
        try expect((children["sub"]?.size ?? 0) + (children["other"]?.size ?? 0) == block,
                   "a linked file adds to one subfolder only")
        try expect(children["此文件夹中的文件"]?.size == block && children["此文件夹中的文件"]?.items == 1,
                   "files directly in the folder form one row")
        try expect(children["to-elsewhere"] == nil, "a symbolic link is not a subfolder")
        try expect(documents.entry.children.first?.size == documents.entry.children.map(\.size).max(), "subfolders are largest first")

        // Within one scan a linked file is not counted again, whichever folder meets it next.
        let repeated = try require(scanner.measure(try root(roots, "Documents")), "Documents is measured twice")
        try expect(repeated.entry.size == block, "a linked file already counted adds nothing (got \(repeated.entry.size))")
        let fresh = Self.scanner(home: home, apps: apps)
        let again = try require(fresh.measure(try root(roots, "Documents")), "Documents is measured by a new scan")
        try expect(again.entry.size == documents.entry.size, "a new scan starts with no links counted")

        let hidden = try require(roots.first { $0.kind == .hidden }.flatMap { scanner.measure($0) }, "hidden folders are measured")
        try expect(hidden.entry.children.map(\.name) == [".cache", ".npm"], "each dot-folder is a row, largest first")
        try expect(hidden.entry.size == hidden.entry.children.reduce(0) { $0 + $1.size }, "the hidden row is the sum of its folders")
        try expect(hidden.largeFiles.isEmpty, "nothing in a dot-folder is a large file")

        let applications = try require(roots.first { $0.kind == .applications }.flatMap { scanner.measure($0) }, "applications are measured")
        try expect(applications.entry.children.map(\.name) == ["Editor.app", "Tiny.app"], "each app is a row, largest first")
        try expect(applications.largeFiles.isEmpty, "nothing in the applications folder is a large file")

        let trash = try require(roots.first { $0.kind == .trash }.flatMap { scanner.measure($0) }, "the Trash is measured")
        try expect(trash.entry.size >= Int64(big) && trash.largeFiles.isEmpty, "the Trash has a size and offers no large files")

        let link = DiskRoot(id: home.appendingPathComponent("LinkedFolder").path, name: "LinkedFolder", kind: .folder,
                            urls: [home.appendingPathComponent("LinkedFolder")])
        let linked = try require(scanner.measure(link), "a linked root is answered")
        try expect(linked.entry.size == 0 && linked.largeFiles.isEmpty, "a root that is a symbolic link is not followed")
    }

    private static func testLargeFiles(home: URL, apps: URL) throws {
        let scanner = scanner(home: home, apps: apps)
        var found: [String: DiskLargeFile] = [:]
        for root in scanner.roots().roots {
            let result = try require(scanner.measure(root), "\(root.name) is measured")
            for file in result.largeFiles {
                found[file.id.replacingOccurrences(of: home.path, with: "~")] = file
            }
        }
        let expected: Set<String> = [
            "~/Downloads/installer.dmg", "~/Downloads/project/build/output.mp4", "~/Elsewhere/huge.bin",
            "~/Pictures/Photos Library.photoslibrary", "~/Virtual Machines/Windows.vmwarevm",
            "~/Library/Mobile Documents/com~apple~CloudDocs/talk.key",
        ]
        try expect(Set(found.keys) == expected, "large files are exactly the user's own (got \(found.keys.sorted()))")

        let image = try require(found["~/Downloads/installer.dmg"], "the disk image is listed")
        try expect(image.kind == .diskImage && !image.isPackage && image.items == 1 && !image.inCloud, "a plain file is one item")
        try expect(image.size >= Int64(big) && image.modified != nil, "a large file has its size and date")
        try expect(image.rootID == home.appendingPathComponent("Downloads").path, "a large file knows its folder")

        let library = try require(found["~/Pictures/Photos Library.photoslibrary"], "the photo library is listed whole")
        try expect(library.isPackage && library.kind == .library, "a package is one item of its own kind")
        try expect(library.items >= 3 && library.size >= 2_600_000, "a package's size is everything inside it (got \(library.size))")
        try expect(found["~/Virtual Machines/Windows.vmwarevm"]?.kind == .virtualMachine, "a virtual machine is listed whole")
        try expect(found["~/Library/Mobile Documents/com~apple~CloudDocs/talk.key"]?.inCloud == true,
                   "an iCloud Drive file is marked as in the cloud")

        // Each of these is over the limit, or holds something that is, and must stay out.
        try expect(found["~/Downloads/just-under.zip"] == nil, "a file under the limit is not listed")
        try expect(!found.keys.contains { $0.contains(".app") }, "nothing inside an app bundle is listed, nor the bundle")
        try expect(!found.keys.contains { $0.contains("/.") }, "hidden files and the contents of hidden folders are not listed")
        try expect(!found.keys.contains { $0.contains("photoslibrary/") || $0.contains("vmwarevm/") },
                   "nothing inside a package is listed on its own")
        try expect(found["~/Pictures/Small.photoslibrary"] == nil, "a small package is not a large file")
        try expect(!found.keys.contains { $0.hasPrefix("~/Library/") && !$0.contains("Mobile Documents") },
                   "app data in the Library is not listed")

        // The page's limits filter what one scan kept.
        try expect(DiskLargeFileThreshold.allCases.map(\.rawValue) == [100_000_000, 500_000_000, 1_000_000_000], "three limits")
        try expect(DiskSpaceScanner.minimumLargeFileSize == DiskLargeFileThreshold.mb100.rawValue,
                   "the scan keeps everything the lowest limit shows")
    }

    private static func testUnreadable(home: URL, apps: URL) throws {
        let locked = home.appendingPathComponent("Locked")
        let inner = home.appendingPathComponent("Movies/private")
        try write(home, "Locked/secret.bin", bytes: small)
        try write(home, "Movies/open.bin", bytes: small)
        try write(home, "Movies/private/secret.bin", bytes: small)
        defer {
            chmod(locked.path, 0o755)
            chmod(inner.path, 0o755)
        }
        chmod(locked.path, 0)
        chmod(inner.path, 0)

        var scanner = scanner(home: home, apps: apps)
        let roots = scanner.roots().roots
        let whole = try require(scanner.measure(try root(roots, "Locked")), "the locked folder is answered")
        try expect(whole.entry.state == .unreadable, "a folder that cannot be opened is unreadable, not empty")

        let movies = try require(scanner.measure(try root(roots, "Movies")), "Movies is measured")
        try expect(movies.entry.isMeasured && movies.entry.blocked == 1, "an unreadable subfolder is counted (got \(movies.entry.blocked))")
        try expect(movies.entry.children.first { $0.name == "private" }?.state == .unreadable, "the unreadable subfolder says so")
        try expect(movies.entry.size == (try allocated(home.appendingPathComponent("Movies/open.bin"))), "the readable part is still measured")

        // A folder the scan was told to leave alone reads like one it could not open.
        scanner.skipping = [home.appendingPathComponent("Library/Containers").path]
        let library = try require(scanner.measure(try root(roots, "Library")), "Library is measured")
        let containers = try require(library.entry.children.first { $0.name == "Containers" }, "the skipped folder is still a row")
        try expect(containers.state == .unreadable && containers.size == 0 && library.entry.blocked == 1,
                   "a skipped folder is reported as unreadable")
    }

    private static func testCancel(home: URL, apps: URL) throws {
        let scanner = scanner(home: home, apps: apps)
        let downloads = try root(scanner.roots().roots, "Downloads")
        try expect(scanner.measure(downloads, isCancelled: { true }) == nil, "a cancelled measurement gives no result")
    }

    // MARK: Helpers

    private static func allocated(_ url: URL) throws -> Int64 {
        Int64(try require(try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize, "a file has a size"))
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw TestFailure(message: message) }
        return value
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
}
