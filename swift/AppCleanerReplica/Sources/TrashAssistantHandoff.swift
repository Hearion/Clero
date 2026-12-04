import AppKit
import CryptoKit
import Darwin
import Foundation

enum TrashAssistantHandoff {
    private static let directoryName = "local.appcleaner.replica.trash-handoff"
    private static let lifetime: TimeInterval = 5 * 60
    private static let maximumPageTargets = 128
    private static let maximumPageBytes = 256 * 1024

    private struct TicketPage: Codable {
        let createdAt: Date
        let targets: [RemovalTarget]
        let originals: [String: URL]?
        let recipient: String?
    }

    private enum TicketState: String {
        case pending = ".json"
        case accepted = ".accepted"
    }

    private enum Queue: String {
        case deferred, reminders

        var suffix: String { "." + rawValue }
    }

    private enum HandoffError: LocalizedError {
        case invalidApplication, noCurrentTargets, ticketTooLarge, reviewUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidApplication: return "找不到可打开的应用整理。"
            case .noCurrentTargets: return "废纸篓中的应用已移动或不可访问。"
            case .ticketTooLarge: return "废纸篓交接数据过大。"
            case .reviewUnavailable: return "应用整理未接收检查请求，请重试。"
            }
        }
    }

    @MainActor
    static func open(_ inputs: [AppRemovalReview.Input], in parent: URL) async throws {
        guard isLocalFileURL(parent), parent.pathExtension.lowercased() == "app",
              FileIdentity(parent)?.isDirectory == true else { throw HandoffError.invalidApplication }

        let ticketURL = try writeTicket(inputs, for: parent, prefix: "", suffix: TicketState.pending.rawValue)
        defer {
            removeTicket(ticketURL, state: .pending)
            removeTicket(ticketURL, state: .accepted)
        }
        let deadline = ContinuousClock.now + .seconds(lifetime)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        let app = try await NSWorkspace.shared.open([ticketURL], withApplicationAt: parent, configuration: configuration)
        guard BackgroundAssistantService.matchesApplicationURL(app.bundleURL, expected: parent) else {
            throw HandoffError.invalidApplication
        }
        while true {
            if withTicketFile(ticketURL, state: .accepted, { _, _, _ in true }) == true { return }
            guard !app.isTerminated, ContinuousClock.now < deadline else { throw HandoffError.reviewUnavailable }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    static func isPending(_ url: URL) -> Bool {
        withTicketFile(url, state: .pending, requireFresh: true) { _, _, _ in true } == true
    }

    @MainActor
    static func consume(_ url: URL, for parent: URL = Bundle.main.bundleURL) -> [AppRemovalReview.Input]? {
        withTicketFile(url, state: .pending) { file, directory, id in
            guard let current = try? readInputs(from: file, for: parent), !current.isEmpty,
                  renameatx_np(directory, id + TicketState.pending.rawValue, directory,
                               id + TicketState.accepted.rawValue, UInt32(RENAME_EXCL)) == 0 else { return nil }
            return current
        }
    }

    @MainActor
    static func deferReview(_ inputs: [AppRemovalReview.Input], for parent: URL) throws {
        try queue(inputs, in: .deferred, for: parent)
    }

    @MainActor
    static func takeDeferredReviews(for parent: URL) -> [AppRemovalReview.Input] {
        takeQueue(.deferred, for: parent)
    }

    @MainActor
    static func forwardReminders(_ inputs: [AppRemovalReview.Input], to parent: URL) throws {
        try queue(inputs, in: .reminders, for: parent)
    }

    @MainActor
    static func takeForwardedReminders(for parent: URL) -> [AppRemovalReview.Input] {
        takeQueue(.reminders, for: parent)
    }

    @MainActor
    private static func queue(_ inputs: [AppRemovalReview.Input], in queue: Queue, for parent: URL) throws {
        guard !inputs.isEmpty else { return }
        _ = try writeTicket(inputs, for: parent, prefix: queuePrefix(queue, for: parent), suffix: queue.suffix)
    }

    @MainActor
    private static func takeQueue(_ queue: Queue, for parent: URL) -> [AppRemovalReview.Input] {
        let prefix = queuePrefix(queue, for: parent)
        return (try? withTicketDirectory { directory, folder in
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return names.filter { name in
                guard name.hasPrefix(prefix), name.hasSuffix(queue.suffix) else { return false }
                let id = String(name.dropFirst(prefix.count).dropLast(queue.suffix.count))
                return UUID(uuidString: id)?.uuidString == id
            }.sorted().flatMap { name in
                withStoredFile(directory, name: name) { file in
                    let inputs = (try? readInputs(from: file, for: parent)) ?? []
                    return unlinkat(directory, name, 0) == 0 ? inputs : nil
                } ?? []
            }
        }) ?? []
    }

    private static func queuePrefix(_ queue: Queue, for parent: URL) -> String {
        let digest = SHA256.hash(data: Data(applicationPath(parent).utf8))
        return queue.rawValue + "-" + digest.map { String(format: "%02x", $0) }.joined() + "-"
    }

    @MainActor
    private static func readInputs(from file: FileHandle, for parent: URL) throws -> [AppRemovalReview.Input] {
        let decoder = JSONDecoder()
        let now = Date()
        let recipient = applicationPath(parent)
        var buffer = Data()
        var identities = Set<FileIdentity>()
        var inputs: [AppRemovalReview.Input] = []

        func readPage(_ data: Data) throws {
            guard data.count <= maximumPageBytes else { throw CocoaError(.fileReadCorruptFile) }
            let page = try decoder.decode(TicketPage.self, from: data)
            let age = now.timeIntervalSince(page.createdAt)
            // A ticket from an older assistant may have no recipient field.
            guard age >= 0, age <= lifetime, page.targets.count <= maximumPageTargets,
                  page.recipient == nil || page.recipient == recipient else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for target in page.targets where !identities.contains(target.identity) && isCurrentTrashApp(target) {
                let original = page.originals?[target.url.path]
                guard original.map(isOriginalApplication) != false else { continue }
                identities.insert(target.identity)
                inputs.append(.init(target: target, original: original))
            }
        }

        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0a) {
                try readPage(buffer[..<newline])
                buffer.removeSubrange(...newline)
            }
            guard buffer.count <= maximumPageBytes else { throw CocoaError(.fileReadCorruptFile) }
        }
        // Earlier versions wrote one JSON object with no trailing newline.
        if !buffer.isEmpty { try readPage(buffer) }
        return inputs
    }

    @MainActor
    private static func writeTicket(_ inputs: [AppRemovalReview.Input], for parent: URL,
                                    prefix: String, suffix: String) throws -> URL {
        let current = inputs.filter { isCurrentTrashApp($0.target) && $0.original.map(isOriginalApplication) != false }
        guard !current.isEmpty else { throw HandoffError.noCurrentTargets }

        return try withTicketDirectory(create: true) { directory, url in
            let id = prefix + UUID().uuidString
            let staging = id + ".partial"
            let name = id + suffix
            let descriptor = openat(directory, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw posixError() }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do {
                let createdAt = Date()
                let encoder = JSONEncoder()
                let recipient = applicationPath(parent)
                for start in stride(from: 0, to: current.count, by: maximumPageTargets) {
                    let end = start + min(maximumPageTargets, current.count - start)
                    try writePage(current[start..<end], createdAt: createdAt, recipient: recipient, encoder: encoder, to: file)
                }
                try file.close()
                guard renameatx_np(directory, staging, directory, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw posixError()
                }
            } catch {
                _ = unlinkat(directory, staging, 0)
                throw error
            }
            return url.appendingPathComponent(name, isDirectory: false)
        }
    }

    private static func writePage(_ inputs: ArraySlice<AppRemovalReview.Input>, createdAt: Date,
                                  recipient: String, encoder: JSONEncoder, to file: FileHandle) throws {
        var originals: [String: URL] = [:]
        for input in inputs {
            if let original = input.original { originals[input.target.url.path] = original }
        }
        var data = try encoder.encode(TicketPage(createdAt: createdAt, targets: inputs.map(\.target),
                                                 originals: originals.isEmpty ? nil : originals, recipient: recipient))
        if data.count <= maximumPageBytes {
            data.append(0x0a)
            try file.write(contentsOf: data)
            return
        }
        guard inputs.count > 1 else { throw HandoffError.ticketTooLarge }
        let midpoint = inputs.startIndex + inputs.count / 2
        try writePage(inputs[..<midpoint], createdAt: createdAt, recipient: recipient, encoder: encoder, to: file)
        try writePage(inputs[midpoint...], createdAt: createdAt, recipient: recipient, encoder: encoder, to: file)
    }

    @MainActor
    private static func isCurrentTrashApp(_ target: RemovalTarget) -> Bool {
        let url = target.url
        let parent = url.deletingLastPathComponent()
        // The watcher reports only immediate children of each Trash directory.
        return isLocalFileURL(url) && url.pathExtension.lowercased() == "app" && target.identity.isDirectory &&
            TrashFolderWatcher.contains(url) && TrashFolderWatcher.contains(parent) &&
            !TrashFolderWatcher.contains(parent.deletingLastPathComponent()) && target.isCurrent
    }

    @MainActor
    private static func isOriginalApplication(_ url: URL) -> Bool {
        isLocalFileURL(url) && url.pathExtension.lowercased() == "app" && !TrashFolderWatcher.contains(url)
    }

    private static func removeTicket(_ url: URL, state: TicketState) {
        _ = withTicketFile(url, state: state) { _, directory, id in
            unlinkat(directory, id + state.rawValue, 0)
        }
    }

    private static func withTicketFile<T>(_ url: URL, state: TicketState, requireFresh: Bool = false,
                                         _ body: (FileHandle, Int32, String) -> T?) -> T? {
        guard isLocalFileURL(url), url.pathExtension == "json",
              let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
              url.lastPathComponent == id.uuidString + TicketState.pending.rawValue else { return nil }

        return try? withTicketDirectory { directory, folder -> T? in
            let expectedPath = folder.appendingPathComponent(url.lastPathComponent, isDirectory: false).path
            guard temporaryPath(url.path) == temporaryPath(expectedPath) else { return nil }

            let name = id.uuidString + state.rawValue
            return withStoredFile(directory, name: name, requireFresh: requireFresh) { file in
                body(file, directory, id.uuidString)
            }
        }
    }

    private static func withStoredFile<T>(_ directory: Int32, name: String, requireFresh: Bool = false,
                                          _ body: (FileHandle) -> T?) -> T? {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0,
              opened.st_mode & S_IFMT == S_IFREG, opened.st_mode & 0o777 == 0o600,
              opened.st_uid == getuid(), opened.st_nlink == 1 else { return nil }
        if requireFresh {
            let modified = TimeInterval(opened.st_mtimespec.tv_sec) + TimeInterval(opened.st_mtimespec.tv_nsec) / 1_000_000_000
            let age = Date().timeIntervalSince1970 - modified
            guard age >= 0, age <= lifetime else { return nil }
        }
        // Serialize acceptance and cleanup on the ticket, including concurrent process launches.
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return nil }
        var named = stat()
        guard fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
              named.st_nlink == 1 else { return nil }
        return body(file)
    }

    private static func withTicketDirectory<T>(create: Bool = false, _ body: (Int32, URL) throws -> T) throws -> T {
        // The Darwin per-user directory is the same in both processes even when TMPDIR differs.
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard length > 0 else { throw CocoaError(.fileNoSuchFile) }
        var path = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &path, length) == length else { throw CocoaError(.fileNoSuchFile) }
        let base = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
            .resolvingSymlinksInPath()
        let root = Darwin.open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw posixError() }
        defer { close(root) }

        var info = stat()
        guard fstat(root, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            throw CocoaError(.fileReadNoPermission)
        }
        if create, mkdirat(root, directoryName, 0o700) != 0, errno != EEXIST { throw posixError() }

        let directory = openat(root, directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw posixError() }
        defer { close(directory) }
        guard fstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try body(directory, base.appendingPathComponent(directoryName, isDirectory: true))
    }

    private static func isLocalFileURL(_ url: URL) -> Bool {
        url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost") &&
            url.user == nil && url.password == nil && url.port == nil && url.query == nil && url.fragment == nil &&
            url.path.hasPrefix("/") && !url.path.utf8.contains(0)
    }

    private static func temporaryPath(_ path: String) -> String {
        // macOS can deliver the same per-user temporary location with the /private prefix.
        path.hasPrefix("/private/var/folders/") ? String(path.dropFirst("/private".count)) : path
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    private static func applicationPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
