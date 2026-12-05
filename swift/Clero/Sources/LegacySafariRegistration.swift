import CoreFoundation
import Darwin
import Foundation

struct LegacySafariRegistration: Codable, Hashable, Sendable {
    let registryURL: URL
    let registryParentIdentity: FileIdentity
    let entryData: Data
    let archiveFilename: String
    let bundleIdentifier: String
    let originalIndex: Int

    private static let registryName = "Extensions.plist"
    private static let extensionsKey = "Installed Extensions"
    private static let archiveKey = "Archive File Name"
    private static let identifierKey = "Bundle Identifier"
    private static let mutationLock = NSLock()

    private enum CodingKeys: String, CodingKey {
        case registryURL, registryParentIdentity, entryData, originalIndex
    }

    private enum RegistryError: LocalizedError {
        case changed, invalid, conflict

        var errorDescription: String? {
            switch self {
            case .changed: return "旧版 Safari 扩展的注册文件或所在文件夹已变化。"
            case .invalid: return "无法读取旧版 Safari 扩展的注册记录。"
            case .conflict: return "旧版 Safari 扩展的注册记录不存在或存在冲突。"
            }
        }
    }

    nonisolated init?(registry: RemovalTarget, entry: [String: Any], index: Int) {
        guard !registry.identity.isDirectory, !registry.identity.isSymbolicLink,
              PropertyListSerialization.propertyList(entry, isValidFor: .binary),
              let data = try? PropertyListSerialization.data(fromPropertyList: entry, format: .binary, options: 0) else {
            return nil
        }
        self.init(url: registry.url, parent: registry.parentIdentity, data: data, index: index)
    }

    private nonisolated init?(url: URL, parent: FileIdentity, data: Data, index: Int) {
        guard url.isFileURL, url.lastPathComponent == Self.registryName,
              parent.isDirectory, !parent.isSymbolicLink, index >= 0,
              let entry = try? Self.decodeEntry(data),
              let filename = entry[Self.archiveKey] as? String,
              filename.hasSuffix(".safariextz"), filename != ".safariextz",
              filename.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\").union(.controlCharacters)) == nil,
              let identifier = entry[Self.identifierKey] as? String,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        registryURL = url
        registryParentIdentity = parent
        entryData = data
        archiveFilename = filename
        bundleIdentifier = identifier
        originalIndex = index
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let url = try container.decode(URL.self, forKey: .registryURL)
        let parent = try container.decode(FileIdentity.self, forKey: .registryParentIdentity)
        let data = try container.decode(Data.self, forKey: .entryData)
        let index = try container.decode(Int.self, forKey: .originalIndex)
        guard let registration = Self(url: url, parent: parent, data: data, index: index) else {
            throw DecodingError.dataCorruptedError(forKey: .entryData, in: container,
                                                   debugDescription: "Invalid legacy Safari registration")
        }
        self = registration
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.registryURL == rhs.registryURL, lhs.registryParentIdentity == rhs.registryParentIdentity,
              lhs.archiveFilename == rhs.archiveFilename, lhs.bundleIdentifier == rhs.bundleIdentifier,
              lhs.originalIndex == rhs.originalIndex else { return false }
        if lhs.entryData == rhs.entryData { return true }
        // Independent scans can serialize the same dictionary in different key orders.
        guard let left = try? decodeEntry(lhs.entryData), let right = try? decodeEntry(rhs.entryData) else { return false }
        return equalPlistValues(left, right)
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(registryURL)
        hasher.combine(registryParentIdentity)
        hasher.combine(archiveFilename)
        hasher.combine(bundleIdentifier)
        hasher.combine(originalIndex)
    }

    nonisolated static func readContents(of target: RemovalTarget) throws -> Data {
        let directory = try openParent(of: target)
        defer { close(directory) }
        return try readSnapshot(target, in: directory).data
    }

    nonisolated func remove(matching target: RemovalTarget, contents: Data) throws -> (target: RemovalTarget, data: Data) {
        Self.mutationLock.lock()
        defer { Self.mutationLock.unlock() }
        let directory = try openRegistryParent(for: target)
        defer { close(directory) }
        let snapshot = try Self.readSnapshot(target, in: directory)
        guard snapshot.data == contents else { throw RegistryError.changed }

        var document = try Document(snapshot.data)
        let matches = matchingIndices(in: document.entries)
        let entry = try Self.decodeEntry(entryData)
        guard matches.count == 1, let index = matches.first,
              Self.equalPlistValues(entry, document.entries[index]) else { throw RegistryError.conflict }
        document.entries.remove(at: index)
        let data = try document.encode()
        let updated = try replaceRegistry(target, snapshot: snapshot, data: data, in: directory)
        return (updated, data)
    }

    nonisolated func validateRestore() throws {
        _ = try prepareRestore(write: false)
    }

    nonisolated func restore() throws {
        _ = try prepareRestore(write: true)
    }

    nonisolated var isRestored: Bool { (try? prepareRestore(write: false)) == true }

    private nonisolated func prepareRestore(write shouldWrite: Bool) throws -> Bool {
        Self.mutationLock.lock()
        defer { Self.mutationLock.unlock() }
        guard let target = RemovalTarget(registryURL) else { throw RegistryError.changed }
        let directory = try openRegistryParent(for: target)
        defer { close(directory) }
        let snapshot = try Self.readSnapshot(target, in: directory)

        var document = try Document(snapshot.data)
        let entry = try Self.decodeEntry(entryData)
        let matches = matchingIndices(in: document.entries)
        if let index = matches.first {
            guard matches.count == 1, Self.equalPlistValues(entry, document.entries[index]) else {
                throw RegistryError.conflict
            }
            return true
        }
        guard faccessat(directory, ".", W_OK | X_OK, AT_EACCESS) == 0 else { throw Self.posixError() }
        if shouldWrite {
            document.entries.insert(entry, at: min(originalIndex, document.entries.count))
            _ = try replaceRegistry(target, snapshot: snapshot, data: document.encode(), in: directory)
        }
        return false
    }

