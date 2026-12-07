import Foundation
import SwiftUI

/// The running scan's counters. They change several times a second, so they live apart from the store: only the
/// status line observes them and nothing else on the page redraws.
@MainActor
final class DiskScanActivity: ObservableObject {
    @Published fileprivate(set) var items = 0
    @Published fileprivate(set) var path = ""
}

@MainActor
final class DiskSpaceStore: ObservableObject {
    @Published private(set) var volume: DiskVolumeUsage?
    @Published private(set) var volumeName = "启动磁盘"
    /// The breakdown rows. A row whose state is `.pending` is being measured and shows either nothing yet or what
    /// the previous scan found.
    @Published private(set) var folders: [DiskFolderEntry] = []
    /// Every file the scan kept, down to the lowest limit; `threshold` only filters them.
    @Published private(set) var largeFiles: [DiskLargeFile] = []
    @Published private(set) var scanning = false
    @Published private(set) var hasListed = false
    @Published private(set) var wasCancelled = false
    /// Clero has no Full Disk Access: some folders could not be read, and other apps' containers were not opened.
    @Published private(set) var limitedAccess = false
    /// Installers in Downloads and on the Desktop, at any size, with the installed app each one matches.
    @Published private(set) var installers: [DiskInstaller] = []
    @Published private(set) var selection = Set<String>()
    @Published var threshold: DiskLargeFileThreshold = .mb500 {
        // A checked file must stay in sight: raising the limit drops the ones it hides. Installers are listed
        // whatever their size.
        didSet { selection.formIntersection(selectableIDs) }
    }
    @Published var sort: DiskFileSort = .sizeDesc
    @Published var kindFilter: DiskFileKind?
    let activity = DiskScanActivity()
    /// Opens the removal review with the checked files; set by the app store.
    var openReview: (([DiskLargeFile]) -> Void)?
    private var scanTask: Task<Void, Never>?
    private var activityTask: Task<Void, Never>?

    /// How many folders are measured at once. Measuring is disk-bound, so a few in parallel is the sweet spot.
    private static let parallelMeasurements = 3

    // MARK: Reading

    var measuredCount: Int { folders.filter { $0.state != .pending }.count }

    /// What the home folder takes, as far as it is measured. The applications folder is not part of it.
    var homeSize: Int64 { folders.filter { $0.kind != .applications }.reduce(0) { $0 + $1.size } }

    var applicationsSize: Int64 { folders.filter { $0.kind == .applications }.reduce(0) { $0 + $1.size } }

    /// The files at or over the current limit, before any filter of the page.
    var listedFiles: [DiskLargeFile] { largeFiles.filter { $0.size >= threshold.rawValue } }

    /// The kinds the kind filter can offer right now.
    var listedKinds: [DiskFileKind] {
        let present = Set(listedFiles.map(\.kind))
        return DiskFileKind.allCases.filter(present.contains)
    }

