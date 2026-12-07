import Darwin
import Foundation

/// Read-only snapshot of receipts on the startup volume. Share one per scanner pass.
struct PackageReceiptInventory {
    struct Receipt: Equatable {
        let bomURL: URL
        let plistURL: URL

        var fileURLs: [URL] { [bomURL, plistURL] }
    }

    private struct PayloadFile: Equatable {
        let size: Int64
        let checksum: UInt32
    }

    private struct ReceiptFile {
        let url: URL
        let original: stat

        init?(_ url: URL) {
            guard let file = PackageReceiptInventory.trustedStatus(url, type: S_IFREG) else { return nil }
            self.url = url
            original = file
        }

        /// Identity of this version of the file, as `isCurrent` compares it.
        var stamp: [Int64] {
            [Int64(original.st_dev), Int64(bitPattern: UInt64(original.st_ino)), Int64(original.st_size),
             Int64(original.st_ctimespec.tv_sec), Int64(original.st_ctimespec.tv_nsec)]
        }

        var isCurrent: Bool {
            guard let file = PackageReceiptInventory.trustedStatus(url, type: S_IFREG) else { return false }
            return file.st_dev == original.st_dev && file.st_ino == original.st_ino &&
                file.st_size == original.st_size && file.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec &&
                file.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
        }
    }

    private struct Package {
        let receipt: Receipt
        let bom: ReceiptFile
        let plist: ReceiptFile
        let files: [String: PayloadFile]
    }

    private static let receiptDirectory = URL(fileURLWithPath: "/private/var/db/receipts", isDirectory: true)
    private static let maxPlistBytes = 1_048_576
    private static let maxBOMListingBytes = 32 * 1_048_576
    private static let enclosingPackageExtensions: Set<String> = [
        "app", "framework", "bundle", "xpc", "appex", "plugin", "saver", "prefpane", "systemextension"
    ]

    /// What `lsbom` said about one receipt. Listing every receipt on every scan is slow, so the answer is kept
    /// for the process and reused while both receipt files are unchanged. `package` is nil for a receipt that
    /// lists no application.
    private struct Listing {
        let bom: ReceiptFile
        let plist: ReceiptFile
        let package: Package?
    }

    private final class ListingCache: @unchecked Sendable {
        private let lock = NSLock()
        private var listings: [String: Listing] = [:]

        subscript(path: String) -> Listing? {
            get { lock.withLock { listings[path] } }
            set { lock.withLock { listings[path] = newValue } }
        }

        func keep(_ paths: Set<String>) {
            lock.withLock { listings = listings.filter { paths.contains($0.key) } }
        }
    }

    private static let listings = ListingCache()

    /// The listings kept between launches. Without it every launch ran `lsbom` once per receipt (hundreds of
    /// processes reading every bill of materials). An entry is used only while both receipt files still have the
    /// stamps it was made from; only the few paths the matching needs are stored.
    private struct StoredListing: Codable {
        let bom: [Int64]
        let plist: [Int64]
        let files: [String: [Int64]]
    }

