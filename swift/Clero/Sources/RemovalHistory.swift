import Darwin
import Foundation

struct FileIdentity: Codable, Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let isDirectory: Bool
    let symbolicLinkDestination: Data?

    var isSymbolicLink: Bool { symbolicLinkDestination != nil }

    static func hasDirectPath(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.path
        let resolved = url.resolvingSymlinksInPath().path
        // Foundation shortens realpath's Darwin cache and temporary paths to /var.
        return path == resolved || (path.hasPrefix("/private/var/folders/") && path == "/private" + resolved)
    }

    init?(_ url: URL) {
        guard Self.hasDirectPath(url),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular || type == .typeDirectory,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        self.device = device.uint64Value
        self.inode = inode.uint64Value
        isDirectory = type == .typeDirectory
        symbolicLinkDestination = nil
    }

    init?(symbolicLinkAt url: URL) {
        guard url.isFileURL else { return nil }
        var before = stat()
        var after = stat()
        guard lstat(url.path, &before) == 0, before.st_mode & S_IFMT == S_IFLNK,
              Self.hasDirectPath(url.deletingLastPathComponent()),
              let contents = Self.readSymbolicLink(at: url.path),
              lstat(url.path, &after) == 0, after.st_mode & S_IFMT == S_IFLNK,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino else { return nil }
        device = UInt64(truncatingIfNeeded: before.st_dev)
        inode = UInt64(truncatingIfNeeded: before.st_ino)
        isDirectory = false
        symbolicLinkDestination = contents
    }

    static func readSymbolicLink(at path: String, in directory: Int32 = AT_FDCWD) -> Data? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let count = buffer.withUnsafeMutableBytes { readlinkat(directory, path, $0.baseAddress, $0.count) }
        guard count > 0, count < buffer.count else { return nil }
        return Data(buffer.prefix(count))
    }
}

struct RemovalTarget: Codable, Hashable, Sendable {
    let url: URL
    let identity: FileIdentity
    let parentIdentity: FileIdentity

    init?(_ url: URL) {
        guard let identity = FileIdentity(url),
              let parent = FileIdentity(url.deletingLastPathComponent()), parent.isDirectory else {
            return nil
        }
        self.url = url
        self.identity = identity
        parentIdentity = parent
    }

    init(url: URL, identity: FileIdentity, parentIdentity: FileIdentity) {
        self.url = url
        self.identity = identity
        self.parentIdentity = parentIdentity
    }

    init?(symbolicLinkAt url: URL) {
        let parent = url.deletingLastPathComponent()
        guard let identity = FileIdentity(symbolicLinkAt: url),
              let parentIdentity = FileIdentity(parent), parentIdentity.isDirectory else { return nil }
        let location = parent.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent, isDirectory: false)
        guard FileIdentity(symbolicLinkAt: location) == identity,
              FileIdentity(location.deletingLastPathComponent()) == parentIdentity else { return nil }
        self.init(url: location, identity: identity, parentIdentity: parentIdentity)
    }

    var hasSameParent: Bool {
        FileIdentity(url.deletingLastPathComponent()) == parentIdentity
    }

    var isCurrent: Bool {
        guard hasSameParent else { return false }
        let observed = identity.isSymbolicLink ? FileIdentity(symbolicLinkAt: url) : FileIdentity(url)
        return observed == identity
    }

    func matches(_ information: stat, in parent: Int32) -> Bool {
        guard RemovalEntry.matches(information, identity) else { return false }
        guard let destination = identity.symbolicLinkDestination else { return true }
        return FileIdentity.readSymbolicLink(at: url.lastPathComponent, in: parent) == destination
    }

    func unlinkSymbolicLink() throws {
        guard identity.isSymbolicLink else { throw CocoaError(.fileWriteUnknown) }
        let parent = try RemovalEntry.openParent(of: self, unavailable: .parentUnavailable)
        defer { close(parent) }
        let name = url.lastPathComponent
        var information = stat()
        guard fstatat(parent, name, &information, AT_SYMLINK_NOFOLLOW) == 0, matches(information, in: parent) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if unlinkat(parent, name, 0) != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}