    /// The list as the page shows it: over the limit, of the chosen kind, inside `folder` and matching `query`.
    func files(matching query: String, in folder: DiskFolderEntry?) -> [DiskLargeFile] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = listedFiles.filter { file in
            if let kindFilter, file.kind != kindFilter { return false }
            if let folder, !Self.contains(folder, file) { return false }
            guard !query.isEmpty else { return true }
            return file.name.localizedCaseInsensitiveContains(query) ||
                file.url.deletingLastPathComponent().path.localizedCaseInsensitiveContains(query) ||
                file.kind.title.localizedCaseInsensitiveContains(query)
        }
        return sort.sorted(matching)
    }

    private static func contains(_ folder: DiskFolderEntry, _ file: DiskLargeFile) -> Bool {
        if let url = folder.url { return file.id.hasPrefix(url.path + "/") }
        // The "files directly in this folder" row is named after its folder.
        guard folder.kind == .files, folder.id.hasSuffix("#files") else { return false }
        return file.url.deletingLastPathComponent().path == String(folder.id.dropLast("#files".count))
    }

    private var selectableIDs: Set<String> { Set(listedFiles.map(\.id)).union(installers.map(\.id)) }

    var selectedFiles: [DiskLargeFile] {
        let listed = listedFiles
        let ids = Set(listed.map(\.id))
        return (listed + installers.map(\.file).filter { !ids.contains($0.id) }).filter { selection.contains($0.id) }
    }

    /// The installers as the page shows them, matching `query`: those whose app is installed first.
    func installers(matching query: String) -> [DiskInstaller] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = installers.filter { installer in
            guard !query.isEmpty else { return true }
            return installer.file.name.localizedCaseInsensitiveContains(query) ||
                installer.installedApp?.name.localizedCaseInsensitiveContains(query) == true
        }
        return matching.filter { $0.installedApp != nil } + matching.filter { $0.installedApp == nil }
    }

    var installersSize: Int64 { installers.reduce(0) { $0 + $1.file.size } }

    var redundantInstallers: [DiskInstaller] { installers.filter { $0.installedApp != nil } }

    /// Checks the installers whose app is installed. Unlike other large files these are offered together: each
    /// one has done its job, and the review still lists every file before anything moves.
    func selectRedundantInstallers() {
        selection.formUnion(redundantInstallers.map(\.id))
    }

    var selectedSize: Int64 { selectedFiles.reduce(0) { $0 + $1.size } }

    /// One line under the page title.
    var headerSummary: String {
        guard hasListed else {
            return scanning ? "正在读取磁盘占用…" : wasCancelled ? "扫描已取消" : "磁盘占用与大文件"
        }
        if scanning { return "正在统计占用，已完成 \(measuredCount)/\(folders.count) 个文件夹" }
        let files = listedFiles
        let found = files.isEmpty ? "没有超过 \(threshold.title) 的文件"
            : "\(files.count) 个大文件，共 \(humanSize(files.reduce(0) { $0 + $1.size }))"
        guard let volume else { return found }
        return "可用 \(humanSize(volume.available))，\(found)"
    }

    // MARK: Scanning

    func scan() {
        scanTask?.cancel()
        activityTask?.cancel()
        scanning = true
        wasCancelled = false
        activity.items = 0
        activity.path = ""
        let previous = Dictionary(folders.filter(\.isMeasured).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let progress = DiskScanProgress()
        activityTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
                guard let self else { return }
                let snapshot = progress.snapshot
                if snapshot.items != self.activity.items {
                    self.activity.items = snapshot.items
                    self.activity.path = snapshot.path
                }
            }
        }
        scanTask = Task { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let prepared = await Task.detached(priority: .userInitiated) {
                let granted = FullDiskAccess.isGranted
                var scanner = DiskSpaceScanner(home: home)
                scanner.progress = progress
                // Without the grant, macOS 14 and later answer a look into another app's container with a
                // prompt about that app's data, once per app.
                if !granted {
                    scanner.skipping = Set(["Library/Containers", "Library/Group Containers", "Library/Daemon Containers"]
                        .map { home.appendingPathComponent($0).path })
                }
                return (scanner: scanner, listing: scanner.roots(), granted: granted,
                        volume: DiskVolumeUsage.read(volume: StartupStorage.volume), name: StartupStorage.read()?.name)
            }.value
            guard !Task.isCancelled, let self else { return }
            let scanner = prepared.scanner
            let roots = prepared.listing.roots

            // List everything at once. A folder the last scan measured keeps its numbers (marked as updating)
            // and its place, so a rescan does not make rows jump; a new one starts at the end.
            var listed = roots.map { root -> DiskFolderEntry in
                guard var known = previous[root.id] else { return root.placeholder }
                known.state = .pending
                return known
            }
            if let files = prepared.listing.files { listed.append(files.entry) }
            self.folders = previous.isEmpty ? listed : DiskSpaceScanner.largestFirst(listed)
            self.volume = prepared.volume ?? self.volume
            if let name = prepared.name { self.volumeName = name }
            self.limitedAccess = !prepared.granted
            self.replaceLargeFiles(of: scanner.home.path + "#files", with: prepared.listing.files?.largeFiles ?? [])
            self.hasListed = true
            self.scanInstallers(home: scanner.home)

            await withTaskGroup(of: (String, DiskRootResult?).self) { group in
                var next = 0
                func startNext() {
                    guard next < roots.count else { return }
                    let root = roots[next]
                    next += 1
                    group.addTask(priority: .userInitiated) {
                        (root.id, scanner.measure(root, isCancelled: { Task.isCancelled }))
                    }
                }
                for _ in 0..<Self.parallelMeasurements { startNext() }
                for await (id, result) in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    self.apply(result, for: id)
                    startNext()
                }
            }
            guard !Task.isCancelled else { return }
            let usage = await Task.detached(priority: .userInitiated) { DiskVolumeUsage.read(volume: StartupStorage.volume) }.value
            guard !Task.isCancelled else { return }
            self.activityTask?.cancel()
            let listedIDs = Set(self.folders.map(\.id))
            self.largeFiles.removeAll { !listedIDs.contains($0.rootID) }
            self.selection.formIntersection(self.selectableIDs)
            self.volume = usage ?? self.volume
            withAnimation(Theme.motion(.easeInOut(duration: 0.3))) { self.folders = DiskSpaceScanner.largestFirst(self.folders) }
            self.scanning = false
        }
    }

    /// Stops the scan and keeps what it measured so far. Folders it did not reach show the previous scan's
    /// numbers when there are any, and otherwise stay without a size.
    func cancel() {
        guard scanning else { return }
        scanTask?.cancel()
        scanTask = nil
        activityTask?.cancel()
        activityTask = nil
        folders = folders.map { folder in
            guard folder.state == .pending, folder.size > 0 else { return folder }
            var kept = folder
            kept.state = .measured
            return kept
        }
        scanning = false
        wasCancelled = true
    }

    private func scanInstallers(home: URL) {
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                InstallerScanner(home: home).scan { url in
                    // The breakdown row the installer lies under: the home folder's child that holds it.
                    let relative = url.path.dropFirst(home.path.count + 1)
                    guard let first = relative.split(separator: "/").first else { return home.path + "#files" }
                    return home.appendingPathComponent(String(first)).path
                }
            }.value
            guard let self else { return }
            self.installers = found
            self.selection.formIntersection(self.selectableIDs)
        }
    }

    private func apply(_ result: DiskRootResult?, for id: String) {
        guard let result, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index] = result.entry
        replaceLargeFiles(of: id, with: result.largeFiles)
    }

    private func replaceLargeFiles(of rootID: String, with files: [DiskLargeFile]) {
        largeFiles.removeAll { $0.rootID == rootID }
        largeFiles.append(contentsOf: files)
    }

    // MARK: Selection

    func isSelected(_ file: DiskLargeFile) -> Bool { selection.contains(file.id) }

    /// Files are checked one at a time, by hand: they are the user's own, and nothing here selects in bulk.
    func setSelected(_ selected: Bool, file: DiskLargeFile) {
        if selected { selection.insert(file.id) } else { selection.remove(file.id) }
    }

    func clearSelection() { selection.removeAll() }

    func requestRemoval() {
        let files = selectedFiles
        guard !files.isEmpty else { return }
        openReview?(DiskFileSort.sizeDesc.sorted(files))
    }

    /// Called after the Trash was emptied: its row shows what is left in it, and the volume is read again.
    func didEmptyTrash(remaining: Int64) {
        if let trash = folders.firstIndex(where: { $0.kind == .trash }) {
            folders[trash].size = remaining
            if remaining == 0 { folders[trash].items = 0 }
        }
        Task { [weak self] in
            let usage = await Task.detached(priority: .userInitiated) { DiskVolumeUsage.read(volume: StartupStorage.volume) }.value
            if let usage { self?.volume = usage }
        }
    }

    /// Called after a removal batch with the paths it removed. The removed files leave the list and their size
    /// leaves the breakdown, so the page is right again without walking the home folder a second time.
    func didRemove(_ paths: Set<String>) {
        let large = largeFiles.filter { paths.contains($0.id) }
        let largeIDs = Set(large.map(\.id))
        let removed = large + installers.map(\.file).filter { paths.contains($0.id) && !largeIDs.contains($0.id) }
        guard !removed.isEmpty else { return }
        // The removed rows fade out and the rest close up, so the change can be followed.
        withAnimation(Theme.motion(.easeInOut(duration: 0.4))) {
            largeFiles.removeAll { paths.contains($0.id) }
            installers.removeAll { paths.contains($0.id) }
        }
        selection.subtract(paths)
        for file in removed {
            guard let index = folders.firstIndex(where: { $0.id == file.rootID }) else { continue }
            folders[index].size = max(0, folders[index].size - file.size)
            folders[index].items = max(0, folders[index].items - file.items)
            if let child = folders[index].children.firstIndex(where: { Self.contains($0, file) }) {
                folders[index].children[child].size = max(0, folders[index].children[child].size - file.size)
                folders[index].children[child].items = max(0, folders[index].children[child].items - file.items)
            }
        }
        // Large files always go to the Trash, which is a row of its own.
        if let trash = folders.firstIndex(where: { $0.kind == .trash && $0.isMeasured }) {
            folders[trash].size += removed.reduce(0) { $0 + $1.size }
            folders[trash].items += removed.reduce(0) { $0 + $1.items }
        }
        Task { [weak self] in
            let usage = await Task.detached(priority: .userInitiated) { DiskVolumeUsage.read(volume: StartupStorage.volume) }.value
            if let usage { self?.volume = usage }
        }
    }
}
