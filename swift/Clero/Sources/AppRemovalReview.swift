import AppKit
import Combine
import Darwin

struct AppRemovalReview {
    enum Origin { case drop, trash, reset }

    static let resetKinds: Set<String> = [
        "偏好设置", "缓存", "系统缓存", "日志", "Cookie", "最近使用的文稿", "网页存储", "窗口状态",
    ]

    struct Input {
        let target: RemovalTarget
        let original: URL?
    }

    struct Item: Identifiable {
        enum Target: Equatable {
            case file(RemovalTarget)
            case dock(DockItem)

            static func == (lhs: Self, rhs: Self) -> Bool {
                switch (lhs, rhs) {
                case (.file(let first), .file(let second)): return first == second
                case (.dock(let first), .dock(let second)): return first.id == second.id
                default: return false
                }
            }

            var url: URL {
                switch self {
                case .file(let file): return file.url
                case .dock(let item): return item.url
                }
            }
        }

        let target: Target
        let name: String
        let kind: String
        let size: Int64
        let itemCount: Int
        var ownedLock: ProcessOwnedLock? = nil
        var helperIdentifiers: Set<String> = []
        var finderAlias: FinderAlias? = nil

        var id: String {
            switch target {
            case .file(let file): return file.url.path
            case .dock(let item): return item.id
            }
        }
    }

    struct Group: Identifiable {
        let app: AppRecord
        let input: Input
        let items: [Item]

        var id: String { app.id }
    }

    let origin: Origin
    let groups: [Group]

    var visibleGroups: [Group] {
        var seen = Set<String>()
        return groups.map { group in
            Group(app: group.app, input: group.input, items: group.items.filter { seen.insert($0.id).inserted })
        }
    }

    func uniqueSelectedItems(in selection: Set<String>) -> [Item] {
        var seen = Set<String>()
        return groups.flatMap(\.items).filter { selection.contains($0.id) && seen.insert($0.id).inserted }
    }
}

@MainActor
final class AppReviewPresentation: ObservableObject {
    enum Phase: Equatable { case idle, targeting, preparing }

    @Published private(set) var phase: Phase = .idle

    func setTargeted(_ targeted: Bool) {
        guard phase != .preparing else { return }
        setPhase(targeted ? .targeting : .idle)
    }

    func setPhase(_ next: Phase) {
        if phase != next { phase = next }
    }
}

struct TrashReviewOffer: Identifiable {
    let input: AppRemovalReview.Input
    let name: String
    let bytes: Int64
    let itemCount: Int

    var id: FileIdentity { input.target.identity }
}

