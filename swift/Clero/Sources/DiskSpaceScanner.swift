import Darwin
import Foundation

// MARK: - Volume

/// How the startup volume's capacity splits. Purgeable space is what macOS frees on its own when room is needed
/// (local snapshots, evictable iCloud files, caches): the gap between the two "available" figures.
struct DiskVolumeUsage: Sendable, Equatable {
    let total: Int64
    /// Free right now, without macOS purging anything.
    let available: Int64
    let purgeable: Int64

    var used: Int64 { total - available - purgeable }

    init?(total: Int64, available: Int64, importantAvailable: Int64) {
        guard total > 0, available >= 0 else { return nil }
        self.total = total
        self.available = min(total, available)
        // Volumes that do not report the "important usage" figure answer 0: nothing counts as purgeable then.
        purgeable = max(0, min(total, importantAvailable) - self.available)
    }

    static func read(volume: URL) -> DiskVolumeUsage? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? volume.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity else { return nil }
        return DiskVolumeUsage(total: Int64(total), available: Int64(available),
                               importantAvailable: values.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

// MARK: - Folders

/// One row of the space breakdown: a folder, or a stand-in for several things (hidden folders, loose files).
struct DiskFolderEntry: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case folder
        case applications
        case trash
        /// Every dot-folder of the home folder as one row.
        case hidden
        /// The files that sit directly in the folder, as one row.
        case files
    }

    enum State: Sendable, Equatable {
        case pending
        case measured
        /// The folder itself could not be opened, so there is no size to show.
        case unreadable
    }

    let id: String
    /// Nil for rows that stand for several things.
    let url: URL?
    var name: String
    var kind: Kind = .folder
    var size: Int64 = 0
    var items = 0
    var state: State = .pending
    /// Folders inside this one that could not be read: the size is a lower bound when this is not zero.
    var blocked = 0
    var isPackage = false
    /// One level down, largest first. Empty for rows that cannot be opened further.
    var children: [DiskFolderEntry] = []

    var isMeasured: Bool { state == .measured }
}

/// Something the breakdown measures as one unit: a first-level folder of the home folder, the applications
/// folder, the Trash, or all dot-folders together.
struct DiskRoot: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let kind: DiskFolderEntry.Kind
    /// One folder, or for `.hidden` every dot-folder.
    let urls: [URL]

    var placeholder: DiskFolderEntry {
        DiskFolderEntry(id: id, url: urls.count == 1 ? urls[0] : nil, name: name, kind: kind)
    }
}

// MARK: - Large files

