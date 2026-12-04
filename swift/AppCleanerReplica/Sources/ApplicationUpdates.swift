import AppKit
import Darwin
import MachO

enum UpdateSource: String, CaseIterable, Identifiable {
    case developer = "来自开发者网站的更新"
    case homebrew = "Homebrew"
    case appStore = "App Store"

    var id: Self { self }
}

enum UpdateAction: Hashable {
    case openApp
    case chrome
    case docker
    case appStore
    case homebrew(UpdateCask)

    var title: String {
        switch self {
        case .openApp: return "在应用内更新"
        case .chrome: return "打开 Chrome 更新页"
        case .docker: return "通过 Docker 更新"
        case .appStore: return "打开 App Store"
        case .homebrew: return "通过 Homebrew 更新"
        }
    }

    var installs: Bool {
        switch self {
        case .docker, .homebrew: return true
        default: return false
        }
    }
}

struct UpdateRecord: Identifiable, Hashable {
    let id: String
    let name: String
    let path: URL?
    let bundleID: String?
    let installed: String
    let size: Int64
    let source: UpdateSource
    let origin: String
    let finding: UpdateFinding
    let action: UpdateAction?
    var releasePage: URL? = nil
    var installation: RemovalTarget? = nil
    var installedBuild: String? = nil
    var unavailableActionReason: String? = nil

    func currentApplication() throws -> URL {
        guard let installation, let bundleID, installation.url == path, installation.isCurrent,
              let info = ApplicationUpdateChecker.bundleInfo(at: installation.url),
              info["CFBundleIdentifier"] as? String == bundleID,
              let installedBuild,
              (ApplicationUpdateChecker.infoString("CFBundleVersion", in: info) ?? "") == installedBuild,
              ApplicationUpdateChecker.release(in: info) == installed,
              installation.isCurrent else {
            throw UpdateFailure("应用安装或版本已变更，请重新检查更新。", requiresInventoryRefresh: true)
        }
        return installation.url
    }
}

struct UpdateReport {
    let records: [UpdateRecord]
    let brewIssue: String?
    let checkedAt: Date
}

enum ApplicationUpdateChecker {
    struct Candidate: Equatable {
        let bundleID: String
        let name: String
        let location: AppBundleCopy
        let installation: RemovalTarget?
        let isAppStore: Bool
        let info: [String: Any]

        var path: URL { location.path }
        var release: String { ApplicationUpdateChecker.release(in: info) }
        var build: String { string("CFBundleVersion") ?? "" }

        func string(_ key: String) -> String? {
            ApplicationUpdateChecker.infoString(key, in: info)
        }

        func enabled(_ key: String) -> Bool {
            info[key] as? Bool == true || ["yes", "true", "1"].contains(string(key)?.lowercased() ?? "")
        }

        init?(_ app: AppRecord, at location: AppBundleCopy) {
            let path = location.path
            guard !app.protected, FileIdentity(path) == location.identity,
                  let info = ApplicationUpdateChecker.bundleInfo(at: path),
                  FileIdentity(path) == location.identity,
                  info["CFBundleIdentifier"] as? String == location.bundleID else { return nil }
            let primary = path == app.path
            bundleID = location.bundleID
            name = primary ? app.name : Scanner.shared.localizedAppName(path) ?? path.deletingPathExtension().lastPathComponent
            self.location = location
            isAppStore = primary ? app.isAppStore : FileIdentity(path.appendingPathComponent("Contents/_MASReceipt/receipt"))?.isDirectory == false
            installation = location.removable ? RemovalTarget(path).flatMap { $0.identity == location.identity ? $0 : nil } : nil
            self.info = info
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.path == rhs.path && lhs.location.identity == rhs.location.identity &&
                lhs.name == rhs.name && lhs.bundleID == rhs.bundleID && lhs.isAppStore == rhs.isAppStore &&
                lhs.installation == rhs.installation && lhs.release == rhs.release && lhs.build == rhs.build &&
                lhs.string("CFBundleExecutable") == rhs.string("CFBundleExecutable") &&
                lhs.string("SUFeedURL") == rhs.string("SUFeedURL") &&
                lhs.enabled("SURequireSignedFeed") == rhs.enabled("SURequireSignedFeed") &&
                lhs.enabled("SURequireFeedBundleIdentifier") == rhs.enabled("SURequireFeedBundleIdentifier")
        }

