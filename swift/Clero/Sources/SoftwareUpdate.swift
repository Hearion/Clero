import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// Checks this repository's latest GitHub Release, downloads its zip, verifies it and swaps it in for the
/// running copy. The release workflow in `.github/workflows/release.yml` publishes exactly what this reads.
@MainActor
final class SoftwareUpdater: ObservableObject {
    static let shared = SoftwareUpdater()

    static let repository = "Hearion/Clero"

    struct Release: Equatable {
        let version: String
        let title: String
        let notes: String
        let page: URL
        let archive: URL
        let archiveSize: Int
        let checksum: URL?
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Release, fraction: Double?)
        case readyToRestart(Release)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastChecked: Date?
    @Published var checksAutomatically: Bool {
        didSet { defaults.set(checksAutomatically, forKey: Keys.automatic) }
    }

    /// Called when a background check finds a version the user has not skipped.
    var onUpdateFound: ((Release) -> Void)?

    private let defaults = UserDefaults.standard
    private var work: Task<Void, Never>?
    private var staged: URL?
    private var periodicCheck: Timer?

    private enum Keys {
        static let automatic = "updates.checkAutomatically"
        static let lastChecked = "updates.lastChecked"
        static let skipped = "updates.skippedVersion"
    }

    private init() {
        checksAutomatically = defaults.object(forKey: Keys.automatic) as? Bool ?? true
        lastChecked = defaults.object(forKey: Keys.lastChecked) as? Date
    }

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading: return true
        default: return false
        }
    }

    // MARK: Checking

    /// Once a day at most, and only when the user leaves automatic checks on.
    func checkInBackgroundIfDue() {
        // The menu bar keeps Clero alive for weeks, so the check after launch is not enough on its own.
        if periodicCheck == nil {
            let timer = Timer(timeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkInBackgroundIfDue() }
            }
            timer.tolerance = 30 * 60
            RunLoop.main.add(timer, forMode: .common)
            periodicCheck = timer
        }
        guard checksAutomatically, !isBusy else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 20 * 60 * 60 { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool = true) {
        guard !isBusy else { return }
        if case .readyToRestart = phase { return }
        phase = .checking
        work = Task { [weak self] in
            do {
                let release = try await Self.fetchLatest()
                guard let self, !Task.isCancelled else { return }
                self.lastChecked = Date()
                self.defaults.set(self.lastChecked, forKey: Keys.lastChecked)
                guard let release, Self.isNewer(release.version, than: Self.currentVersion) else {
                    self.phase = .upToDate
                    return
                }
                self.phase = .available(release)
                if !userInitiated, self.defaults.string(forKey: Keys.skipped) != release.version {
                    self.onUpdateFound?(release)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                // A quiet background check should not leave an error on the settings page.
                self.phase = userInitiated ? .failed(Self.describe(error)) : .idle
            }
        }
    }

    func skip(_ release: Release) {
        defaults.set(release.version, forKey: Keys.skipped)
    }

    private static func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Clero/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil } // Nothing published yet.
        guard status == 200 else { throw UpdateError.server(status) }

        struct Payload: Decodable {
            struct Asset: Decodable {
                let name: String
                let size: Int
                let browser_download_url: URL
            }
            let tag_name: String
            let name: String?
            let body: String?
            let html_url: URL
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.draft != true, payload.prerelease != true else { return nil }
        let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
        guard let archive = payload.assets.first(where: { $0.name.hasPrefix("Clero") && $0.name.hasSuffix(".zip") }) else {
            throw UpdateError.noArchive
        }
        let checksum = payload.assets.first { $0.name == archive.name + ".sha256" }
        return Release(version: version,
                       title: payload.name?.isEmpty == false ? payload.name! : "Clero \(version)",
                       notes: payload.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                       page: payload.html_url,
                       archive: archive.browser_download_url,
                       archiveSize: archive.size,
                       checksum: checksum?.browser_download_url)
    }

    /// Numeric comparison of dotted versions, so 0.10.0 is newer than 0.9.3.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let lhs = parts(candidate), rhs = parts(current)
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    // MARK: Installing

    func downloadAndInstall() {
        guard case .available(let release) = phase else { return }
        if let problem = Self.installLocationProblem() {
            phase = .failed(problem)
            return
        }
        phase = .downloading(release, fraction: 0)
        work = Task { [weak self] in
            do {
                let app = try await Self.prepare(release) { fraction in
                    Task { @MainActor in
                        guard let self, case .downloading(let current, _) = self.phase, current == release else { return }
                        self.phase = .downloading(release, fraction: fraction)
                    }
                }
                guard let self, !Task.isCancelled else { return }
                self.staged = app
                self.phase = .readyToRestart(release)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.phase = error is CancellationError ? .available(release) : .failed(Self.describe(error))
            }
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        if case .downloading(let release, _) = phase { phase = .available(release) }
        else if case .checking = phase { phase = .idle }
    }

    /// Asks Clero to quit. The swap itself is handed to a small shell script only once Clero is really
    /// terminating: the quit can still be cancelled (a running maintenance batch, an unfinished removal), and a
    /// script started here would then sit waiting and swap the bundle on some unrelated quit hours later.
    func restartToUpdate() {
        guard case .readyToRestart = phase, staged != nil, !swapScriptStarted else { return }
        restartRequested = true
        if terminationObserver == nil {
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.startSwapIfRequested() }
            }
        }
        // A cancelled quit drops the request, so a later ordinary quit does not swap the bundle.
        if quitCancelObserver == nil {
            quitCancelObserver = NotificationCenter.default.addObserver(
                forName: .cleroQuitCancelled, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.restartRequested = false }
            }
        }
        NotificationCenter.default.post(name: .cleroQuitRequested, object: nil)
    }

    /// Runs while Clero terminates. The script is a child process that outlives the app: it waits for Clero's
    /// pid to go away, replaces the bundle (putting the old one back if that fails), then opens it.
    private func startSwapIfRequested() {
        guard restartRequested, !swapScriptStarted, case .readyToRestart = phase, let staged else { return }
        let target = Bundle.main.bundlePath
        let script = """
        pid="$1"; new="$2"; target="$3"; work="$4"
        while /bin/kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.2; done
        backup="$work/previous.app"
        if /bin/mv "$target" "$backup"; then
            if /usr/bin/ditto "$new" "$target"; then
                /usr/bin/xattr -dr com.apple.quarantine "$target" 2>/dev/null
                /bin/rm -rf "$work"
            else
                /bin/rm -rf "$target"; /bin/mv "$backup" "$target"
            fi
        fi
        /usr/bin/open "$target"
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script, "clero-update",
                          String(ProcessInfo.processInfo.processIdentifier),
                          staged.path, target, staged.deletingLastPathComponent().deletingLastPathComponent().path]
        // Nothing can be shown this late; if the script cannot start, Clero just quits on the current version.
        guard (try? task.run()) != nil else { return }
        swapScriptStarted = true
    }

    private var restartRequested = false
    private var quitCancelObserver: NSObjectProtocol?
    private var terminationObserver: NSObjectProtocol?
    private var swapScriptStarted = false

    /// Replacing the bundle needs write access to the folder it lives in, and a real location on disk.
    private static func installLocationProblem() -> String? {
        let bundle = Bundle.main.bundlePath
        if bundle.contains("/AppTranslocation/") {
            return "Clero 正从隔离位置运行，无法自动更新。请先把 Clero 移到“应用程序”文件夹，再重新打开。"
        }
        let parent = (bundle as NSString).deletingLastPathComponent
        if !FileManager.default.isWritableFile(atPath: parent) || !FileManager.default.isWritableFile(atPath: bundle) {
            return "没有权限替换 \((parent as NSString).abbreviatingWithTildeInPath) 中的 Clero。请手动下载新版本。"
        }
        return nil
    }

    /// Downloading, hashing, unpacking and verifying all run off the main actor; only the phase is published there.
    private nonisolated static func prepare(_ release: Release,
                                            progress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("CleroUpdate-\(UUID().uuidString)")
        let unpacked = work.appendingPathComponent("unpacked")
        try fileManager.createDirectory(at: unpacked, withIntermediateDirectories: true)
        do {
            let archive = work.appendingPathComponent("Clero.zip")
            try await download(release.archive, to: archive, expectedSize: release.archiveSize, progress: progress)
            progress(nil)

            if let checksum = release.checksum {
                let (data, _) = try await URLSession.shared.data(from: checksum)
                let expected = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.map(String.init)
                guard let expected, try sha256(of: archive) == expected.lowercased() else { throw UpdateError.checksum }
            }

            try await run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
            guard let app = try fileManager.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }),
                  let info = Bundle(url: app)?.infoDictionary else { throw UpdateError.malformed }
            guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw UpdateError.identity }
            guard let version = info["CFBundleShortVersionString"] as? String,
                  isNewer(version, than: currentVersion) else { throw UpdateError.malformed }

            // On an ad-hoc signature this only proves the bundle is intact, not who built it.
            try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            // When this copy is signed by a developer team, the update must come from the same team.
            if let team = teamIdentifier(of: Bundle.main.bundleURL), teamIdentifier(of: app) != team {
                throw UpdateError.identity
            }
            try? await run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
            try Task.checkCancellation()
            return app
        } catch {
            try? fileManager.removeItem(at: work)
            throw error
        }
    }

    private nonisolated static func download(_ url: URL, to destination: URL, expectedSize: Int,
                                             progress: @escaping @Sendable (Double?) -> Void) async throws {
        var request = URLRequest(url: url)
        request.setValue("Clero/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        try Task.checkCancellation()
        let transfer = ArchiveDownload(destination: destination, expectedSize: expectedSize, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: transfer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    transfer.continuation = continuation
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    /// URLSession writes the file itself and reports progress; its callbacks arrive one at a time on the
    /// session's serial delegate queue, which is what keeps the mutable state here safe.
    private final class ArchiveDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let destination: URL
        private let expectedSize: Int
        private let progress: @Sendable (Double?) -> Void
        /// Set before the task is resumed, read only once it has completed.
        var continuation: CheckedContinuation<Void, Error>?
        private var failure: Error?
        private var moved = false
        private var reported = -1

        init(destination: URL, expectedSize: Int, progress: @escaping @Sendable (Double?) -> Void) {
            self.destination = destination
            self.expectedSize = expectedSize
            self.progress = progress
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : Int64(expectedSize)
            guard total > 0 else { return }
            let percent = Int(min(100, totalBytesWritten * 100 / total))
            if percent != reported {
                reported = percent
                progress(Double(percent) / 100)
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // The temporary file is gone once this returns, so it has to be claimed here.
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                failure = UpdateError.server(status)
                return
            }
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                moved = true
            } catch {
                failure = error
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error = error ?? failure {
                continuation?.resume(throwing: error)
            } else if moved {
                continuation?.resume()
            } else {
                continuation?.resume(throwing: UpdateError.malformed)
            }
            continuation = nil
        }
    }

    /// Hashed in 1 MB chunks so a large file is never held in memory at once.
    nonisolated static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func teamIdentifier(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any] else { return nil }
        return values[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Waits for the tool without parking a thread, and stops it when the update is cancelled.
    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        try Task.checkCancellation()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                task.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try task.run()
                } catch {
                    task.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if task.isRunning { task.terminate() }
        }
        try Task.checkCancellation()
        guard status == 0 else { throw UpdateError.tool((tool as NSString).lastPathComponent) }
    }

    private enum UpdateError: Error {
        case server(Int), noArchive, checksum, malformed, identity, tool(String)
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case UpdateError.server(let status) where status == 403:
            return "GitHub 暂时限制了请求次数，请稍后再试。"
        case UpdateError.server(let status):
            return "更新服务器返回了错误（\(status)）。"
        case UpdateError.noArchive:
            return "最新版本没有可下载的安装包。"
        case UpdateError.checksum:
            return "下载的文件校验失败，已丢弃。"
        case UpdateError.malformed:
            return "下载的安装包不完整。"
        case UpdateError.identity:
            return "下载的应用签名与当前 Clero 不一致，已停止更新。"
        case UpdateError.tool(let name):
            return "无法验证下载的应用（\(name)）。"
        case let error as URLError where error.code == .notConnectedToInternet:
            return "没有网络连接。"
        default:
            return error.localizedDescription
        }
    }
}

/// The “软件更新” settings page.
struct SoftwareUpdateSettings: View {
    @ObservedObject private var updater = SoftwareUpdater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup(title: "版本", footnote: lastCheckedText) {
                SettingsRow(symbol: statusSymbol, title: "Clero \(SoftwareUpdater.currentVersion)",
                            detail: statusText, tint: statusTint, wash: statusWash) {
                    actions
                }
                if case .downloading(_, let fraction) = updater.phase {
                    SettingsDivider()
                    Group {
                        if let fraction { ProgressView(value: fraction) } else { ProgressView() }
                    }
                    .progressViewStyle(.linear).tint(Theme.accent)
                    .padding(.leading, 52).padding(.trailing, 14).padding(.vertical, 12)
                }
                if let release = updater.phase.release {
                    SettingsDivider()
                    releaseNotes(release)
                }
            }
            SettingsGroup(title: "检查") {
                SettingsToggleRow(symbol: "clock.arrow.circlepath", title: "自动检查更新",
                                  detail: "Clero 运行期间每天最多检查一次，有新版本时提醒你。",
                                  isOn: $updater.checksAutomatically)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch updater.phase {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Button("取消") { updater.cancel() }.buttonStyle(WorkspaceButtonStyle())
            }
        case .available:
            Button("下载并安装") { updater.downloadAndInstall() }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
        case .downloading:
            Button("取消") { updater.cancel() }.buttonStyle(WorkspaceButtonStyle())
        case .readyToRestart:
            Button("重新启动以更新") { updater.restartToUpdate() }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
        case .idle, .upToDate, .failed:
            Button("检查更新") { updater.check() }.buttonStyle(WorkspaceButtonStyle())
        }
    }

    private func releaseNotes(_ release: SoftwareUpdater.Release) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(release.title).font(.system(size: 12.5, weight: .semibold))
            if !release.notes.isEmpty {
                ScrollView {
                    Text(notes(release.notes)).font(.system(size: 12)).foregroundStyle(Theme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(maxHeight: 160)
            }
            Link("在 GitHub 上查看", destination: release.page).font(.system(size: 12))
        }
        .padding(.leading, 52).padding(.trailing, 14).padding(.vertical, 12)
    }

    private func notes(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }

    private var statusText: String {
        switch updater.phase {
        case .idle: return "版本 \(SoftwareUpdater.currentVersion)（\(SoftwareUpdater.currentBuild)）"
        case .checking: return "正在检查更新…"
        case .upToDate: return "已是最新版本。"
        case .available(let release): return "有新版本 \(release.version) 可用。"
        case .downloading(let release, let fraction):
            if let fraction { return "正在下载 \(release.version)… \(Int(fraction * 100))%" }
            return "正在校验 \(release.version)…"
        case .readyToRestart(let release): return "\(release.version) 已准备好，重新启动 Clero 即可完成更新。"
        case .failed(let message): return message
        }
    }

    private var statusSymbol: String {
        switch updater.phase {
        case .available, .downloading: return "arrow.down.circle"
        case .readyToRestart, .upToDate: return "checkmark.circle"
        case .failed: return "exclamationmark.triangle"
        default: return "app.badge"
        }
    }

    private var statusTint: Color {
        switch updater.phase {
        case .upToDate, .readyToRestart: return Theme.success
        case .failed: return Theme.cautionText
        default: return Theme.accentText
        }
    }

    private var statusWash: Color {
        switch updater.phase {
        case .upToDate, .readyToRestart: return Theme.successSoft
        case .failed: return Theme.cautionSoft
        default: return Theme.accentSoft
        }
    }

    private var lastCheckedText: String? {
        guard let date = updater.lastChecked else { return nil }
        return "上次检查：" + date.formatted(date: .abbreviated, time: .shortened)
    }
}

private extension SoftwareUpdater.Phase {
    var release: SoftwareUpdater.Release? {
        switch self {
        case .available(let release), .downloading(let release, _), .readyToRestart(let release): return release
        default: return nil
        }
    }
}

extension Notification.Name {
    /// Asks Clero to close its sheets and quit; a plain terminate fails while a sheet is open.
    static let cleroQuitRequested = Notification.Name("local.clero.quitRequested")
    /// Posted on the main thread when a requested quit does not go ahead (the user chose to keep a maintenance
    /// batch running, or removal records still need saving). Restart requests are dropped on it.
    static let cleroQuitCancelled = Notification.Name("local.clero.quitCancelled")
}