enum RestoreStatus: String, LocalizedError {
    case ready = "废纸篓中"
    case restored = "已恢复"
    case permanentlyRemoved = "已永久删除"
    case trashUnavailable = "已不在废纸篓中"
    case trashAccessDenied = "无权访问废纸篓"
    case finishCrossVolumeRestore = "跨卷恢复待完成"
    case finishSafariRegistrationRestore = "Safari 扩展注册待恢复"
    case safariArchiveChanged = "已恢复的 Safari 扩展文件已变化"
    case crossVolumeDestinationChanged = "跨卷恢复的目标文件已变化"
    case crossVolumeSourceChanged = "废纸篓中的文件在跨卷恢复期间已变化"
    case parentUnavailable = "原文件夹不可用"
    case destinationOccupied = "原位置已有项目"
    case dockRemoved = "Dock 图标已移除"
    case dockPresent = "图标已在 Dock 中"
    case dockUnavailable = "Dock 设置不可用"

    var errorDescription: String? { rawValue }
    var isRestorable: Bool {
        self == .ready || self == .dockRemoved || self == .finishCrossVolumeRestore || self == .finishSafariRegistrationRestore
    }
}

enum RemovalOperation: String, Codable {
    case reset
}

struct RemovalEntry: Codable, Identifiable {
    let id: UUID
    let session: UUID
    let date: Date
    let size: Int64
    let original: RemovalTarget?
    let trashed: RemovalTarget?
    var restored: Bool
    var permanent: Bool? = nil
    var operation: RemovalOperation? = nil
    var dockRemoval: DockRemoval? = nil
    var restoredTarget: RemovalTarget? = nil
    var crossVolumeRestore: CrossVolumeRestoration? = nil
    var legacySafariRegistration: LegacySafariRegistration? = nil

    var name: String {
        if let dockRemoval { return dockRemoval.item.name + " · Dock 图标" }
        return original?.url.lastPathComponent ?? "移除项目"
    }

    var displayPath: String {
        if let dockRemoval { return dockRemoval.item.url.path }
        return original?.url.deletingLastPathComponent().path ?? ""
    }

    var searchPath: String { dockRemoval?.item.url.path ?? original?.url.path ?? "" }

    func status(using dock: DockPreferences) -> RestoreStatus {
        if restored { return .restored }
        if let dockRemoval { return dock.restoreStatus(dockRemoval) }
        if permanent == true { return .permanentlyRemoved }
        guard safariRegistrationMatchesArchive else { return .safariArchiveChanged }
        if completedFileRestoration != nil {
            return legacySafariRegistration?.isRestored == false ? .finishSafariRegistrationRestore : .restored
        }
        if legacySafariRegistration != nil, restoredTarget != nil { return .safariArchiveChanged }
        if crossVolumeRestore?.publishedFile(for: original) != nil { return .finishCrossVolumeRestore }
        if crossVolumeRestore?.trashCleanupStarted == true { return .crossVolumeDestinationChanged }
        let held = crossVolumeRestore?.heldFile(for: trashed)
        guard trashed?.isCurrent == true || held?.isCurrent == true else { return .trashUnavailable }
        // stat succeeds without Full Disk Access, but opening the Trash folder to move the item back does not.
        if let source = held?.isCurrent == true ? held : trashed,
           !Self.canOpenDirectory(source.url.deletingLastPathComponent()) {
            return .trashAccessDenied
        }
        guard let original, original.hasSameParent else { return .parentUnavailable }
        var info = stat()
        let result = original.url.path.withCString { lstat($0, &info) }
        if result == 0 { return .destinationOccupied }
        return errno == ENOENT ? .ready : .parentUnavailable
    }

    var completedFileRestoration: RemovalTarget? {
        guard safariRegistrationMatchesArchive else { return nil }
        if legacySafariRegistration != nil, let restoredTarget {
            // A verified file checkpoint lets registration resume after the source volume is unmounted.
            if let crossVolumeRestore {
                return crossVolumeRestore.publishedFile(for: original) == restoredTarget ? restoredTarget : nil
            }
            guard original == restoredTarget, trashed?.identity == restoredTarget.identity,
                  restoredTarget.isCurrent else { return nil }
            return restoredTarget
        }
        if let crossVolumeRestore, let original, let trashed {
            return crossVolumeRestore.completedFile(original: original, trashed: trashed)
        }
        guard let original, let trashed, original.identity == trashed.identity,
              original.isCurrent, !trashed.isCurrent else { return nil }
        return original
    }

    private var safariRegistrationMatchesArchive: Bool {
        guard let registration = legacySafariRegistration else { return true }
        guard let url = original?.url, url.lastPathComponent == registration.archiveFilename else { return false }
        return url.path.hasPrefix(registration.registryURL.deletingLastPathComponent().path + "/")
    }