        func record(_ finding: UpdateFinding, origin: String, source: UpdateSource = .developer,
                    action: UpdateAction = .openApp, releasePage: URL? = nil) -> UpdateRecord {
            UpdateRecord(id: path.path, name: name, path: path, bundleID: bundleID,
                         installed: release, size: location.size, source: source, origin: origin,
                         finding: finding, action: action == .appStore || installation != nil ? action : nil,
                         releasePage: releasePage, installation: installation, installedBuild: build)
        }
    }

    static func inventory(for apps: [AppRecord]) -> [Candidate] {
        var seen = Set<URL>()
        return apps.flatMap { app in
            app.installations.compactMap { location in
                guard let candidate = Candidate(app, at: location), seen.insert(candidate.path).inserted else { return nil }
                return candidate
            }
        }
    }

    static func report(apps: [AppRecord], exclusions: [OrganizerExclusion] = []) async -> UpdateReport {
        await report(inventory: inventory(for: apps), exclusions: exclusions)
    }

    static func report(inventory: [Candidate], exclusions: [OrganizerExclusion]) async -> UpdateReport {
        let host = UpdateHost(system: ProcessInfo.processInfo.operatingSystemVersion, appleSilicon: appleSilicon())
        let candidates = inventory.filter { candidate in !exclusions.contains { $0.contains(candidate.path.path) } }
        let uniqueDocker = inventory.filter { $0.bundleID == "com.docker.docker" }.count == 1
        async let brew = UpdateHomebrew.check()
        let developerRows = await withTaskGroup(of: UpdateRecord.self, returning: [UpdateRecord].self) { group in
            var queue = candidates.makeIterator()
            for _ in 0..<min(candidates.count, 4) {
                if let candidate = queue.next() { group.addTask { await check(candidate, host: host, uniqueDocker: uniqueDocker) } }
            }
            var records: [UpdateRecord] = []
            for await record in group {
                records.append(record)
                if let candidate = queue.next() { group.addTask { await check(candidate, host: host, uniqueDocker: uniqueDocker) } }
            }
            return records
        }
        let homebrew = await brew
        var managed = Set<URL>()
        let brewRows = homebrew.casks.compactMap { cask -> UpdateRecord? in
            let shortcuts = ["google-chrome": "com.google.Chrome", "docker-desktop": "com.docker.docker",
                             "docker": "com.docker.docker", "uuremote": "com.netease.uuremote", "stats": "eu.exelban.Stats"]
            let targets = cask.applicationTargets ?? []
            let paths = Set(targets.map(\.url))
            func excluded(_ path: URL) -> Bool { exclusions.contains { $0.contains(path.path) } }
            if paths.contains(where: excluded) {
                managed.formUnion(paths)
                return nil
            }
            let names = Set(cask.appNames.map { ($0 as NSString).lastPathComponent.lowercased() })
            if paths.isEmpty, inventory.contains(where: { candidate in
                excluded(candidate.path) && !candidate.isAppStore && (shortcuts[cask.token] == candidate.bundleID ||
                    names.contains(candidate.path.lastPathComponent.lowercased()))
            }) {
                return nil
            }
            managed.formUnion(paths)
            let path = paths.count == 1 ? paths.first : nil
            let app = path.flatMap { path in inventory.first { $0.path == path } }
            return UpdateRecord(id: "brew:\(cask.confirmedToken ?? cask.token)", name: app?.name ?? cask.name, path: path,
                                bundleID: app?.bundleID, installed: cask.installed, size: app?.location.size ?? 0,
                                source: .homebrew, origin: cask.token, finding: .available(.init(version: cask.version)),
                                action: cask.unavailableReason == nil ? .homebrew(cask) : nil,
                                unavailableActionReason: cask.unavailableReason)
        }
        return UpdateReport(records: developerRows.filter { $0.path.map { !managed.contains($0) } ?? true } + brewRows,
                            brewIssue: homebrew.issue, checkedAt: Date())
    }