    private nonisolated func matchingIndices(in entries: [Any]) -> [Int] {
        let filename = archiveFilename.lowercased()
        let identifier = bundleIdentifier.lowercased()
        return entries.indices.filter { index in
            guard let entry = entries[index] as? [String: Any] else { return false }
            return (entry[Self.archiveKey] as? String)?.lowercased() == filename ||
                (entry[Self.identifierKey] as? String)?.lowercased() == identifier
        }
    }

    private nonisolated static func decodeEntry(_ data: Data) throws -> [String: Any] {
        guard let entry = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw RegistryError.invalid
        }
        return entry
    }

    private nonisolated static func equalPlistValues(_ lhs: Any, _ rhs: Any) -> Bool {
        if let left = lhs as? [String: Any], let right = rhs as? [String: Any] {
            return left.count == right.count && left.allSatisfy { key, value in
                right[key].map { equalPlistValues(value, $0) } == true
            }
        }
        if let left = lhs as? [Any], let right = rhs as? [Any] {
            return left.count == right.count && zip(left, right).allSatisfy(equalPlistValues)
        }
        if let left = lhs as? NSNumber, let right = rhs as? NSNumber {
            let floatTypes = ["d", "f"]
            return CFGetTypeID(left) == CFGetTypeID(right) &&
                floatTypes.contains(String(cString: left.objCType)) == floatTypes.contains(String(cString: right.objCType)) &&
                left.isEqual(right)
        }
        return (lhs as? NSObject)?.isEqual(rhs) == true
    }

    private struct Document {
        var values: [String: Any]
        var entries: [Any]
        let format: PropertyListSerialization.PropertyListFormat

        nonisolated init(_ data: Data) throws {
            var format = PropertyListSerialization.PropertyListFormat.xml
            guard let values = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any],
                  let entries = values[LegacySafariRegistration.extensionsKey] as? [Any],
                  format == .xml || format == .binary else { throw RegistryError.invalid }
            self.values = values
            self.entries = entries
            self.format = format
        }

        nonisolated mutating func encode() throws -> Data {
            values[LegacySafariRegistration.extensionsKey] = entries
            return try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0)
        }
    }

    private nonisolated func openRegistryParent(for target: RemovalTarget) throws -> Int32 {
        guard target.url == registryURL, target.parentIdentity == registryParentIdentity else { throw RegistryError.changed }
        return try Self.openParent(of: target)
    }

    private nonisolated static func openParent(of target: RemovalTarget) throws -> Int32 {
        guard target.url.isFileURL, target.url.lastPathComponent == registryName,
              !target.identity.isDirectory, !target.identity.isSymbolicLink else { throw RegistryError.changed }
        return try RemovalEntry.openParent(of: target, unavailable: .parentUnavailable)
    }

    private nonisolated static func readSnapshot(_ target: RemovalTarget, in directory: Int32) throws -> (data: Data, stat: stat) {
        let name = target.url.lastPathComponent
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw RegistryError.changed }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        var after = stat()
        var path = stat()
        guard fstat(descriptor, &before) == 0, RemovalEntry.matches(before, target.identity), before.st_nlink == 1 else {
            throw RegistryError.changed
        }
        let data = try file.readToEnd() ?? Data()
        guard fstat(descriptor, &after) == 0, fstatat(directory, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              RemovalEntry.matches(path, target.identity), Self.sameVersion(before, after),
              Self.sameVersion(after, path), data.count == after.st_size, target.hasSameParent else {
            throw RegistryError.changed
        }
        return (data, after)
    }

    private nonisolated func replaceRegistry(_ target: RemovalTarget, snapshot: (data: Data, stat: stat),
                                             data: Data, in directory: Int32) throws -> RemovalTarget {
        let name = ".clero-safari-\(UUID().uuidString).plist"
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.posixError() }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var published = false
        defer {
            var opened = stat()
            var named = stat()
            if !published, fstat(descriptor, &opened) == 0,
               fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
               opened.st_dev == named.st_dev, opened.st_ino == named.st_ino {
                unlinkat(directory, name, 0)
            }
        }

        try file.write(contentsOf: data)
        guard fchmod(descriptor, snapshot.stat.st_mode & 0o777) == 0 else { throw Self.posixError() }
        try file.synchronize()

        let url = registryURL.deletingLastPathComponent().appendingPathComponent(name)
        var staged = stat()
        guard let identity = FileIdentity(url), !identity.isDirectory,
              fstat(descriptor, &staged) == 0, RemovalEntry.matches(staged, identity) else { throw RegistryError.changed }
        let current = try Self.readSnapshot(target, in: directory)
        var stagedPath = stat()
        guard current.data == snapshot.data, Self.sameVersion(snapshot.stat, current.stat),
              fstatat(directory, name, &stagedPath, AT_SYMLINK_NOFOLLOW) == 0,
              RemovalEntry.matches(stagedPath, identity), stagedPath.st_nlink == 1,
              Self.sameVersion(staged, stagedPath) else { throw RegistryError.changed }
        guard renameat(directory, name, directory, target.url.lastPathComponent) == 0 else { throw Self.posixError() }
        published = true
        return RemovalTarget(url: target.url, identity: identity, parentIdentity: registryParentIdentity)
    }

    private nonisolated static func sameVersion(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_nlink == rhs.st_nlink && lhs.st_size == rhs.st_size &&
            lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
            lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private nonisolated static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
