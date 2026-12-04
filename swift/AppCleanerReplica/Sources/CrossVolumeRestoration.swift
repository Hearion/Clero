import CryptoKit
import Darwin
import Foundation

struct CrossVolumeRestoration: Codable, Sendable {
    enum CopyRequired: Error { case crossVolume }

    private static let stagePrefix = ".app-cleaner-restore-"
    private static let payloadName = "item"

    private var destinationStage: RemovalTarget? = nil
    private var trashStage: RemovalTarget? = nil
    private var copiedIdentity: FileIdentity? = nil
    private var sourceFingerprint: Data? = nil
    private var copiedContents: Data? = nil
    private(set) var trashCleanupStarted: Bool? = nil

    func publishedFile(for original: RemovalTarget?) -> RemovalTarget? {
        guard let original, let copiedIdentity else { return nil }
        let target = RemovalTarget(url: original.url, identity: copiedIdentity, parentIdentity: original.parentIdentity)
        return target.isCurrent ? target : nil
    }

    func heldFile(for trashed: RemovalTarget?) -> RemovalTarget? {
        guard let trashed, let trashStage, Self.stage(trashStage, belongsTo: trashed) else { return nil }
        return Self.payload(in: trashStage, identity: trashed.identity)
    }

    func stagedFile(for original: RemovalTarget?) -> RemovalTarget? {
        guard let original, let destinationStage, Self.stage(destinationStage, belongsTo: original),
              let copiedIdentity else { return nil }
        return Self.payload(in: destinationStage, identity: copiedIdentity)
    }

    func completedFile(original: RemovalTarget, trashed: RemovalTarget) -> RemovalTarget? {
        guard let published = publishedFile(for: original),
              (try? Self.matchesRecordedFile(trashed)) == false,
              (try? hasHeldFile(for: trashed)) == false else { return nil }
        return published
    }

    func prepareToClear(original: RemovalTarget?, trashed: RemovalTarget?) throws {
        guard let original, let trashed else { throw CocoaError(.fileReadCorruptFile) }
        try validate(original: original, trashed: trashed)
        guard try !hasHeldFile(for: trashed) else { throw RestoreStatus.finishCrossVolumeRestore }
        if let destinationStage, destinationStage.isCurrent {
            let stagedPath = Self.payload(in: destinationStage, identity: trashed.identity).url
            if try Self.lookupPath(stagedPath) {
                guard trashed.isCurrent || publishedFile(for: original) != nil else {
                    throw RestoreStatus.finishCrossVolumeRestore
                }
                try FileManager.default.removeItem(at: stagedPath)
            }
        }
        removeEmptyStages()
    }

    func removeEmptyStages() {
        Self.removeEmptyStage(destinationStage)
        Self.removeEmptyStage(trashStage)
    }

    static func restore(_ entry: RemovalEntry, using dock: DockPreferences,
                        checkpoint: (Self) throws -> Void) throws -> RemovalTarget {
        let state = entry.status(using: dock)
        guard let original = entry.original, let trashed = entry.trashed,
              state == .ready || state == .finishCrossVolumeRestore || state == .restored else { throw state }
        var receipt = entry.crossVolumeRestore ?? Self()
        try receipt.validate(original: original, trashed: trashed)
        let published: RemovalTarget
        if let current = receipt.publishedFile(for: original) {
            if trashed.isCurrent { try receipt.requirePublishedContents(current) }
            published = current
        } else {
            let source = receipt.heldFile(for: trashed).flatMap { $0.isCurrent ? $0 : nil } ?? trashed
            published = try receipt.copy(source, to: original, checkpoint: checkpoint)
        }
        Self.removeEmptyStage(receipt.destinationStage)
        try receipt.removeTrashFile(trashed, afterPublishing: published, checkpoint: checkpoint)
        Self.removeEmptyStage(receipt.trashStage)
        return published
    }