    fileprivate var verifiedRestoration: RemovalTarget? {
        guard let target = completedFileRestoration, legacySafariRegistration?.isRestored != false else { return nil }
        return target
    }

    var revealedRestoration: URL? {
        guard let target = restored ? (restoredTarget ?? original) : verifiedRestoration,
              target.isCurrent else { return nil }
        return target.url
    }

    @discardableResult
    fileprivate func restore(using dock: DockPreferences) throws -> RemovalTarget? {
        let state = status(using: dock)
        if let dockRemoval {
            guard state == .dockRemoved else { throw state }
            try dock.restore(dockRemoval)
            return nil
        }
        guard state == .ready, let original, let trashed else { throw state }
        let sourceParent = try Self.openParent(of: trashed, unavailable: .trashUnavailable)
        defer { close(sourceParent) }
        let targetParent = try Self.openParent(of: original, unavailable: .parentUnavailable)
        defer { close(targetParent) }

        let sourceName = trashed.url.lastPathComponent
        let targetName = original.url.lastPathComponent
        var information = stat()
        guard fstatat(sourceParent, sourceName, &information, AT_SYMLINK_NOFOLLOW) == 0,
              trashed.matches(information, in: sourceParent) else { throw RestoreStatus.trashUnavailable }

        if renameatx_np(sourceParent, sourceName, targetParent, targetName, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            if code == EEXIST || code == ENOTEMPTY { throw RestoreStatus.destinationOccupied }
            if code == EXDEV { throw CrossVolumeRestoration.CopyRequired.crossVolume }
            if [ENOTSUP, EINVAL].contains(code), trashed.identity.device == original.parentIdentity.device {
                let refreshed = status(using: dock)
                guard refreshed == .ready else { throw refreshed }
                try FileManager.default.moveItem(at: trashed.url, to: original.url)
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        }
        return RemovalTarget(url: original.url, identity: trashed.identity, parentIdentity: original.parentIdentity)
    }

    static func openParent(of target: RemovalTarget, unavailable: RestoreStatus) throws -> Int32 {
        let parent = target.url.deletingLastPathComponent()
        guard FileIdentity.hasDirectPath(parent) else { throw unavailable }
        let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if unavailable == .trashUnavailable, errno == EPERM || errno == EACCES { throw RestoreStatus.trashAccessDenied }
            throw unavailable
        }
        var information = stat()
        guard fstat(descriptor, &information) == 0, matches(information, target.parentIdentity) else {
            close(descriptor)
            throw unavailable
        }
        return descriptor
    }

    /// Whether this process may open the folder, which is what Full Disk Access gates for the Trash.
    static func canOpenDirectory(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return !(errno == EPERM || errno == EACCES) }
        close(descriptor)
        return true
    }

    static func matches(_ attributes: stat, _ identity: FileIdentity) -> Bool {
        let expectedType = identity.isSymbolicLink ? S_IFLNK : (identity.isDirectory ? S_IFDIR : S_IFREG)
        return attributes.st_mode & S_IFMT == expectedType &&
            UInt64(truncatingIfNeeded: attributes.st_dev) == identity.device &&
            UInt64(truncatingIfNeeded: attributes.st_ino) == identity.inode
    }
}

struct RestorationPlan {
    let ordered: [RemovalEntry]
    let dependencies: [UUID: UUID]