enum DiskFileKind: String, CaseIterable, Sendable, Identifiable {
    case diskImage, archive, video, audio, image, virtualMachine, installer, library, model, document, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .diskImage: return "磁盘镜像"
        case .archive: return "压缩包"
        case .video: return "视频"
        case .audio: return "音频"
        case .image: return "图片"
        case .virtualMachine: return "虚拟机"
        case .installer: return "安装包"
        case .library: return "媒体库"
        case .model: return "模型"
        case .document: return "文稿"
        case .other: return "其他"
        }
    }

    var symbol: String {
        switch self {
        case .diskImage: return "opticaldiscdrive"
        case .archive: return "doc.zipper"
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .virtualMachine: return "desktopcomputer"
        case .installer: return "shippingbox"
        case .library: return "photo.on.rectangle.angled"
        case .model: return "cpu"
        case .document: return "doc.text"
        case .other: return "doc"
        }
    }

    private static let extensions: [DiskFileKind: Set<String>] = [
        .diskImage: ["dmg", "iso", "img", "sparseimage", "sparsebundle", "cdr", "toast", "udf"],
        .archive: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "lz4", "cpgz", "aar"],
        .video: ["mp4", "mov", "mkv", "avi", "m4v", "wmv", "flv", "webm", "ts", "mts", "m2ts", "mpg", "mpeg", "rmvb",
                 "3gp", "vob", "braw", "r3d", "mxf", "prores"],
        .audio: ["wav", "aiff", "aif", "flac", "mp3", "m4a", "m4b", "ape", "ogg", "caf", "dsf"],
        .image: ["psd", "psb", "tif", "tiff", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "heic", "png",
                 "jpg", "jpeg", "exr", "bmp"],
        .virtualMachine: ["vmdk", "vdi", "qcow2", "qcow", "vhd", "vhdx", "hdd", "vmwarevm", "pvm", "utm", "ova", "ovf",
                          "box", "vmem"],
        .installer: ["pkg", "mpkg", "ipsw", "ipa", "apk", "xapk", "exe", "msi", "xip", "deb", "rpm", "appimage"],
        .library: ["photoslibrary", "migratedphotolibrary", "aplibrary", "fcpbundle", "imovielibrary", "tvlibrary",
                   "musiclibrary", "logicx", "band", "theater", "lrcat", "lrdata", "cocatalog"],
        .model: ["gguf", "ggml", "safetensors", "ckpt", "pt", "pth", "onnx", "mlmodel", "mlpackage", "mlmodelc", "tflite"],
        .document: ["pdf", "key", "pages", "numbers", "ppt", "pptx", "doc", "docx", "xls", "xlsx", "epub", "sketch",
                    "fig", "indd", "ai", "csv", "json", "txt", "log", "sql"],
    ]

    private static let byExtension: [String: DiskFileKind] = {
        var table: [String: DiskFileKind] = [:]
        for (kind, names) in extensions { for name in names { table[name] = kind } }
        return table
    }()

    /// The kind a file name's extension stands for. `backup.tar.gz` is an archive: only the last extension counts.
    static func of(name: String) -> DiskFileKind {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty ? .other : byExtension[ext] ?? .other
    }
}

struct DiskLargeFile: Identifiable, Sendable, Equatable {
    let id: String
    let url: URL
    let name: String
    let size: Int64
    /// 1 for a file; for a package, the files inside it.
    let items: Int
    let modified: Date?
    let opened: Date?
    let kind: DiskFileKind
    /// A photo library, virtual machine or other folder the Finder shows as one file. It is listed and removed whole.
    let isPackage: Bool
    /// The breakdown row this file was found under.
    let rootID: String
    /// In iCloud Drive or another cloud folder: putting it in the Trash removes it from the cloud as well.
    let inCloud: Bool

    /// The later of last opened and last modified: when the file was last of use to someone.
    var lastUsed: Date? {
        guard let opened else { return modified }
        guard let modified else { return opened }
        return max(opened, modified)
    }
}

enum DiskLargeFileThreshold: Int64, CaseIterable, Sendable, Identifiable {
    case mb100 = 100_000_000
    case mb500 = 500_000_000
    case gb1 = 1_000_000_000

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .mb100: return "100 MB"
        case .mb500: return "500 MB"
        case .gb1: return "1 GB"
        }
    }
}

enum DiskFileSort: String, CaseIterable, Sendable, Identifiable {
    case sizeDesc = "大小：从最大到最小"
    case sizeAsc = "大小：从最小到最大"
    case oldest = "时间：最久没用的在前"
    case newest = "时间：最近用过的在前"
    case name = "名称：A 到 Z"

    var id: String { rawValue }

    func sorted(_ files: [DiskLargeFile]) -> [DiskLargeFile] {
        files.sorted { first, second in
            switch self {
            case .sizeDesc:
                if first.size != second.size { return first.size > second.size }
            case .sizeAsc:
                if first.size != second.size { return first.size < second.size }
            case .oldest, .newest:
                // Files without a date go last either way.
                let a = first.lastUsed, b = second.lastUsed
                if a != b {
                    guard let a else { return false }
                    guard let b else { return true }
                    return self == .oldest ? a < b : a > b
                }
            case .name:
                let order = first.name.localizedStandardCompare(second.name)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return first.id < second.id
        }
    }
}

// MARK: - Shared scan state

/// Hard links already counted in this scan. The folders are measured in parallel, so the set is shared and
/// locked; only files with more than one link ever reach it.
final class DiskLinkLedger: @unchecked Sendable {
    private struct Key: Hashable {
        let device: Int32
        let inode: UInt64
    }