    private mutating func copy(_ source: RemovalTarget, to original: RemovalTarget,
                               checkpoint: (Self) throws -> Void) throws -> RemovalTarget {
        let targetParent = try RemovalEntry.openParent(of: original, unavailable: .parentUnavailable)
        defer { close(targetParent) }
        try Self.requireVacant(in: targetParent, name: original.url.lastPathComponent)
        let revision = try Self.fingerprint(source)
        let stage: RemovalTarget
        if let existing = destinationStage, existing.isCurrent {
            stage = existing
        } else {
            stage = try Self.makeStage(beside: original, unavailable: .parentUnavailable)
            destinationStage = stage
            copiedIdentity = nil
            sourceFingerprint = nil
            copiedContents = nil
            do { try checkpoint(self) }
            catch {
                Self.removeEmptyStage(stage)
                throw error
            }
        }

        // A retry can discard a partial copy inside its recorded private directory.
        let stagedPath = Self.payload(in: stage, identity: source.identity).url
        guard stage.isCurrent else { throw RestoreStatus.parentUnavailable }
        if try Self.lookupPath(stagedPath) { try FileManager.default.removeItem(at: stagedPath) }
        try FileManager.default.copyItem(at: source.url, to: stagedPath)
        guard try revision == Self.fingerprint(source) else { throw RestoreStatus.crossVolumeSourceChanged }
        let copy = source.identity.isSymbolicLink ? RemovalTarget(symbolicLinkAt: stagedPath) : RemovalTarget(stagedPath)
        guard let staged = copy, staged.parentIdentity == stage.identity,
              staged.identity.isDirectory == source.identity.isDirectory,
              staged.identity.symbolicLinkDestination == source.identity.symbolicLinkDestination else {
            throw RestoreStatus.trashUnavailable
        }
        copiedIdentity = staged.identity
        sourceFingerprint = revision
        copiedContents = try Self.fingerprint(staged, contentsOnly: true)
        try checkpoint(self)

        let stageParent = try RemovalEntry.openParent(of: staged, unavailable: .parentUnavailable)
        defer { close(stageParent) }
        try Self.requireRecordedFile(staged, in: stageParent)
        guard original.hasSameParent else { throw RestoreStatus.parentUnavailable }
        try Self.moveExclusively(from: stageParent, staged.url.lastPathComponent,
                                 to: targetParent, original.url.lastPathComponent)
        return RemovalTarget(url: original.url, identity: staged.identity, parentIdentity: original.parentIdentity)
    }

    private mutating func removeTrashFile(_ trashed: RemovalTarget, afterPublishing published: RemovalTarget,
                                          checkpoint: (Self) throws -> Void) throws {
        guard published.isCurrent else { throw RestoreStatus.destinationOccupied }
        let sourceParent = try RemovalEntry.openParent(of: trashed, unavailable: .trashUnavailable)
        defer { close(sourceParent) }
        var verifiedDuringMove = false

        if try Self.matchesRecordedFile(trashed, in: sourceParent) {
            let stage: RemovalTarget
            if let existing = trashStage, existing.isCurrent {
                stage = existing
            } else {
                stage = try Self.makeStage(beside: trashed, unavailable: .trashUnavailable)
                trashStage = stage
                do { try checkpoint(self) }
                catch {
                    Self.removeEmptyStage(stage)
                    throw error
                }
            }

            // Isolate the verified item before deleting it. The old Trash name can then be reused independently.
            let held = Self.payload(in: stage, identity: trashed.identity)
            let holdingParent = try RemovalEntry.openParent(of: held, unavailable: .trashUnavailable)
            defer { close(holdingParent) }
            try Self.requireRecordedFile(trashed, in: sourceParent)
            try requireCopiedVersion(trashed)
            guard published.isCurrent else { throw RestoreStatus.destinationOccupied }
            try Self.moveExclusively(from: sourceParent, trashed.url.lastPathComponent,
                                     to: holdingParent, held.url.lastPathComponent)
            if try !Self.matchesRecordedFile(held, in: holdingParent) {
                try Self.moveExclusively(from: holdingParent, held.url.lastPathComponent,
                                         to: sourceParent, trashed.url.lastPathComponent)
                throw RestoreStatus.trashUnavailable
            }
            verifiedDuringMove = true
        }

        if let held = heldFile(for: trashed), try hasHeldFile(for: trashed) {
            guard published.isCurrent, held.isCurrent else { throw RestoreStatus.destinationOccupied }
            if trashCleanupStarted != true {
                if !verifiedDuringMove { try requireCopiedVersion(held) }
                trashCleanupStarted = true
                try checkpoint(self)
            }
            try requirePublishedContents(published)
            guard published.isCurrent, held.isCurrent else { throw RestoreStatus.destinationOccupied }
            try FileManager.default.removeItem(at: held.url)
        }
    }