    static func bundleInfo(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func infoString(_ key: String, in info: [String: Any]) -> String? {
        let value = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    static func release(in info: [String: Any]) -> String {
        infoString("CFBundleShortVersionString", in: info) ?? infoString("CFBundleVersion", in: info) ?? ""
    }

    static func confirmedDockerInstallation(at url: URL, release: UpdateRelease) -> Bool {
        guard let identity = FileIdentity(url), identity.isDirectory,
              let info = bundleInfo(at: url), info["CFBundleIdentifier"] as? String == "com.docker.docker",
              let actual = UpdateVersion(Self.release(in: info)), let expected = UpdateVersion(release.version),
              actual >= expected, FileIdentity(url) == identity else { return false }
        if actual == expected, let expectedBuild = release.build {
            guard let build = infoString("CFBundleVersion", in: info) else { return false }
            if build == expectedBuild { return true }
            guard let current = UpdateVersion(build), let minimum = UpdateVersion(expectedBuild) else { return false }
            return current >= minimum
        }
        return true
    }

    private static func check(_ candidate: Candidate, host: UpdateHost, uniqueDocker: Bool) async -> UpdateRecord {
        if candidate.isAppStore {
            return candidate.record(.application("可用版本由登录后的 App Store 显示。"),
                                    origin: "App Store", source: .appStore, action: .appStore)
        }
        switch candidate.bundleID {
        case "com.google.Chrome":
            let platform = prefersARM(candidate, host: host) ? "mac_arm64" : "mac"
            let endpoint = "https://versionhistory.googleapis.com/v1/chrome/platforms/\(platform)/channels/stable/versions/all/releases?filter=endtime%3D1970-01-01T00%3A00%3A00Z%2Cfraction%3D1&order_by=version%20desc&page_size=20"
            return await vendor(candidate, origin: "Google", action: .chrome) {
                let data = try await request(endpoint)
                let releases = try JSONDecoder().decode(ChromeReport.self, from: data).releases
                let versions = releases.compactMap { row -> (UpdateVersion, ChromeReport.Release)? in
                    guard row.fraction >= 1, let version = UpdateVersion(row.version) else { return nil }
                    return (version, row)
                }
                guard let row = versions.max(by: { $0.0 < $1.0 })?.1 else {
                    throw UpdateFailure("Google 尚未列出全面推出的稳定版本。")
                }
                return UpdateRelease(version: row.version, published: date(row.serving?.startTime))
            }
        case "eu.exelban.Stats":
            return await vendor(candidate, origin: "Stats 开发者", releasePage: URL(string: "https://github.com/exelban/stats/releases/latest")) {
                let payload = try await request("https://api.github.com/repos/exelban/stats/releases/latest")
                let row = try JSONDecoder().decode(GitHubRelease.self, from: payload)
                let version = row.tag_name.hasPrefix("v") ? String(row.tag_name.dropFirst()) : row.tag_name
                guard !row.draft, !row.prerelease, UpdateVersion(version) != nil else {
                    throw UpdateFailure("开发者未发布有效的正式版本。")
                }
                return UpdateRelease(version: version, published: date(row.published_at))
            }
        case "com.docker.docker":
            let action: UpdateAction = uniqueDocker && candidate.path.path == "/Applications/Docker.app" ? .docker : .openApp
            return await vendor(candidate, origin: "Docker 发布目录", action: action,
                                releasePage: URL(string: "https://docs.docker.com/desktop/release-notes/")) {
                try await dockerRelease(candidate, host: host)
            }
        case "com.netease.uuremote":
            return await vendor(candidate, origin: "网易 UU 远程", releasePage: URL(string: "https://uuyc.163.com/")) {
                let payload = try await request("https://api.nrd.nie.163.com/api/v1/release/dl/4?channel=gwqd", headersOnly: true)
                return try netEaseRelease(payload)
            }
        default:
            return await sparkle(candidate, host: host)
        }
    }

    private static func vendor(_ app: Candidate, origin: String, action: UpdateAction = .openApp, releasePage: URL? = nil,
                               check: () async throws -> UpdateRelease) async -> UpdateRecord {
        let finding: UpdateFinding
        if let local = UpdateVersion(app.release) {
            do {
                let release = try await check()
                guard let latest = UpdateVersion(release.version) else { throw UpdateFailure("发布来源返回了无效的版本号。") }
                finding = latest > local ? .available(release) : .current
            } catch {
                finding = .failed(error.localizedDescription)
            }
        } else {
            finding = .application("此应用的当前版本由其自带更新器比较。")
        }
        return app.record(finding, origin: origin, action: action, releasePage: releasePage)
    }

    private static func sparkle(_ app: Candidate, host: UpdateHost) async -> UpdateRecord {
        guard let text = app.string("SUFeedURL"), let url = URL(string: text), UpdateRequest.https(url) else {
            return app.record(.application("安装包未声明可读取的 HTTPS 更新订阅。"), origin: "应用内更新")
        }
        if app.enabled("SURequireSignedFeed") {
            return app.record(.application("该应用须使用自带更新器验证订阅签名。"), origin: "Sparkle")
        }
        do {
            let data = try await UpdateRequest.read(url)
            let finding = try UpdateAppcast.finding(in: data, bundleID: app.bundleID,
                                                   requiresIdentifier: app.enabled("SURequireFeedBundleIdentifier"),
                                                   installedBuild: app.build, host: host)
            return app.record(finding, origin: "Sparkle")
        } catch {
            return app.record(.failed(error.localizedDescription), origin: "Sparkle")
        }
    }

    private struct ChromeReport: Decodable {
        struct Release: Decodable {
            struct Serving: Decodable { let startTime: String? }
            let version: String
            let fraction: Double
            let serving: Serving?
        }
        let releases: [Release]
    }

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let prerelease: Bool
        let draft: Bool
        let published_at: String?
    }

    private struct DockerCask: Decodable {
        struct Variation: Decodable { let url: String?; let version: String? }
        let token: String
        let version: String
        let url: String
        let disabled: Bool?
        let depends_on: [String: [String: [String]]]?
        let variations: [String: Variation]?
    }

    private static func dockerRelease(_ app: Candidate, host: UpdateHost) async throws -> UpdateRelease {
        let payload = try await request("https://formulae.brew.sh/api/cask/docker-desktop.json")
        let cask = try JSONDecoder().decode(DockerCask.self, from: payload)
        let architecture = prefersARM(app, host: host) ? "arm64" : "amd64"
        let target = ["mac", "main", architecture]
        if let minimums = cask.depends_on?["macos"]?[">="],
           minimums.contains(where: { UpdateVersion($0).map { host.version < $0 } ?? false }) {
            throw UpdateFailure("Docker 的新发行版需要更新的 macOS。")
        }
        let variants = [DockerCask.Variation(url: cask.url, version: cask.version)] +
            (cask.variations?.values.map { $0 } ?? [])
        let matches = variants.compactMap { variant -> (UpdateVersion, UpdateRelease)? in
            guard let address = variant.url, let url = URL(string: address), UpdateRequest.https(url),
                  url.host == "desktop.docker.com", url.pathComponents.dropFirst().prefix(3).elementsEqual(target) else { return nil }
            let parts = (variant.version ?? cask.version).split(separator: ",", maxSplits: 1)
            guard let first = parts.first, let version = UpdateVersion(String(first)) else { return nil }
            return (version, .init(version: String(first), build: parts.dropFirst().first.map(String.init)))
        }
        guard cask.token == "docker-desktop", cask.disabled != true, let release = matches.max(by: { $0.0 < $1.0 })?.1 else {
            throw UpdateFailure("Docker 发布目录未列出此架构的安装版本。")
        }
        return release
    }

    private static func netEaseRelease(_ payload: Data) throws -> UpdateRelease {
        let headers = String(decoding: payload, as: UTF8.self)
        let pattern = try NSRegularExpression(pattern: #"(?i)^uuyc[_-]v?(\d+(?:\.\d+)+)(?:[_-]nochannel)?\.pkg$"#)
        for line in headers.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: ":"), line[..<separator].lowercased() == "location",
                  let url = URL(string: line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)),
                  UpdateRequest.https(url), let host = url.host?.lowercased(), host.hasSuffix(".netease.com"),
                  let result = pattern.firstMatch(in: url.lastPathComponent, range: NSRange(url.lastPathComponent.startIndex..., in: url.lastPathComponent)),
                  let version = Range(result.range(at: 1), in: url.lastPathComponent) else { continue }
            return UpdateRelease(version: String(url.lastPathComponent[version]))
        }
        throw UpdateFailure("网易发布服务未返回可识别的 Mac 版本。")
    }

    private static func request(_ address: String, headersOnly: Bool = false) async throws -> Data {
        guard let url = URL(string: address) else { throw UpdateFailure("更新地址无效。") }
        return try await UpdateRequest.read(url, headersOnly: headersOnly)
    }

    private static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let parser = ISO8601DateFormatter()
        if let date = parser.date(from: value) { return date }
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: value)
    }

    private static func appleSilicon() -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    private static func prefersARM(_ candidate: Candidate, host: UpdateHost) -> Bool {
        guard host.appleSilicon else { return false }
        let architectures = Bundle(url: candidate.path)?.executableArchitectures ?? []
        return architectures.isEmpty || architectures.contains { $0.int32Value == CPU_TYPE_ARM64 }
    }
}