    private final class StoredListings: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: StoredListing]
        private var changed = false
        let url: URL

        init(url: URL) {
            self.url = url
            entries = (try? Data(contentsOf: url))
                .flatMap { try? PropertyListDecoder().decode([String: StoredListing].self, from: $0) } ?? [:]
        }

        subscript(path: String) -> StoredListing? {
            get { lock.withLock { entries[path] } }
            set { lock.withLock { entries[path] = newValue; changed = true } }
        }

        func keep(_ paths: Set<String>) {
            lock.withLock {
                let kept = entries.filter { paths.contains($0.key) }
                if kept.count != entries.count { entries = kept; changed = true }
            }
        }

        /// Writes only when something changed since the last save.
        func saveIfChanged() {
            let snapshot: [String: StoredListing]? = lock.withLock {
                guard changed else { return nil }
                changed = false
                return entries
            }
            guard let snapshot, let data = try? PropertyListEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let stored = StoredListings(url: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/local.clero/receipt-listings.plist"))

    private let packages: [Package]

    init() {
        let root = Self.receiptDirectory
        guard Self.trustedStatus(root, type: S_IFDIR) != nil,
              let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            packages = []
            return
        }
        let receipts = files.filter { $0.pathExtension == "plist" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        Self.listings.keep(Set(receipts.map(\.path)))
        Self.stored.keep(Set(receipts.map(\.path)))
        packages = receipts.concurrentMap(Self.readPackage).compactMap { $0 }
        Self.stored.saveIfChanged()
    }

    /// Matches the current installed bundle, including its primary executable.
    /// Package IDs and bundle IDs can differ. No receipt path is inferred from a bundle ID.
    func receipts(forApplicationAt url: URL, bundleIdentifier: String) -> [Receipt] {
        guard url.isFileURL, !bundleIdentifier.isEmpty else { return [] }
        let app = url.standardizedFileURL
        guard app.pathExtension.lowercased() == "app",
              !app.pathComponents.dropLast().contains(where: { component in
                  [".Trash", ".Trashes", "AppTranslocation"].contains(component) ||
                      Self.enclosingPackageExtensions.contains((component as NSString).pathExtension.lowercased())
              }),
              app.resolvingSymlinksInPath().path == app.path,
              Self.status(app, type: S_IFDIR) != nil else { return [] }

        let infoURL = app.appendingPathComponent("Contents/Info.plist")
        guard packages.contains(where: { $0.files[infoURL.path] != nil }),
              infoURL.resolvingSymlinksInPath().path == infoURL.path,
              let data = Self.plistData(infoURL),
              let info = Self.dictionary(data),
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL",
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, executable != ".", executable != "..",
              !executable.contains("/"), !executable.utf8.contains(0) else { return [] }

        let executableURL = app.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable)
        guard executableURL.resolvingSymlinksInPath().path == executableURL.path,
              let binary = Self.status(executableURL, type: S_IFREG),
              binary.st_size > 0, binary.st_mode & 0o111 != 0 else { return [] }

        let infoFile = PayloadFile(size: Int64(data.count), checksum: Self.posixChecksum(data))
        return packages.compactMap { package in
            let receipt = package.receipt
            guard package.files[infoURL.path] == infoFile,
                  package.files[executableURL.path]?.size == binary.st_size,
                  package.bom.isCurrent, package.plist.isCurrent else { return nil }
            return receipt
        }
    }

    private static func readPackage(_ plistURL: URL) -> Package? {
        if let known = listings[plistURL.path], known.bom.isCurrent, known.plist.isCurrent { return known.package }
        let bomURL = plistURL.deletingPathExtension().appendingPathExtension("bom")
        if let saved = stored[plistURL.path], let plistFile = ReceiptFile(plistURL), let bomFile = ReceiptFile(bomURL),
           saved.plist == plistFile.stamp, saved.bom == bomFile.stamp {
            var files: [String: PayloadFile] = [:]
            for (path, value) in saved.files where value.count == 2 {
                files[path] = PayloadFile(size: value[0], checksum: UInt32(truncatingIfNeeded: value[1]))
            }
            let package = files.isEmpty ? nil : Package(receipt: Receipt(bomURL: bomURL, plistURL: plistURL),
                                                        bom: bomFile, plist: plistFile, files: files)
            listings[plistURL.path] = Listing(bom: bomFile, plist: plistFile, package: package)
            return package
        }
        let identifier = plistURL.deletingPathExtension().lastPathComponent
        guard !identifier.isEmpty,
              let plistFile = ReceiptFile(plistURL),
              let data = plistData(plistURL),
              let metadata = dictionary(data),
              metadata["PackageIdentifier"] as? String == identifier,
              let location = metadata["InstallPrefixPath"] as? String else { return nil }
        let prefix = location.split(separator: "/")
        guard !prefix.contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        let base = prefix.isEmpty ? "" : "/" + prefix.joined(separator: "/")

        guard let bomFile = ReceiptFile(bomURL),
              let listing = bomListing(bomURL) else { return nil }
        var files: [String: PayloadFile] = [:]
        for line in listing.split(separator: "\n") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count == 3, columns[0].hasPrefix("./") else { continue }
            let relative = columns[0].dropFirst(2)
            let components = relative.split(separator: "/", omittingEmptySubsequences: false)
            // Index only app Info.plists and direct files in their Contents/MacOS directories.
            let isInfo = components.count >= 3 && components.suffix(2).elementsEqual(["Contents", "Info.plist"])
                && components[components.count - 3].lowercased().hasSuffix(".app")
            let isExecutable = components.count >= 4
                && components.dropLast().suffix(2).elementsEqual(["Contents", "MacOS"])
                && components[components.count - 4].lowercased().hasSuffix(".app")
            guard isInfo || isExecutable,
                  !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  let size = Int64(columns[1]), size > 0, let checksum = UInt32(columns[2]) else { continue }
            let path = base + "/" + relative
            // Refuse an ambiguous manifest with conflicting entries for an indexed file.
            let entry = PayloadFile(size: size, checksum: checksum)
            if let previous = files.updateValue(entry, forKey: path), previous != entry {
                files.removeAll()
                break
            }
        }
        guard bomFile.isCurrent, plistFile.isCurrent else { return nil }
        let package = files.isEmpty ? nil : Package(receipt: Receipt(bomURL: bomURL, plistURL: plistURL),
                                                    bom: bomFile, plist: plistFile, files: files)
        listings[plistURL.path] = Listing(bom: bomFile, plist: plistFile, package: package)
        stored[plistURL.path] = StoredListing(bom: bomFile.stamp, plist: plistFile.stamp,
                                              files: files.mapValues { [$0.size, Int64($0.checksum)] })
        return package
    }

    private static func bomListing(_ url: URL) -> String? {
        let process = Process()
        let pipe = Pipe()
        let exited = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lsbom")
        process.arguments = ["-f", "-p", "fsc", url.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in exited.signal() }
        let handle = pipe.fileHandleForReading
        defer { try? handle.close() }
        do {
            try process.run()
            var data = Data()
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                guard chunk.count <= maxBOMListingBytes - data.count else {
                    try? handle.close()
                    if process.isRunning { process.terminate() }
                    exited.wait()
                    return nil
                }
                data.append(chunk)
            }
            exited.wait()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            try? handle.close()
            if process.isRunning { process.terminate() }
            return nil
        }
    }

    private static func plistData(_ url: URL) -> Data? {
        guard let file = status(url, type: S_IFREG), file.st_size > 0, file.st_size <= maxPlistBytes,
              let data = try? Data(contentsOf: url), data.count == file.st_size else { return nil }
        return data
    }

    private static func dictionary(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func status(_ url: URL, type: mode_t) -> stat? {
        var result = stat()
        guard lstat(url.path, &result) == 0, result.st_mode & S_IFMT == type else { return nil }
        return result
    }

    private static func trustedStatus(_ url: URL, type: mode_t) -> stat? {
        guard let file = status(url, type: type), file.st_uid == 0, file.st_mode & 0o022 == 0 else { return nil }
        return file
    }

    // lsbom's checksum is POSIX cksum, which also feeds the byte count into the CRC.
    private static func posixChecksum(_ data: Data) -> UInt32 {
        func feed(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
            var value = crc ^ (UInt32(byte) << 24)
            for _ in 0..<8 {
                value = (value << 1) ^ (value & 0x8000_0000 == 0 ? 0 : 0x04C1_1DB7)
            }
            return value
        }
        var crc: UInt32 = 0
        for byte in data { crc = feed(crc, byte) }
        var length = data.count
        while length > 0 {
            crc = feed(crc, UInt8(truncatingIfNeeded: length))
            length >>= 8
        }
        return ~crc
    }
}

extension Array {
    /// Maps on several cores and keeps the order. `transform` must not touch shared mutable state.
    func concurrentMap<T>(_ transform: (Element) -> T) -> [T] {
        guard count > 1 else { return map(transform) }
        return withoutActuallyEscaping(transform) { transform in
            var results = [T?](repeating: nil, count: count)
            results.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let slots = buffer
                nonisolated(unsafe) let work = transform
                nonisolated(unsafe) let items = self
                DispatchQueue.concurrentPerform(iterations: items.count) { index in
                    slots[index] = work(items[index])
                }
            }
            return results.map { $0! }
        }
    }
}

/// A value computed on another core while the caller carries on; `value` waits for it.
final class Background<T>: @unchecked Sendable {
    private var result: T?
    private let done = DispatchSemaphore(value: 0)

    init(_ work: @escaping @Sendable () -> T) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.result = work()
            self.done.signal()
        }
    }

    var value: T {
        done.wait()
        defer { done.signal() }
        return result!
    }
}