@MainActor
final class TrashFolderWatcher {
    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)

    struct AccessReport {
        enum Home {
            case readable, missing, unavailable
        }

        let home: Home
        let unavailableExternalVolumes: Int
    }

    private struct Location: Hashable {
        let folder: URL
        var volume: FileIdentity? = nil
    }

    private var timer: Timer?
    private var seen: [Location: Set<RemovalTarget>] = [:]
    /// The folder as it was when it was last listed. An unchanged folder is not listed again: the watcher runs
    /// every two seconds all day, and listing meant a stat of every app in the Trash each time.
    private var stamps: [Location: FolderStamp] = [:]
    private var unavailable = false

    private struct FolderStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let modified: timespec
        let listedAt: Date

        static func == (a: Self, b: Self) -> Bool {
            a.device == b.device && a.inode == b.inode
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }

        static func current(of folder: URL) -> Self? {
            var info = stat()
            guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
            return Self(device: info.st_dev, inode: info.st_ino, modified: info.st_mtimespec, listedAt: Date())
        }

        /// Whether the earlier listing still holds: same folder, same modification time, and the listing was
        /// taken well after that time, since some volumes keep it in whole seconds only.
        func stillDescribes(_ now: Self) -> Bool {
            self == now && listedAt.timeIntervalSince1970 - Double(modified.tv_sec) > 2
        }
    }

    nonisolated static func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path == folder.path || path.hasPrefix(folder.path + "/") { return true }
        guard url.pathComponents.contains(".Trashes"),
              let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume else { return false }
        let trash = externalTrash(on: volume).path
        return path == trash || path.hasPrefix(trash + "/")
    }

    nonisolated static func checkAccess() -> AccessReport {
        let home: AccessReport.Home
        switch Result(catching: { try readDirectory(folder) }) {
        case .success(.some): home = .readable
        case .success(.none): home = .missing
        case .failure: home = .unavailable
        }
        let unavailableExternalVolumes = externalLocations().filter { location in
            do {
                _ = try readDirectory(location.folder)
                return false
            } catch {
                return true
            }
        }.count
        return AccessReport(home: home, unavailableExternalVolumes: unavailableExternalVolumes)
    }

    func canInspect(_ target: RemovalTarget) -> Bool {
        seen.values.contains { $0.contains(target) }
    }

    func collectNewItems(onAvailabilityChange: (Bool) -> Void = { _ in }) -> [RemovalTarget] {
        var added: [RemovalTarget] = []
        poll(onChange: { added = $0 }, onAvailabilityChange: onAvailabilityChange)
        return added
    }

    func start(onChange: @escaping ([RemovalTarget]) -> Void, onAvailabilityChange: @escaping (Bool) -> Void,
               afterPoll: @escaping () -> Void = {}) {
        stop()
        poll(onChange: onChange, onAvailabilityChange: onAvailabilityChange)
        // External volumes can be ejected while monitoring. Polling keeps no open directory handles.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll(onChange: onChange, onAvailabilityChange: onAvailabilityChange)
                afterPoll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        seen.removeAll()
        stamps.removeAll()
        unavailable = false
    }

    private nonisolated static func externalTrash(on volume: URL) -> URL {
        volume.appendingPathComponent(".Trashes", isDirectory: true).appendingPathComponent(String(getuid()), isDirectory: true)
    }

    private nonisolated static func externalLocations() -> [Location] {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { candidate -> Location? in
            guard let values = try? candidate.resourceValues(forKeys: keys), values.volumeIsLocal == true,
                  values.volumeIsReadOnly == false, values.volumeIsRootFileSystem == false else { return nil }
            let volume = candidate.resolvingSymlinksInPath()
            guard let identity = FileIdentity(volume) else { return nil }
            return Location(folder: Self.externalTrash(on: volume), volume: identity)
        }
    }

    private func poll(onChange: ([RemovalTarget]) -> Void, onAvailabilityChange: (Bool) -> Void) {
        var current: [Location: Set<RemovalTarget>] = [:]
        var added: [RemovalTarget] = []
        var readError = false
        for location in [Location(folder: Self.folder)] + Self.externalLocations() {
            let contents: Set<RemovalTarget>
            let stamp = FolderStamp.current(of: location.folder)
            if let stamp, let previous = seen[location], stamps[location]?.stillDescribes(stamp) == true {
                current[location] = previous
                continue
            }
            do {
                contents = try read(location.folder)
                stamps[location] = stamp
            } catch {
                stamps[location] = nil
                // Keep the last listing: a location that briefly cannot be read is not a new baseline.
                readError = true
                current[location] = seen[location]
                continue
            }
            current[location] = contents
            if let previous = seen[location] {
                let previousIDs = Set(previous.map(\.identity))
                added += contents.filter { !previousIDs.contains($0.identity) }
            }
        }
        let changed = current != seen
        seen = current
        stamps = stamps.filter { current[$0.key] != nil }
        if changed { onChange(added) }
        if unavailable != readError {
            unavailable = readError
            onAvailabilityChange(readError)
        }
    }

    private nonisolated static func readDirectory(_ folder: URL) throws -> [URL]? {
        guard FileIdentity.hasDirectPath(folder) else { throw CocoaError(.fileReadNoPermission) }
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func read(_ folder: URL) throws -> Set<RemovalTarget> {
        let files = try Self.readDirectory(folder) ?? []
        return Set(files
            .filter { $0.pathExtension.lowercased() == "app" }
            .compactMap { url in
                guard let target = RemovalTarget(url), target.identity.isDirectory else { return nil }
                return target
            })
    }
}

extension AppDelegate: NSDraggingDestination {
    private func appDragFiles(_ sender: NSDraggingInfo) -> [URL] {
        let sequence = sender.draggingSequenceNumber
        if let incomingAppDrag, incomingAppDrag.sequence == sequence { return incomingAppDrag.files }
        let classes: [AnyClass] = [NSURL.self]
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let files = (sender.draggingPasteboard.readObjects(forClasses: classes, options: options) as? [URL] ?? [])
            .filter { $0.pathExtension.lowercased() == "app" }
        incomingAppDrag = (sequence, files)
        return files
    }

    private func canReceive(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingSourceOperationMask.contains(.copy) && store.canAcceptDrop(appDragFiles(sender))
    }

    private func finishDrag() {
        incomingAppDrag = nil
        store.reviewPresentation.setTargeted(false)
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepts = canReceive(sender)
        store.reviewPresentation.setTargeted(accepts)
        return accepts ? .copy : []
    }

    func draggingExited(_ sender: NSDraggingInfo?) { finishDrag() }
    func draggingEnded(_ sender: NSDraggingInfo) { finishDrag() }

    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canReceive(sender)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { finishDrag() }
        guard canReceive(sender) else { return false }
        return store.acceptDrop(appDragFiles(sender))
    }
}