    init(entries: [RemovalEntry], using dock: DockPreferences) {
        let statuses = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.status(using: dock)) })
        self.init(entries: entries, statuses: statuses)
    }

    init(entries: [RemovalEntry], statuses: [UUID: RestoreStatus]) {
        var files: [RemovalEntry] = []
        var docks: [RemovalEntry] = []
        var firstAtPath: [String: RemovalEntry] = [:]
        var dependencies: [UUID: UUID] = [:]
        let sorted = entries.enumerated().sorted { left, right in
            let leftDepth = left.element.original?.url.pathComponents.count ?? 0
            let rightDepth = right.element.original?.url.pathComponents.count ?? 0
            return leftDepth == rightDepth ? left.offset < right.offset : leftDepth < rightDepth
        }
        for (_, entry) in sorted {
            if statuses[entry.id] == .dockRemoved {
                docks.append(entry)
                continue
            }
            guard let original = entry.original else { continue }
            if statuses[entry.id]?.isRestorable != true {
                guard statuses[entry.id] == .parentUnavailable,
                      let parent = Self.restoringParent(of: original, from: firstAtPath) else { continue }
                dependencies[entry.id] = parent.id
            }
            files.append(entry)
            if firstAtPath[original.url.path] == nil { firstAtPath[original.url.path] = entry }
        }
        ordered = files + docks
        self.dependencies = dependencies
    }

    private static func restoringParent(of target: RemovalTarget,
                                        from entries: [String: RemovalEntry]) -> RemovalEntry? {
        let parent = target.url.deletingLastPathComponent()
        guard isMissing(parent) else { return nil }
        var ancestor = parent
        while ancestor.path != "/" && !ancestor.path.isEmpty {
            if let entry = entries[ancestor.path], let directory = entry.original, directory.identity.isDirectory,
               let trash = entry.trashed, trash.identity == directory.identity, trash.isCurrent {
                let relative = parent.pathComponents.dropFirst(ancestor.pathComponents.count)
                let expectedParent = relative.reduce(trash.url) { $0.appendingPathComponent($1, isDirectory: true) }
                if FileIdentity(expectedParent) == target.parentIdentity,
                   isMissing(expectedParent.appendingPathComponent(target.url.lastPathComponent)) {
                    return entry
                }
            }
            ancestor.deleteLastPathComponent()
        }
        return nil
    }

    private static func isMissing(_ url: URL) -> Bool {
        var information = stat()
        let result = lstat(url.path, &information)
        return result == -1 && errno == ENOENT
    }
}

struct RemovalHistory {
    let path: URL

    static var standard: Self {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Self(path: home.appendingPathComponent("Library/Application Support/Clero/history.json"))
    }

    func load() throws -> [RemovalEntry] {
        let archived = try read()
        let observed = archived.map(Self.recognizeRestoration)
        guard zip(archived, observed).contains(where: { stored, recognized in
            recognized.restored && (stored.crossVolumeRestore != nil ||
                                    (!stored.restored && stored.legacySafariRegistration != nil))
        }) else { return observed }
        // The history can still display a verified result when another writer owns the lock.
        return (try? withArchiveLock {
            var entries = try read()
            var completed: [CrossVolumeRestoration] = []
            var changed = false
            for index in entries.indices {
                let receipt = entries[index].crossVolumeRestore
                guard receipt != nil || (!entries[index].restored && entries[index].legacySafariRegistration != nil)
                else { continue }
                let recognized = Self.recognizeRestoration(entries[index])
                guard recognized.restored else { continue }
                entries[index] = recognized
                entries[index].crossVolumeRestore = nil
                if let receipt { completed.append(receipt) }
                changed = true
            }
            if changed {
                try write(entries)
                for receipt in completed { receipt.removeEmptyStages() }
            }
            return entries.map(Self.recognizeRestoration)
        }) ?? observed
    }

    private static func recognizeRestoration(_ archived: RemovalEntry) -> RemovalEntry {
        guard !archived.restored, archived.permanent != true, archived.dockRemoval == nil,
              let target = archived.verifiedRestoration else { return archived }
        var entry = archived
        entry.restored = true
        entry.restoredTarget = target
        return entry
    }