    private let lock = NSLock()
    private var seen = Set<Key>()

    /// True the first time a file is seen, false for every further link to it.
    func insert(device: Int32, inode: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return seen.insert(Key(device: device, inode: inode)).inserted
    }
}

/// What the scan is doing right now, written by the measuring tasks and read by the page a few times a second.
final class DiskScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var items = 0
    private var path = ""

    func add(_ count: Int, at path: String) {
        lock.lock()
        items += count
        self.path = path
        lock.unlock()
    }

    var snapshot: (items: Int, path: String) {
        lock.lock()
        defer { lock.unlock() }
        return (items, path)
    }
}

// MARK: - Scanner

struct DiskRootResult: Sendable {
    var entry: DiskFolderEntry
    var largeFiles: [DiskLargeFile]
}

/// Measures the home folder for the disk space page. Sizes are allocated sizes: a hard-linked file counts once,
/// symbolic links are not followed and other volumes mounted inside a folder are left out.
///
/// The same pass that measures a folder also collects its large files, so the home folder is walked once.
struct DiskSpaceScanner: Sendable {
    /// The smallest file the scan keeps. The page's thresholds only filter what was kept, so switching between
    /// them needs no new scan.
    static let minimumLargeFileSize = DiskLargeFileThreshold.mb100.rawValue