    private func requirePublishedContents(_ published: RemovalTarget) throws {
        guard let copiedContents,
              (try? Self.fingerprint(published, contentsOnly: true)) == copiedContents else {
            throw RestoreStatus.crossVolumeDestinationChanged
        }
    }

    private func requireCopiedVersion(_ source: RemovalTarget) throws {
        guard try Self.fingerprint(source) == sourceFingerprint,
              try Self.fingerprint(source, contentsOnly: true) == copiedContents,
              try Self.fingerprint(source) == sourceFingerprint else { throw RestoreStatus.crossVolumeSourceChanged }
    }

    private func hasHeldFile(for trashed: RemovalTarget) throws -> Bool {
        guard let trashStage else { return false }
        guard let held = heldFile(for: trashed) else { throw CocoaError(.fileReadCorruptFile) }
        guard try Self.matchesRecordedFile(trashStage) else { return false }
        return try Self.matchesRecordedFile(held)
    }

    private func validate(original: RemovalTarget, trashed: RemovalTarget) throws {
        if let destinationStage, !Self.stage(destinationStage, belongsTo: original) { throw CocoaError(.fileReadCorruptFile) }
        if let trashStage, !Self.stage(trashStage, belongsTo: trashed) { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func stage(_ stage: RemovalTarget, belongsTo target: RemovalTarget) -> Bool {
        stage.identity.isDirectory && stage.parentIdentity == target.parentIdentity &&
            stage.url.deletingLastPathComponent().path == target.url.deletingLastPathComponent().path &&
            stage.url.lastPathComponent.hasPrefix(stagePrefix)
    }

    private static func makeStage(beside target: RemovalTarget, unavailable: RestoreStatus) throws -> RemovalTarget {
        let parent = try RemovalEntry.openParent(of: target, unavailable: unavailable)
        defer { close(parent) }
        let name = stagePrefix + UUID().uuidString
        guard mkdirat(parent, name, 0o700) == 0 else { throw posixError() }
        let path = target.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        guard let stage = RemovalTarget(path), stage.parentIdentity == target.parentIdentity else {
            _ = unlinkat(parent, name, AT_REMOVEDIR)
            throw unavailable
        }
        return stage
    }

    private static func payload(in stage: RemovalTarget, identity: FileIdentity) -> RemovalTarget {
        RemovalTarget(url: stage.url.appendingPathComponent(payloadName, isDirectory: identity.isDirectory),
                      identity: identity, parentIdentity: stage.identity)
    }

    private static func removeEmptyStage(_ stage: RemovalTarget?) {
        guard let stage, let parent = try? RemovalEntry.openParent(of: stage, unavailable: .parentUnavailable) else { return }
        defer { close(parent) }
        guard (try? matchesRecordedFile(stage, in: parent)) == true else { return }
        _ = unlinkat(parent, stage.url.lastPathComponent, AT_REMOVEDIR)
    }

    private static func matchesRecordedFile(_ target: RemovalTarget) throws -> Bool {
        let parent = try RemovalEntry.openParent(of: target, unavailable: .trashUnavailable)
        defer { close(parent) }
        return try matchesRecordedFile(target, in: parent)
    }

    private static func matchesRecordedFile(_ target: RemovalTarget, in parent: Int32) throws -> Bool {
        var attributes = stat()
        if fstatat(parent, target.url.lastPathComponent, &attributes, AT_SYMLINK_NOFOLLOW) == 0 {
            return target.matches(attributes, in: parent)
        }
        if errno == ENOENT { return false }
        throw posixError()
    }

    private static func requireRecordedFile(_ target: RemovalTarget, in parent: Int32) throws {
        guard try matchesRecordedFile(target, in: parent) else { throw RestoreStatus.trashUnavailable }
    }

    private static func readRecordedFile(_ target: RemovalTarget) throws -> stat {
        let parent = try RemovalEntry.openParent(of: target, unavailable: .trashUnavailable)
        defer { close(parent) }
        var attributes = stat()
        guard fstatat(parent, target.url.lastPathComponent, &attributes, AT_SYMLINK_NOFOLLOW) == 0,
              target.matches(attributes, in: parent) else { throw RestoreStatus.trashUnavailable }
        return attributes
    }

    private static func fingerprint(_ target: RemovalTarget, contentsOnly: Bool = false) throws -> Data {
        var hash = SHA256()
        func add(_ item: stat, path: String, root: Bool = false) throws {
            let name = contentsOnly ? path.precomposedStringWithCanonicalMapping : path
            hash.update(data: Data(name.utf8))
            hash.update(data: Data([0]))
            if contentsOnly {
                let type = item.st_mode & S_IFMT
                let url = root ? target.url : target.url.appendingPathComponent(path)
                let size = type == S_IFREG ? UInt64(truncatingIfNeeded: item.st_size) : 0
                [UInt64(type).littleEndian, size.littleEndian].withUnsafeBytes {
                    hash.update(bufferPointer: $0)
                }
                if type == S_IFREG {
                    try hashFile(at: url, expected: item, hash: &hash)
                } else if type == S_IFLNK {
                    guard let link = FileIdentity.readSymbolicLink(at: url.path) else { throw RestoreStatus.trashUnavailable }
                    hash.update(data: link)
                    hash.update(data: Data([0]))
                }
                return
            }
            // Moving the root into the private Trash directory can change its ctime.
            let values: [UInt64] = [
                UInt64(item.st_ino), UInt64(item.st_mode), UInt64(item.st_uid), UInt64(item.st_gid),
                UInt64(item.st_flags), UInt64(truncatingIfNeeded: item.st_size),
                UInt64(truncatingIfNeeded: item.st_mtimespec.tv_sec), UInt64(truncatingIfNeeded: item.st_mtimespec.tv_nsec),
                root ? 0 : UInt64(truncatingIfNeeded: item.st_ctimespec.tv_sec),
                root ? 0 : UInt64(truncatingIfNeeded: item.st_ctimespec.tv_nsec)
            ]
            let bytes = values.map(\.littleEndian)
            bytes.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }

        try add(readRecordedFile(target), path: "", root: true)
        if target.identity.isDirectory {
            var enumerationError: Error?
            guard let entries = FileManager.default.enumerator(at: target.url, includingPropertiesForKeys: [],
                                                               errorHandler: { _, error in
                enumerationError = error
                return false
            }) else { throw RestoreStatus.trashUnavailable }
            let prefix = target.url.path + "/"
            let standardizedPrefix = Self.tempPath(prefix)
            var paths: [String] = []
            for case let url as URL in entries {
                let path = Self.tempPath(url.path)
                guard path.hasPrefix(standardizedPrefix) else { throw RestoreStatus.trashUnavailable }
                paths.append(String(path.dropFirst(standardizedPrefix.count)))
            }
            if let enumerationError { throw enumerationError }
            for path in paths.sorted() {
                var attributes = stat()
                guard lstat(prefix + path, &attributes) == 0 else { throw posixError() }
                try add(attributes, path: path)
            }
        }
        _ = try readRecordedFile(target)
        return Data(hash.finalize())
    }

    private static func tempPath(_ path: String) -> String {
        path.hasPrefix("/private/var/folders/") ? String(path.dropFirst("/private".count)) : path
    }

    private static func hashFile(at url: URL, expected: stat, hash: inout SHA256) throws {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError() }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_dev == expected.st_dev, attributes.st_ino == expected.st_ino,
              attributes.st_size == expected.st_size else { throw RestoreStatus.crossVolumeSourceChanged }
        var bytesRead: Int64 = 0
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            bytesRead += Int64(data.count)
            guard bytesRead <= expected.st_size else { throw RestoreStatus.crossVolumeSourceChanged }
            hash.update(data: data)
        }
        guard bytesRead == expected.st_size else { throw RestoreStatus.crossVolumeSourceChanged }
    }

    private static func lookupPath(_ url: URL) throws -> Bool {
        var attributes = stat()
        if lstat(url.path, &attributes) == 0 { return true }
        if errno == ENOENT { return false }
        throw posixError()
    }

    private static func requireVacant(in parent: Int32, name: String) throws {
        var attributes = stat()
        if fstatat(parent, name, &attributes, AT_SYMLINK_NOFOLLOW) == 0 { throw RestoreStatus.destinationOccupied }
        if errno != ENOENT { throw posixError() }
    }

    private static func moveExclusively(from sourceParent: Int32, _ source: String,
                                        to targetParent: Int32, _ target: String) throws {
        if renameatx_np(sourceParent, source, targetParent, target, UInt32(RENAME_EXCL)) == 0 { return }
        if errno == EEXIST || errno == ENOTEMPTY { throw RestoreStatus.destinationOccupied }
        throw posixError()
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
