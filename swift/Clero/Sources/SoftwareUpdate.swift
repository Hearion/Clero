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
    static var releasesPage: URL { URL(string: "https://github.com/\(repository)/releases")! }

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

    private enum Keys {
        static let automatic = "updates.checkAutomatically"
        static let lastChecked = "updates.lastChecked"
        static let skipped = "updates.skippedVersion"
    }

    private init() {
        checksAutomatically = defaults.object(forKey: Keys.automatic) as? Bool ?? true
        lastChecked = defaults.object(forKey: Keys.lastChecked) as? Date
    }

    static var currentVersion: String {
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
    static func isNewer(_ candidate: String, than current: String) -> Bool {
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

    /// Hands the swap to a small shell script that waits for Clero to quit, replaces the bundle, then opens it.
    func restartToUpdate() {
        guard case .readyToRestart = phase, let staged else { return }
        // The swap script is already waiting for Clero to quit; ask again instead of starting a second one.
        if swapScriptStarted { return NotificationCenter.default.post(name: .cleroQuitRequested, object: nil) }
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
        do {
            try task.run()
        } catch {
            phase = .failed("无法启动更新程序：\(error.localizedDescription)")
            return
        }
        swapScriptStarted = true
        NotificationCenter.default.post(name: .cleroQuitRequested, object: nil)
    }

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

    private static func prepare(_ release: Release,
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

            try run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
            guard let app = try fileManager.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }),
                  let info = Bundle(url: app)?.infoDictionary else { throw UpdateError.malformed }
            guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw UpdateError.identity }
            guard let version = info["CFBundleShortVersionString"] as? String,
                  isNewer(version, than: currentVersion) else { throw UpdateError.malformed }

            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            // When this copy is signed by a developer team, the update must come from the same team.
            if let team = teamIdentifier(of: Bundle.main.bundleURL), teamIdentifier(of: app) != team {
                throw UpdateError.identity
            }
            _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
            return app
        } catch {
            try? fileManager.removeItem(at: work)
            throw error
        }
    }

    private static func download(_ url: URL, to destination: URL, expectedSize: Int,
                                 progress: @escaping @Sendable (Double?) -> Void) async throws {
        var request = URLRequest(url: url)
        request.setValue("Clero/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError.server((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let total = response.expectedContentLength > 0 ? Int(response.expectedContentLength) : expectedSize
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var received = 0
        var reported = -1
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 1 << 16 {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                received += buffer.count
                buffer.removeAll(keepingCapacity: true)
                if total > 0 {
                    let percent = min(100, received * 100 / total)
                    if percent != reported {
                        reported = percent
                        progress(Double(percent) / 100)
                    }
                }
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
    }

    private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func teamIdentifier(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any] else { return nil }
        return values[kSecCodeInfoTeamIdentifier as String] as? String
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw UpdateError.tool((tool as NSString).lastPathComponent) }
        return task.terminationStatus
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
                                  detail: "打开 Clero 时每天最多检查一次，有新版本时提醒你。",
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
}