    /// Code bundles. Their insides belong to the app, and the bundle itself is the applications page's business,
    /// so neither is listed as a large file.
    static let bundleExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "kext", "appex", "xpc", "systemextension", "dext", "component",
        "prefpane", "saver", "qlgenerator", "mdimporter", "wdgt", "vst", "vst3", "driver", "xcframework",
    ]

    /// Document packages that count as one file even where the system does not know their type (the app that
    /// declares it may be gone).
    static let packageExtensions: Set<String> = [
        "photoslibrary", "migratedphotolibrary", "aplibrary", "fcpbundle", "imovielibrary", "tvlibrary", "musiclibrary",
        "logicx", "band", "theater", "vmwarevm", "pvm", "utm", "sparsebundle", "xcarchive", "mlpackage", "lrdata",
    ]

    /// The only places in ~/Library whose files are the user's own documents. Everything else there is some
    /// app's database, container or cache, and removing a file from it breaks the app.
    static let libraryDocumentFolders: Set<String> = ["Mobile Documents", "CloudStorage"]

    let home: URL
    var applications: URL? = URL(fileURLWithPath: "/Applications", isDirectory: true)
    /// Folders the scan must not open: without Full Disk Access, opening another app's container makes macOS
    /// ask the user about it. They are reported like any folder that could not be read.
    var skipping: Set<String> = []
    /// The smallest file kept as a large file. Tests lower it so fixtures stay small.
    var largeFileMinimum = DiskSpaceScanner.minimumLargeFileSize
    var links = DiskLinkLedger()
    var progress: DiskScanProgress?

    private var libraryPath: String { home.appendingPathComponent("Library").path }

    // MARK: Listing

    /// The rows of the breakdown, unmeasured, in a fixed reading order: the standard folders first, then the
    /// user's own, then applications, hidden folders and the Trash. The files lying directly in the home folder
    /// are cheap to add up, so their row comes back measured, together with any large ones among them.
    func roots() -> (roots: [DiskRoot], files: DiskRootResult?) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isVolumeKey,
                                      .totalFileAllocatedSizeKey, .linkCountKey, .contentModificationDateKey,
                                      .contentAccessDateKey]
        let listed = (try? manager.contentsOfDirectory(at: home, includingPropertiesForKeys: keys, options: [])) ?? []
        var folders: [DiskRoot] = []
        var hidden: [URL] = []
        var trash: DiskRoot?
        var files = DiskFolderEntry(id: home.path + "#files", url: nil, name: "主目录中的文件", kind: .files, state: .measured)
        var large: [DiskLargeFile] = []

        for item in listed.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
            let name = item.lastPathComponent
            if values.isDirectory == true {
                guard values.isVolume != true else { continue }
                if name == ".Trash" {
                    trash = DiskRoot(id: item.path, name: "废纸篓", kind: .trash, urls: [item])
                } else if name.hasPrefix(".") {
                    hidden.append(item)
                } else {
                    folders.append(DiskRoot(id: item.path, name: manager.displayName(atPath: item.path), kind: .folder,
                                            urls: [item]))
                }
            } else if values.isRegularFile == true, let size = countedSize(of: item, values) {
                files.size += size
                files.items += 1
                if size >= largeFileMinimum, !name.hasPrefix(".") {
                    large.append(largeFile(item, size: size, values: values, rootID: files.id))
                }
            }
        }

        // The folders macOS creates for every user lead, in the Finder sidebar's order.
        let standard = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Library"]
        func rank(_ root: DiskRoot) -> Int { standard.firstIndex(of: root.urls[0].lastPathComponent) ?? standard.count }
        var roots = folders.enumerated().sorted {
            rank($0.element) != rank($1.element) ? rank($0.element) < rank($1.element) : $0.offset < $1.offset
        }.map(\.element)
        if let applications, (try? applications.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            roots.append(DiskRoot(id: applications.path, name: manager.displayName(atPath: applications.path),
                                  kind: .applications, urls: [applications]))
        }
        if !hidden.isEmpty {
            roots.append(DiskRoot(id: home.path + "#hidden", name: "隐藏的文件夹", kind: .hidden, urls: hidden))
        }
        if let trash { roots.append(trash) }
        return (roots, files.items > 0 ? DiskRootResult(entry: files, largeFiles: large) : nil)
    }

    // MARK: Measuring

    /// Measures one row. Returns nil when cancelled part-way: a half-walked folder has no size worth showing.
    func measure(_ root: DiskRoot, isCancelled: () -> Bool = { false }) -> DiskRootResult? {
        var entry = root.placeholder
        var large: [DiskLargeFile] = []
        switch root.kind {
        case .hidden:
            // Tools keep their own data in dot-folders, so nothing in them is offered as a large file.
            for url in root.urls {
                guard let walk = walk(url, collecting: nil, rootID: root.id, isCancelled: isCancelled) else { return nil }
                entry.children.append(walk.entry(for: url, name: url.lastPathComponent, children: false))
                entry.size += walk.bytes
                entry.items += walk.items
                entry.blocked += walk.blocked + (walk.unreadable ? 1 : 0)
            }
            entry.children = Self.largestFirst(entry.children)
            entry.state = .measured
        case .files:
            return nil
        case .folder, .applications, .trash:
            let url = root.urls[0]
            let ext = url.pathExtension.lowercased()
            let isBundle = Self.bundleExtensions.contains(ext)
            let isPackage = !isBundle && Self.isPackage(url, extension: ext)
            // What the walk may list as large files: nothing outside the home folder, in the Trash or in a
            // bundle; in ~/Library only the document folders; a package counts whole, further down.
            var collecting: Collecting?
            if root.kind == .folder && !isBundle && !isPackage {
                collecting = url.path == libraryPath ? .only(Self.libraryDocumentFolders) : .everything
            }
            guard let walk = walk(url, collecting: collecting, rootID: root.id, isCancelled: isCancelled) else { return nil }
            entry = walk.entry(for: url, name: root.name, children: true)
            entry.kind = root.kind
            entry.isPackage = isPackage || isBundle
            large = walk.largeFiles
            if isPackage && walk.bytes >= largeFileMinimum {
                large.append(DiskLargeFile(id: url.path, url: url, name: url.lastPathComponent, size: walk.bytes,
                                           items: walk.items, modified: walk.newest, opened: nil,
                                           kind: DiskFileKind.of(name: url.lastPathComponent), isPackage: true,
                                           rootID: root.id, inCloud: false))
            }
        }
        return DiskRootResult(entry: entry, largeFiles: large)
    }

    private enum Collecting {
        case everything
        /// Only inside the first-level folders with these names.
        case only(Set<String>)
    }

    private struct Walk {
        var bytes: Int64 = 0
        var items = 0
        var newest: Date?
        var unreadable = false
        var blocked = 0
        var children: [DiskFolderEntry] = []
        var largeFiles: [DiskLargeFile] = []

        func entry(for url: URL, name: String, children withChildren: Bool) -> DiskFolderEntry {
            DiskFolderEntry(id: url.path, url: url, name: name, size: bytes, items: items,
                            state: unreadable ? .unreadable : .measured, blocked: blocked,
                            children: withChildren ? DiskSpaceScanner.largestFirst(children) : [])
        }
    }

    /// The folders the enumerator could not open, noted from its error handler.
    private final class Failures {
        var paths = Set<String>()
    }

    /// A package being walked: its files add up to one large-file candidate.
    private struct PackageScope {
        let level: Int
        let url: URL
        var bytes: Int64 = 0
        var items = 0
        var newest: Date?
    }

    private func walk(_ root: URL, collecting: Collecting?, rootID: String, isCancelled: () -> Bool) -> Walk? {
        var result = Walk()
        var information = stat()
        // A root that is itself a symbolic link is not followed; it takes no space worth counting.
        guard lstat(root.path, &information) == 0, information.st_mode & S_IFMT == S_IFDIR else { return result }
        guard !skipping.contains(root.path), Self.canRead(root) else {
            result.unreadable = true
            return result
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey,
                                      .totalFileAllocatedSizeKey, .linkCountKey, .contentModificationDateKey,
                                      .contentAccessDateKey]
        let keySet = Set(keys)
        let failures = Failures()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { url, _ in
                                                              failures.paths.insert(url.path)
                                                              return true
                                                          }) else {
            result.unreadable = true
            return result
        }

        var child: DiskFolderEntry?
        var looseFiles = DiskFolderEntry(id: root.path + "#files", url: nil, name: "此文件夹中的文件", kind: .files,
                                         state: .measured)
        var package: PackageScope?
        // Depth of the folder whose contents are not offered as large files, while the walk is inside it.
        var suppressedLevel: Int?
        var unreported = 0
        var cancelled = false
        var finished = false

        func closeChild() {
            guard var done = child else { return }
            if failures.paths.contains(done.id) { done.state = .unreadable }
            result.children.append(done)
            child = nil
        }

        func closePackage() {
            guard let done = package else { return }
            package = nil
            guard done.bytes >= largeFileMinimum else { return }
            result.largeFiles.append(DiskLargeFile(
                id: done.url.path, url: done.url, name: done.url.lastPathComponent, size: done.bytes, items: done.items,
                modified: done.newest, opened: nil, kind: DiskFileKind.of(name: done.url.lastPathComponent),
                isPackage: true, rootID: rootID, inCloud: isInCloud(done.url)))
        }

        func visit(_ item: URL) {
            let level = walker.level
            if let open = package, level <= open.level { closePackage() }
            if let suppressed = suppressedLevel, level <= suppressed { suppressedLevel = nil }
            if level == 1 { closeChild() }
            guard let values = try? item.resourceValues(forKeys: keySet), values.isSymbolicLink != true else { return }

            if values.isDirectory == true {
                if values.isVolume == true {
                    walker.skipDescendants()
                    return
                }
                result.items += 1
                if level == 1 {
                    child = DiskFolderEntry(id: item.path, url: item, name: item.lastPathComponent, state: .measured)
                } else {
                    child?.items += 1
                }
                if skipping.contains(item.path) {
                    failures.paths.insert(item.path)
                    walker.skipDescendants()
                    return
                }
                package?.items += 1
                guard let collecting, package == nil, suppressedLevel == nil else { return }
                let name = item.lastPathComponent
                let ext = (name as NSString).pathExtension.lowercased()
                if case .only(let allowed) = collecting, level == 1, !allowed.contains(name) {
                    suppressedLevel = level
                } else if name.hasPrefix(".") || Self.bundleExtensions.contains(ext) {
                    suppressedLevel = level
                } else if Self.isPackage(item, extension: ext) {
                    if level == 1 { child?.isPackage = true }
                    package = PackageScope(level: level, url: item)
                }
                return
            }

            guard values.isRegularFile == true, let size = countedSize(of: item, values) else { return }
            result.bytes += size
            result.items += 1
            result.newest = Self.later(result.newest, values.contentModificationDate)
            if level == 1 {
                looseFiles.size += size
                looseFiles.items += 1
            } else {
                child?.size += size
                child?.items += 1
            }
            if package != nil {
                package?.bytes += size
                package?.items += 1
                let newest = Self.later(package?.newest, values.contentModificationDate)
                package?.newest = newest
            } else if collecting != nil, suppressedLevel == nil, size >= largeFileMinimum,
                      !item.lastPathComponent.hasPrefix(".") {
                // A file lying directly in ~/Library is app data like the rest of it.
                if case .only = collecting, level == 1 { return }
                result.largeFiles.append(largeFile(item, size: size, values: values, rootID: rootID))
            }
        }

        // The enumerator hands out autoreleased URLs, and a task's thread never drains them on its own: over a
        // home folder that is millions of objects.
        while !finished && !cancelled {
            autoreleasepool {
                guard !isCancelled() else {
                    cancelled = true
                    return
                }
                for _ in 0..<512 {
                    guard let item = walker.nextObject() as? URL else {
                        finished = true
                        break
                    }
                    visit(item)
                    unreported += 1
                }
                progress?.add(unreported, at: child?.id ?? root.path)
                unreported = 0
            }
        }
        guard !cancelled else { return nil }
        closePackage()
        closeChild()
        if looseFiles.items > 0 { result.children.append(looseFiles) }
        result.blocked = failures.paths.count
        return result
    }

    // MARK: Parts

    /// A file's allocated size, or nil when another hard link to it was already counted.
    private func countedSize(of item: URL, _ values: URLResourceValues) -> Int64? {
        if (values.linkCount ?? 1) > 1 {
            var information = stat()
            if lstat(item.path, &information) == 0,
               !links.insert(device: information.st_dev, inode: UInt64(information.st_ino)) { return nil }
        }
        return Int64(values.totalFileAllocatedSize ?? 0)
    }

    private func largeFile(_ item: URL, size: Int64, values: URLResourceValues, rootID: String) -> DiskLargeFile {
        DiskLargeFile(id: item.path, url: item, name: item.lastPathComponent, size: size, items: 1,
                      modified: values.contentModificationDate, opened: values.contentAccessDate,
                      kind: DiskFileKind.of(name: item.lastPathComponent), isPackage: false, rootID: rootID,
                      inCloud: isInCloud(item))
    }

    private func isInCloud(_ url: URL) -> Bool {
        Self.libraryDocumentFolders.contains { url.path.hasPrefix(libraryPath + "/" + $0 + "/") }
    }

    /// Whether the Finder would show the folder as one file. The system is only asked about folders whose name
    /// has an extension, which keeps the question off nearly every folder of the walk.
    static func isPackage(_ url: URL, extension ext: String) -> Bool {
        guard !ext.isEmpty else { return false }
        if packageExtensions.contains(ext) { return true }
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    static func canRead(_ folder: URL) -> Bool {
        guard let directory = opendir(folder.path) else { return false }
        defer { closedir(directory) }
        errno = 0
        return readdir(directory) != nil || errno == 0
    }

    static func largestFirst(_ entries: [DiskFolderEntry]) -> [DiskFolderEntry] {
        entries.enumerated().sorted {
            $0.element.size != $1.element.size ? $0.element.size > $1.element.size : $0.offset < $1.offset
        }.map(\.element)
    }

    private static func later(_ first: Date?, _ second: Date?) -> Date? {
        guard let first else { return second }
        guard let second else { return first }
        return max(first, second)
    }
}