    private func read() throws -> [RemovalEntry] {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return []
        }
        var seen = Set<UUID>()
        return try JSONDecoder().decode([RemovalEntry].self, from: data).filter {
            seen.insert($0.id).inserted
        }
    }

    @discardableResult
    func save(adding newEntries: [RemovalEntry] = [], restoring restoredEntries: [RemovalEntry] = [],
              dropping ids: Set<UUID> = []) throws -> [RemovalEntry] {
        try update { entries in
            entries.removeAll { ids.contains($0.id) }
            var indices = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($0.element.id, $0.offset) })
            for entry in newEntries where !ids.contains(entry.id) && indices[entry.id] == nil {
                indices[entry.id] = entries.count
                entries.append(entry)
            }
            for entry in restoredEntries {
                guard let index = indices[entry.id] else { continue }
                if entries[index].legacySafariRegistration != nil {
                    entries[index] = Self.recognizeRestoration(entries[index])
                    continue
                }
                entries[index].restored = true
                if entries[index].restoredTarget == nil { entries[index].restoredTarget = entry.restoredTarget }
                entries[index].crossVolumeRestore = nil
            }
        }
    }

    /// Checks what a save needs (the lock, a readable archive, a writable folder) without rewriting the file.
    func verifyWritable() throws -> [RemovalEntry] {
        try withArchiveLock {
            let entries = try read()
            guard access(path.deletingLastPathComponent().path, W_OK) == 0 else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path.path])
            }
            return entries
        }
    }

    /// Records whose cross-volume restore cannot be closed now, such as one whose Trash volume is not mounted,
    /// stay in the history and are counted in `kept`. Throws only when nothing could be cleared.
    func clear(day: DateInterval?) throws -> (entries: [RemovalEntry], kept: Int) {
        var kept = Set<UUID>()
        var failure: Error?
        let entries = try update { entries in
            func includes(_ entry: RemovalEntry) -> Bool {
                guard let day else { return true }
                return entry.date >= day.start && entry.date < day.end
            }
            for entry in entries where includes(entry) {
                do {
                    try entry.crossVolumeRestore?.prepareToClear(original: entry.original, trashed: entry.trashed)
                } catch {
                    kept.insert(entry.id)
                    if failure == nil { failure = error }
                }
            }
            let count = entries.count
            entries.removeAll { includes($0) && !kept.contains($0.id) }
            if entries.count == count, let failure { throw failure }
        }
        return (entries, kept.count)
    }

    func restore(_ entry: RemovalEntry, using dock: DockPreferences) throws -> RemovalTarget? {
        if entry.legacySafariRegistration == nil,
           entry.crossVolumeRestore == nil, entry.original?.parentIdentity.device == entry.trashed?.identity.device {
            if entry.status(using: dock) == .restored { return entry.restoredTarget ?? entry.completedFileRestoration }
            do { return try entry.restore(using: dock) }
            catch CrossVolumeRestoration.CopyRequired.crossVolume { }
        }

        return try withArchiveLock {
            var entries = try read()
            guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { throw CocoaError(.fileNoSuchFile) }
            let current = entries[index]
            if current.restored { return current.restoredTarget ?? current.completedFileRestoration }
            func restoreAcrossVolumes() throws -> RemovalTarget {
                try CrossVolumeRestoration.restore(current, using: dock) { receipt in
                    entries[index].crossVolumeRestore = receipt
                    try write(entries)
                }
            }
            guard let registration = current.legacySafariRegistration else { return try restoreAcrossVolumes() }
            guard current.dockRemoval == nil, current.original != nil, current.trashed != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let state = current.status(using: dock)
            guard state.isRestorable || state == .restored else { throw state }
            try registration.validateRestore()

            let target: RemovalTarget
            if let completed = current.completedFileRestoration {
                target = completed
            } else if current.crossVolumeRestore == nil,
                      current.original?.parentIdentity.device == current.trashed?.identity.device {
                do {
                    guard let moved = try current.restore(using: dock) else { throw CocoaError(.fileReadCorruptFile) }
                    target = moved
                } catch CrossVolumeRestoration.CopyRequired.crossVolume {
                    target = try restoreAcrossVolumes()
                }
            } else {
                target = try restoreAcrossVolumes()
            }

            guard entries[index].completedFileRestoration == target else { throw RestoreStatus.safariArchiveChanged }
            if entries[index].restoredTarget == nil {
                entries[index].restoredTarget = target
                try write(entries)
            }
            guard target.isCurrent else { throw RestoreStatus.safariArchiveChanged }
            try registration.restore()
            guard target.isCurrent else { throw RestoreStatus.safariArchiveChanged }
            guard registration.isRestored else { throw RestoreStatus.finishSafariRegistrationRestore }
            let receipt = entries[index].crossVolumeRestore
            entries[index].restored = true
            entries[index].crossVolumeRestore = nil
            try write(entries)
            receipt?.removeEmptyStages()
            return target
        }
    }

    /// Renames the history file so a new one can be started. The old records stay next to it.
    func setAside() throws {
        try withArchiveLock {
            let name = "history-unreadable-\(Int(Date().timeIntervalSince1970)).json"
            try FileManager.default.moveItem(at: path, to: path.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    private func update(_ change: (inout [RemovalEntry]) throws -> Void) throws -> [RemovalEntry] {
        try withArchiveLock {
            var entries = try read()
            try change(&entries)
            try write(entries)
            return entries
        }
    }

    private func withArchiveLock<T>(_ body: () throws -> T) throws -> T {
        let directory = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockPath = path.appendingPathExtension("lock")
        let descriptor = open(lockPath.path, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(descriptor) }
        var information = stat()
        guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileWriteNoPermission)
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) == -1 {
            let code = errno
            if code == EWOULDBLOCK { throw CocoaError(.fileLocking) }
            guard code == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }

        return try body()
    }

    private func write(_ entries: [RemovalEntry]) throws {
        let data = try JSONEncoder().encode(entries)
        try data.write(to: path, options: .atomic)
    }
}
