import AppKit
import Combine
import CoreServices
import Darwin
import ServiceManagement
import SwiftUI
import Foundation
import UniformTypeIdentifiers

// MARK: - Domain

struct AppRecord: Identifiable, Hashable {
    let id: String
    let name: String
    let originalName: String
    let path: URL
    let bundleID: String
    let identity: FileIdentity
    let bundleRevision: AppBundleRevision
    let version: String
    var compatibility: ApplicationCompatibility
    var size: Int64
    let primaryLastOpened: Date?
    var isSystem: Bool
    var isAppStore: Bool
    var copies: [AppBundleCopy] = []

    var totalSize: Int64 { dependencies.reduce(size) { $0 + $1.size } }

    var lastOpened: Date? {
        ([primaryLastOpened] + copies.map(\.lastOpened)).compactMap { $0 }.max()
    }

    var installationCompatibility: ApplicationCompatibility {
        copies.reduce(compatibility) { $0.union($1.compatibility) }
    }

    var protected: Bool {
        isSystem || path == Bundle.main.bundleURL ||
            ["local.appcleaner.rust", "local.appcleaner.replica"].contains(bundleID)
    }
    var dependencies: [DepRecord]
    var removalTarget: RemovalTarget? = nil

    var primaryInstallation: AppBundleCopy {
        AppBundleCopy(name: name, originalName: originalName, path: path, bundleID: bundleID, identity: identity,
                      bundleRevision: bundleRevision, size: size, lastOpened: primaryLastOpened,
                      compatibility: compatibility, isAppStore: isAppStore, removable: !protected)
    }

    var installations: [AppBundleCopy] { [primaryInstallation] + copies }

    func excludingApplicationPaths(using preferences: OrganizerPreferences) -> AppRecord? {
        let all = installations
        let included = all.filter { !preferences.excludes($0.path, in: .applications) }
        guard let primary = included.first else { return nil }
        guard included.count != all.count else { return self }

        let includedPaths = Set(included.map { $0.path.path })
        let excludedPaths = Set(all.map { $0.path.path }).subtracting(includedPaths)
        let primaryPath = primary.path.path
        let target = primaryPath == id ? removalTarget : dependencies.first { $0.id == primaryPath }?.removalTarget
        let files = dependencies.filter { file in
            if let linked = file.finderAlias?.application, excludedPaths.contains(linked.url.path) { return false }
            return !excludedPaths.contains(file.path.path) && (file.id != primaryPath || file.dockItem != nil)
        }
        return AppRecord(id: primaryPath, name: primary.name, originalName: primary.originalName, path: primary.path,
                         bundleID: primary.bundleID, identity: primary.identity, bundleRevision: primary.bundleRevision,
                         version: primary.bundleRevision.displayVersion, compatibility: primary.compatibility, size: primary.size,
                         primaryLastOpened: primary.lastOpened, isSystem: isSystem, isAppStore: primary.isAppStore,
                         copies: Array(included.dropFirst()), dependencies: files, removalTarget: target)
    }
}

struct AppBundleCopy: Hashable {
    let name: String
    let originalName: String
    let path: URL
    let bundleID: String
    let identity: FileIdentity
    let bundleRevision: AppBundleRevision
    let size: Int64
    let lastOpened: Date?
    let compatibility: ApplicationCompatibility
    let isAppStore: Bool
    let removable: Bool

    var searchableNames: [String] {
        [name, originalName, path.deletingPathExtension().lastPathComponent]
    }

    func matchesName(_ query: String) -> Bool {
        searchableNames.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct AppBundleRevision: Hashable, Sendable {
    let identifier: String
    let shortVersion: String?
    let buildVersion: String?

    var displayVersion: String { shortVersion ?? buildVersion ?? "" }

    init(info: [String: Any]) {
        identifier = (info["CFBundleIdentifier"] as? String ?? "").lowercased()
        shortVersion = info["CFBundleShortVersionString"] as? String
        buildVersion = info["CFBundleVersion"] as? String
    }
}

struct AppInstallation: Hashable, Sendable {
    let target: RemovalTarget
    let revision: AppBundleRevision

    var url: URL { target.url }

    init(target: RemovalTarget, revision: AppBundleRevision) {
        self.target = target
        self.revision = revision
    }

    init?(at url: URL) {
        guard let target = RemovalTarget(url), target.identity.isDirectory,
              let revision = Self.bundleRevision(at: url), !revision.identifier.isEmpty, target.isCurrent else { return nil }
        self.init(target: target, revision: revision)
    }

    var isCurrent: Bool {
        target.isCurrent && Self.bundleRevision(at: url) == revision && target.isCurrent
    }

    private static func bundleRevision(at url: URL) -> AppBundleRevision? {
        guard let info = Scanner.shared.bundleInfo(at: url),
              (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL" else { return nil }
        return AppBundleRevision(info: info)
    }
}

private extension AppInstallation {
    func matches(afterRemoving removed: Set<FileIdentity> = []) -> Bool {
        if removed.contains(target.identity) {
            return !FileManager.default.fileExists(atPath: target.url.path)
        }
        return isCurrent
    }
}

enum AppRemovalCheck: Equatable {
    case none, some, all

    var symbol: String {
        switch self {
        case .none: return "square"
        case .some: return "minus.square.fill"
        case .all: return "checkmark.square.fill"
        }
    }

    var title: String {
        switch self {
        case .none: return "未选中"
        case .some: return "部分选中"
        case .all: return "已选中"
        }
    }
}

private struct AppProductVersion: Hashable {
    let bundleID: String
    let version: String
}

struct DepRecord: Identifiable, Hashable {
    let id: String
    let name: String
    let path: URL
    var kind: String
    var size: Int64
    var isDirectory: Bool
    let counts: FileCounts
    var selectable = true
    var ownedLock: ProcessOwnedLock? = nil
    var helperIdentifiers: Set<String> = []
    var dockItem: DockItem? = nil
    var remainsOrigin: RemainsOrigin? = nil
    var removalTarget: RemovalTarget? = nil
    var finderAlias: FinderAlias? = nil

    func matchesRemovalPath(_ previous: Self) -> Bool {
        if let dockItem { return dockItem == previous.dockItem }
        guard let removalTarget else { return false }
        return removalTarget == previous.removalTarget && finderAlias == previous.finderAlias
    }
}

private struct RemovalPreviewItem {
    enum Owner {
        case remainingFile(String)
        case shortPreference(identifier: String, sourceDomain: String)
        case registeredApplications(Set<String>)
        case sharedApplicationFiles(knownPaths: [String: [URL]], helpers: Set<String>)

        var isInstalled: Bool {
            switch self {
            case .remainingFile(let id): return Scanner.shared.registeredApplicationOwnsService(id)
            case .shortPreference(let identifier, let sourceDomain):
                return Scanner.shared.registeredApplicationOwnsShortPreference(identifier, sourceDomain: sourceDomain)
            case .registeredApplications(let ids):
                return ids.contains(where: Scanner.shared.hasRegisteredApplication(withIdentifier:))
            case .sharedApplicationFiles(let pathsByIdentifier, let helpers):
                return pathsByIdentifier.contains {
                    Scanner.shared.hasInstalledCopy(withIdentifier: $0.key, knownAt: $0.value)
                } ||
                    helpers.contains(where: Scanner.shared.hasRegisteredApplication(withIdentifier:))
            }
        }

        func waitsForRetry(in paths: Set<URL>) -> Bool {
            guard case .sharedApplicationFiles(let pathsByIdentifier, _) = self else { return false }
            return pathsByIdentifier.values.contains { !paths.isDisjoint(with: $0) }
        }
    }

    let path: URL
    let size: Int64
    var itemCount = 1
    var ownedLock: ProcessOwnedLock? = nil
    var dockItem: DockItem? = nil
    var remainsSource: String? = nil
    var owner: Owner? = nil
    var scannedTarget: RemovalTarget? = nil
    var applications: [AppInstallation] = []
    var finderAlias: FinderAlias? = nil
    var removesAliasApplication = false
    var legacySafari: LegacySafariRemoval? = nil

    var applicationBundle: AppInstallation? {
        guard let scannedTarget else { return nil }
        return applications.first { $0.target == scannedTarget }
    }

    var associatedApplicationIDs: Set<String> {
        guard applicationBundle == nil, case .registeredApplications? = owner else { return [] }
        return Set(applications.map(\.revision.identifier)).subtracting([""])
    }
}

struct FileRemovalFailure: Identifiable {
    let id = UUID()
    let url: URL
    let message: String
}

struct RemovalProgress {
    let total: Int
    var processed = 0
    var currentPath: String?
    var stopRequested = false
}

private enum FileRemovalResult: Sendable {
    case removed(trashed: RemovalTarget?)
    case failed(String, retryable: Bool)
}

private struct LegacySafariRemovalBatch {
    var registry: LegacySafariRegistry
    var pendingFiles: [LegacySafariRemoval: Set<URL>]

    var ready: [LegacySafariRemoval] {
        pendingFiles.compactMap { $0.value.isEmpty ? $0.key : nil }
            .sorted { $0.archive.url.path < $1.archive.url.path }
    }
}

private struct RemovalBatch {
    let id = UUID()
    let date = Date()
    let fileCount: Int
    let dockCount: Int
    let permanent: Bool
    var removedFiles = 0
    var removedDockIcons = 0
    var removedApplications = Set<FileIdentity>()
    var legacySafari: LegacySafariRemovalBatch? = nil
    var notices: [String] = []
    var historyWriteError: String?
    var stopped = false

    var summary: String {
        var lines: [String] = []
        if stopped { lines.append("已停止移除。") }
        if fileCount > 0 {
            lines.append(permanent ? "已永久删除 \(removedFiles) / \(fileCount) 项。"
                                   : "已将 \(removedFiles) / \(fileCount) 项移到废纸篓。")
        }
        if dockCount > 0 { lines.append("已从 Dock 移除 \(removedDockIcons) / \(dockCount) 个图标。") }
        lines += notices
        if let historyWriteError { lines.append(historyWriteError) }
        return lines.joined(separator: "\n")
    }
}

private struct RestoreBatch {
    let total: Int
    var recovered = 0
    var historyWriteError: String?
    var dockNotice: String?
    var stopped = false

    var summary: String {
        [stopped ? "已停止恢复。" : nil, "已恢复 \(recovered) / \(total) 项。", historyWriteError, dockNotice]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

enum ExtensionKind: String, CaseIterable, Identifiable {
    case installer = "安装文件"
    case browser = "网页浏览器扩展"
    case screenSaver = "屏幕保护程序"
    case preferencePane = "设置面板"
    case internetPlugin = "Internet 插件"
    case widget = "小组件"
    case quickLook = "快速查看"
    case spotlight = "Spotlight"
    var id: String { rawValue }
}

struct ExtensionRecord: Identifiable, Hashable {
    struct PreferencePane: Hashable {
        let target: RemovalTarget
    }

    struct Browser: Hashable {
        enum Product: String {
            case chrome = "Google Chrome"
            case firefox = "Firefox"
            case opera = "Opera"
            case safari = "Safari"

            var bundleID: String {
                switch self {
                case .chrome: return "com.google.Chrome"
                case .firefox: return "org.mozilla.firefox"
                case .opera: return "com.operasoftware.Opera"
                case .safari: return "com.apple.Safari"
                }
            }
        }

        let product: Product
        let context: String
        var page: URL? = nil
        var enabled: Bool? = nil
        var containingApp: URL? = nil
        var profile: RemovalTarget? = nil

        var isLegacySafariArchive: Bool { product == .safari && containingApp == nil }
    }

    var id: String { path.path }
    let name: String
    let path: URL
    let kind: ExtensionKind
    let size: Int64
    var browser: Browser? = nil
    var localEnabled: Bool? = nil
    var preferencePane: PreferencePane? = nil
    var removable = false
    var removalTarget: RemovalTarget? = nil
    var legacySafariRemoval: LegacySafariRemoval? = nil

    var displayName: String { browser.map { "\($0.product.rawValue) - \(name)" } ?? name }

    /// The reference tracker groups extension identities by category and
    /// compares `<group>:<path>`. Keep the same shape so an item that moves
    /// between categories is treated as a new item, while a browser
    /// extension in another profile stays a separate identity.
    var trackingGroup: String {
        switch kind {
        case .installer: return "inst"
        case .browser: return "9bp"
        case .screenSaver: return "5ss"
        case .preferencePane: return "6pp"
        case .internetPlugin: return "3ip"
        case .widget: return "4w"
        case .quickLook: return "ql"
        case .spotlight: return "sp"
        }
    }

    var trackingKey: String { ExtensionTrackingKey.make(group: trackingGroup, path: path.path) }
}

enum Tab: String, CaseIterable, Identifiable {
    case applications = "应用程序"
    case remains = "残留文件"
    case updates = "更新"
    case startup = "启动程序"
    case network = "网络访问"
    case extensions = "扩展"
    case openWith = "打开方式"
    case history = "移除历史"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .applications: return "square.grid.2x2.fill"
        case .remains: return "doc.on.doc.fill"
        case .updates: return "arrow.triangle.2.circlepath"
        case .startup: return "power"
        case .network: return "network"
        case .extensions: return "puzzlepiece.extension.fill"
        case .openWith: return "macwindow.on.rectangle"
        case .history: return "clock.arrow.circlepath"
        }
    }
    var subtitle: String {
        switch self {
        case .applications: return "应用与关联文件"
        case .remains: return "卸载后遗留的文件"
        case .updates: return "让应用保持最新"
        case .startup: return "管理登录与启动项目"
        case .network: return "查看应用的收发流量"
        case .extensions: return "系统与浏览器扩展"
        case .openWith: return "选择默认打开方式"
        case .history: return "查看移除及恢复记录"
        }
    }
}

enum SortMode: String, CaseIterable, Identifiable {
    case nameAsc = "名称：A 到 Z"
    case nameDesc = "名称：Z 到 A"
    case sizeDesc = "大小：从最大到最小"
    case sizeAsc = "大小：从最小到最大"
    case dateDesc = "日期：从最新到最旧"
    case dateAsc = "日期：从最旧到最新"
    case unverifiedFirst = "App验证：未验证优先"
    case verifiedFirst = "App验证：已验证优先"
    case mostPermissions = "权限：最多优先"
    case fewestPermissions = "权限：最少优先"
    var id: String { rawValue }

    var metric: ApplicationSortMetric? {
        switch self {
        case .mostPermissions, .fewestPermissions: return .permissions
        case .unverifiedFirst, .verifiedFirst: return .verification
        default: return nil
        }
    }

    var highestRankFirst: Bool { self == .mostPermissions || self == .unverifiedFirst }
}

enum AppsFilter: String, CaseIterable, Identifiable {
    case thirdParty = "第三方应用"
    case all = "所有应用程序"
    case incompatible = "不兼容的应用程序"
    case selected = "已选应用程序"
    case unused = "长期未使用的应用程序"
    var id: String { rawValue }
}

// MARK: - Scanner

final class Scanner {
    static let shared = Scanner()
    static let feishuBundleID = "com.electron.lark"
    private static let feishuProcessSupportPaths = [
        "Library/Application Support/LarkShell/first_party_sets.db",
        "Library/Application Support/LarkShell/first_party_sets.db-journal",
        "Library/Application Support/LarkShell/segmentation_platform",
    ]
    private static let appMetadataKeys = [
        "kMDItemLogicalSize", kMDItemLastUsedDate as String, kMDItemVersion as String, kMDItemCFBundleIdentifier as String,
    ]
    private static let nonInstallationFolders: Set<String> = [
        ".Trash", ".Trashes", "AppTranslocation", "Backups.backupdb",
    ]
    private static let containingPackages: Set<String> = [
        "app", "framework", "bundle", "xpc", "appex", "plugin", "saver", "prefpane", "systemextension",
    ]
    private let fm = FileManager.default
    private let serviceRoots: [(String, String)] = [
        ("~/Library/Application Support", "应用程序支持"),
        ("~/Library/Application Support/CrashReporter", "崩溃报告"),
        ("~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments", "最近使用的文稿"),
        ("~/Library/Caches", "缓存"),
        ("~/Library/Preferences", "偏好设置"),
        ("~/Library/Preferences/ByHost", "偏好设置"),
        ("~/Library/Containers", "沙盒容器"),
        ("~/Library/Saved Application State", "窗口状态"),
        ("~/Library/Cookies", "Cookie"),
        ("~/Library/HTTPStorages", "网络存储"),
        ("~/Library/WebKit", "网页存储"),
        ("~/Library/Logs", "日志"),
        ("~/Library/Application Scripts", "应用脚本"),
        ("~/Library/LaunchAgents", "启动项"),
        ("~/Library/LaunchDaemons", "启动项"),
        ("/Library/LaunchAgents", "启动项"),
        ("/Library/LaunchDaemons", "启动项"),
    ]

    static func isFeishuProcessSupport(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return feishuProcessSupportPaths.contains { home.appendingPathComponent($0).path == url.path }
    }

    func applications(extraLocations: [String] = [], dock: DockPreferences = .standard,
                      onScanError: ((URL, Error) -> Void)? = nil,
                      onBrokenAliases: (([DepRecord]) -> Void)? = nil) -> [AppRecord] {
        var discovered: [AppRecord] = []
        var seen = Set<String>()
        var candidates: [URL] = []
        let home = fm.homeDirectoryForCurrentUser
        var aliases: [FinderAlias] = []
        var knownAliasPaths: Set<String> = []
        func recordAlias(_ file: URL, _ resolution: FinderAlias.Resolution) {
            guard let alias = FinderAlias(at: file, resolution: resolution),
                  knownAliasPaths.insert(alias.file.url.path).inserted else { return }
            aliases.append(alias)
        }
        for folder in OrganizerScanLocations.builtIn + OrganizerScanLocations.automaticAppRoots {
            candidates += bundleCandidates(in: OrganizerScanLocations.expand(folder), extensions: ["app"], depth: 3,
                                           appLinks: true, onScanError: onScanError, onAlias: recordAlias)
        }
        for folder in extraLocations {
            candidates += bundleCandidates(in: folder, extensions: ["app"], appLinks: true,
                                           onScanError: onScanError, onAlias: recordAlias)
        }
        scanDesktopAliases(in: home, onScanError: onScanError, found: recordAlias)
        let indexRoots = OrganizerScanLocations.applicationIndexRoots.map {
            URL(fileURLWithPath: OrganizerScanLocations.expand($0), isDirectory: true)
        }
        let indexPrefixes = indexRoots.map { $0.path + "/" }
        candidates += indexedPaths("kMDItemFSName == '*.app'c", in: indexRoots).filter { url in
            guard isIndependentApplication(url), indexPrefixes.contains(where: { url.path.hasPrefix($0) }),
                  let info = bundleInfo(at: url) else { return false }
            return (info["LSUIElement"] as? Bool) != true
        }
        candidates += NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy != .prohibited, let path = app.bundleURL,
                  isLocalInstallation(path, home: home) else { return nil }
            return path
        }
        for target in candidates {
            let url = target.resolvingSymlinksInPath()
            guard isIndependentApplication(url), !isOnReadOnlyMountedVolume(url),
                  seen.insert(url.path).inserted, let app = application(at: url) else { continue }
            discovered.append(app)
        }
        let registeredIDs = Set(discovered.filter { !$0.isSystem && !$0.bundleID.isEmpty }.map(\.bundleID))
        for id in registeredIDs.sorted() {
            for path in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id) where isLocalInstallation(path, home: home) {
                let url = path.resolvingSymlinksInPath()
                guard !seen.contains(url.path), let app = application(at: url),
                      app.bundleID.caseInsensitiveCompare(id) == .orderedSame else { continue }
                seen.insert(url.path)
                discovered.append(app)
            }
        }
        let flaggedPaths = ApplicationCompatibility.registeredIncompatibilities()
        for index in discovered.indices where flaggedPaths.contains(discovered[index].path.path) {
            discovered[index].compatibility.insert(.launchServicesFlag)
        }
        var result: [AppRecord] = []
        var primary = [AppProductVersion: Int]()
        for app in discovered {
            if !app.protected && !app.bundleID.isEmpty && !app.version.isEmpty {
                let key = AppProductVersion(bundleID: app.bundleID.lowercased(), version: app.version)
                if let first = primary[key] {
                    result[first].copies.append(app.primaryInstallation)
                    continue
                }
                primary[key] = result.count
            }
            result.append(app)
        }
        let bundleIDs = Set(result.map { $0.bundleID.lowercased() })
        let serviceFiles = indexServiceFiles(onScanError: onScanError)
        let dockPaths = dock.applicationPaths()
        let groupRoot = home.appendingPathComponent("Library/Group Containers", isDirectory: true)
        let receipts = PackageReceiptInventory()
        let systemExtensions = SystemExtensionInventory.deployments()
        var aliasesByApp: [String: [FinderAlias]] = [:]
        var brokenAliases: [DepRecord] = []
        for alias in aliases {
            if let app = alias.application {
                aliasesByApp[app.url.path, default: []].append(alias)
            } else if onBrokenAliases != nil, var file = aliasDependency(alias, kind: "损坏的别名") {
                let date = try? alias.file.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                file.remainsOrigin = RemainsOrigin(identifier: RemainsOrigin.brokenAliases, modified: date)
                brokenAliases.append(file)
            }
        }
        onBrokenAliases?(brokenAliases)
        for index in result.indices {
            let app = result[index]
            let helpers = embeddedIdentifiers(of: app).subtracting(bundleIDs)
            let copies = app.copies.map(copyDependency(for:))
            let serviceDependencies = dependencies(for: app, helperIDs: helpers, serviceFiles: serviceFiles)
            let sharedData = SharedApplicationData.scan(in: app.path, bundleIdentifier: app.bundleID)
                .compactMap { serviceFile($0.path, kind: $0.kind, selectable: false) }
            let privilegedPaths = app.isSystem ? [] : PrivilegedHelperInventory.scan(in: app.path, bundleIdentifier: app.bundleID)
            let privilegedFiles = privilegedPaths.compactMap { url -> DepRecord? in
                guard !serviceDependencies.contains(where: { $0.path.path == url.path }) else { return nil }
                let kind = url.deletingLastPathComponent().path == PrivilegedHelperInventory.daemonDirectory.path
                    ? "启动项" : "应用程序支持"
                return serviceFile(url, kind: kind, selectable: false)
            }
            let receiptURLs = app.isSystem ? [] : app.installations.flatMap { installation in
                receipts.receipts(forApplicationAt: installation.path, bundleIdentifier: app.bundleID).flatMap(\.fileURLs)
            }
            let receiptFiles = Set(receiptURLs).sorted { $0.path < $1.path }
                .compactMap { serviceFile($0, kind: "安装收据", selectable: false) }
            let deployedExtensions = SystemExtensionInventory.deployments(
                for: app.installations.map(\.path), bundleIdentifier: app.bundleID, from: systemExtensions
            ).compactMap { serviceFile($0.path, kind: SystemExtensionInventory.dependencyKind,
                                      selectable: false, name: $0.title) }
            let appAliases = app.installations.flatMap { installation in
                (aliasesByApp[installation.path.path] ?? []).compactMap { alias -> DepRecord? in
                    guard alias.application?.target.identity == installation.identity,
                          alias.application?.revision == installation.bundleRevision else { return nil }
                    return aliasDependency(alias, kind: "别名")
                }
            }
            let items = copies + appAliases + serviceDependencies
                + groupContainerDependencies(for: app, in: groupRoot, excluding: serviceDependencies)
                + sharedData + privilegedFiles + receiptFiles + deployedExtensions
                + app.installations.flatMap { installation in
                    dockDependencies(named: installation.name, installations: [installation.path], paths: dockPaths)
                }
            result[index].dependencies = items
        }
        result = combinedApplicationVersions(result)
        let claims = result.reduce(into: [String: Int]()) { counts, app in
            for item in app.dependencies { counts[item.id, default: 0] += 1 }
        }
        for index in result.indices {
            for item in result[index].dependencies.indices {
                let id = result[index].dependencies[item].id
                if claims[id, default: 0] > 1 {
                    result[index].dependencies[item].selectable = false
                }
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func copyDependency(for copy: AppBundleCopy) -> DepRecord {
        DepRecord(id: copy.path.path, name: copy.name, path: copy.path,
                  kind: "应用程序副本", size: copy.size, isDirectory: true,
                  counts: FileCounts(folders: 1), selectable: copy.removable,
                  removalTarget: RemovalTarget(copy.path).flatMap { $0.identity == copy.identity ? $0 : nil })
    }

    private func combinedApplicationVersions(_ apps: [AppRecord]) -> [AppRecord] {
        let products = Dictionary(grouping: apps.filter { !$0.protected && !$0.bundleID.isEmpty }) {
            $0.bundleID.lowercased()
        }
        var represented = Set<String>()
        return apps.compactMap { app in
            let id = app.bundleID.lowercased()
            guard !app.protected, let editions = products[id], editions.count > 1 else { return app }
            guard represented.insert(id).inserted else { return nil }
            let ranked = editions.sorted { Self.prefersApplicationVersion($0.version, over: $1.version) }
            guard var primary = ranked.first else { return app }
            let installations = ranked.flatMap(\.installations)
            primary.copies = Array(installations.dropFirst())
            let paths = Set(installations.map { $0.path.path })
            var services: [DepRecord] = []
            var serviceIndex: [String: Int] = [:]
            for file in ranked.flatMap(\.dependencies) where file.dockItem != nil || !paths.contains(file.path.path) {
                if let index = serviceIndex[file.id] {
                    let previous = services[index]
                    services[index].selectable = previous.selectable && file.selectable &&
                        previous.removalTarget == file.removalTarget && previous.finderAlias == file.finderAlias &&
                        previous.ownedLock == file.ownedLock
                    services[index].helperIdentifiers.formUnion(file.helperIdentifiers)
                } else {
                    serviceIndex[file.id] = services.count
                    services.append(file)
                }
            }
            primary.dependencies = primary.copies.map(copyDependency(for:)) + services
            return primary
        }
    }

    private static func prefersApplicationVersion(_ lhs: String, over rhs: String) -> Bool {
        switch (UpdateVersion(lhs), UpdateVersion(rhs)) {
        case let (left?, right?): return left > right
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs.localizedStandardCompare(rhs) == .orderedDescending
        }
    }

    private static func isNonInstallationFolder(_ component: String) -> Bool {
        nonInstallationFolders.contains(component) || component.contains(".timemachine")
    }

    private func isIndependentApplication(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "app" && !url.pathComponents.dropLast().contains { component in
            Self.isNonInstallationFolder(component) ||
                Self.containingPackages.contains((component as NSString).pathExtension.lowercased())
        }
    }

    private func isOnReadOnlyMountedVolume(_ url: URL) -> Bool {
        url.path.hasPrefix("/Volumes/") && (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }

    private func isLocalInstallation(_ path: URL, home: URL) -> Bool {
        let url = path.resolvingSymlinksInPath()
        return isIndependentApplication(url) &&
            (url.path.hasPrefix(home.path + "/") || url.path.hasPrefix("/Applications/"))
    }

    func bundleInfo(at url: URL) -> [String: Any]? {
        NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    func application(at url: URL) -> AppRecord? {
        guard url.pathExtension.lowercased() == "app", let identity = FileIdentity(url), identity.isDirectory,
              let info = bundleInfo(at: url),
              (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL" else { return nil }
        let bundleID = info["CFBundleIdentifier"] as? String ?? ""
        let stem = url.deletingPathExtension().lastPathComponent
        let originalName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? stem
        let name = localizedAppName(url) ?? stem
        let revision = AppBundleRevision(info: info)
        let version = revision.displayVersion
        let metadata = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL)
        let indexed = metadata.flatMap { MDItemCopyAttributes($0, Self.appMetadataKeys as CFArray) as? [String: Any] } ?? [:]
        return AppRecord(id: url.path, name: name, originalName: originalName, path: url, bundleID: bundleID,
                         identity: identity, bundleRevision: revision, version: version, compatibility: .inspectExecutable(at: url),
                         size: bundleSize(at: url, indexed: indexed, bundleInfo: info),
                         primaryLastOpened: indexed[kMDItemLastUsedDate as String] as? Date,
                         isSystem: url.path.hasPrefix("/System/"), isAppStore: fm.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path),
                         dependencies: [], removalTarget: RemovalTarget(url).flatMap { $0.identity == identity ? $0 : nil })
    }

    private func bundleSize(at url: URL, indexed: [String: Any], bundleInfo: [String: Any]) -> Int64 {
        guard let size = indexed["kMDItemLogicalSize"] as? NSNumber, size.int64Value > 1 else { return allocatedSize(url) }

        if let indexedID = indexed[kMDItemCFBundleIdentifier as String] as? String, !indexedID.isEmpty,
           let bundleID = bundleInfo["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
           indexedID.caseInsensitiveCompare(bundleID) != .orderedSame { return allocatedSize(url) }

        if let value = indexed[kMDItemVersion as String] as? String {
            let indexedVersion = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let bundleVersions = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap {
                (bundleInfo[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            if !indexedVersion.isEmpty, !bundleVersions.isEmpty,
               !bundleVersions.contains(where: { $0.caseInsensitiveCompare(indexedVersion) == .orderedSame }) {
                return allocatedSize(url)
            }
        }

        guard let executable = Bundle(url: url)?.executableURL, executable.path.hasPrefix(url.path + "/"),
              FileIdentity.hasDirectPath(executable),
              let disk = try? executable.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              disk.isRegularFile == true, let executableSize = disk.fileSize else { return size.int64Value }
        // Spotlight can retain a bundle size smaller than its current executable.
        return size.int64Value < Int64(executableSize) ? allocatedSize(url) : size.int64Value
    }

    func removalReview(for inputs: [AppRemovalReview.Input], origin: AppRemovalReview.Origin,
                       installed: [AppRecord], dock: DockPreferences = .standard) -> AppRemovalReview {
        let selected = Set(inputs.map { $0.target.identity })
        let selectedPaths = Set(inputs.map { $0.target.url.path })
        let remaining = installed.filter { record in
            let copies = record.installations
            if origin == .reset && copies.contains(where: { selected.contains($0.identity) }) { return false }
            return copies.contains { !selected.contains($0.identity) && FileIdentity($0.path) == $0.identity }
        }
        let remainingIDs = Set(remaining.map { $0.bundleID.lowercased() })
        let claimedPaths = Set(remaining.flatMap(\.dependencies).map(\.id))
        var serviceFiles: ServiceFileIndex?
        let dockPaths = origin == .reset ? [] : dock.applicationPaths()
        let droppedAliases = origin == .drop ? aliasesForDroppedApps(selected, installed: installed) : [:]
        let groups = inputs.compactMap { input -> AppRemovalReview.Group? in
            guard input.target.isCurrent,
                  let app = application(at: input.target.url), !app.protected, app.identity == input.target.identity else { return nil }
            var items: [AppRemovalReview.Item] = []
            if origin == .drop {
                items.append(.init(target: .file(input.target), name: app.name, kind: "应用程序", size: app.size, itemCount: 1))
                for file in droppedAliases[input.target.identity] ?? [] {
                    guard let alias = file.finderAlias, alias.matches() else { continue }
                    items.append(.init(target: .file(alias.file), name: file.name, kind: file.kind, size: file.size,
                                       itemCount: 1, finderAlias: alias))
                }
            }
            let id = app.bundleID.lowercased()
            let hasSurvivingCopy = remainingIDs.contains(id) ||
                ((origin == .trash || origin == .drop) && hasRegisteredApplication(withIdentifier: id, excluding: selectedPaths))
            if !hasSurvivingCopy && !id.isEmpty {
                let helpers = embeddedIdentifiers(of: app).subtracting(remainingIDs)
                let index = serviceFiles ?? indexServiceFiles()
                serviceFiles = index
                for file in dependencies(for: app, helperIDs: helpers, serviceFiles: index)
                    where file.selectable && !claimedPaths.contains(file.id) {
                    if origin == .reset && !AppRemovalReview.resetKinds.contains(file.kind) { continue }
                    if let target = file.removalTarget, target.isCurrent {
                        items.append(.init(target: .file(target), name: file.name, kind: file.kind,
                                           size: file.size, itemCount: file.counts.total, ownedLock: file.ownedLock,
                                           helperIdentifiers: file.helperIdentifiers))
                    }
                }
            }
            for file in dockDependencies(named: app.name, installations: [input.original ?? app.path], paths: dockPaths)
                where !claimedPaths.contains(file.id) {
                if let item = file.dockItem {
                    items.append(.init(target: .dock(item), name: file.name, kind: file.kind, size: 0, itemCount: 1))
                }
            }
            return .init(app: app, input: input, items: items)
        }
        return AppRemovalReview(origin: origin, groups: groups)
    }

    private func aliasesForDroppedApps(_ targets: Set<FileIdentity>, installed: [AppRecord]) -> [FileIdentity: [DepRecord]] {
        var aliases = installed.flatMap(\.dependencies).filter { file in
            guard let app = file.finderAlias?.application else { return false }
            return targets.contains(app.target.identity)
        }
        var knownPaths = Set(aliases.map(\.id))
        scanDesktopAliases(in: fm.homeDirectoryForCurrentUser) { file, resolution in
            guard let alias = FinderAlias(at: file, resolution: resolution), !knownPaths.contains(alias.file.url.path),
                  let app = alias.application, targets.contains(app.target.identity),
                  let item = aliasDependency(alias, kind: "别名") else { return }
            knownPaths.insert(item.id)
            aliases.append(item)
        }
        var result: [FileIdentity: [DepRecord]] = [:]
        for file in aliases {
            guard let app = file.finderAlias?.application else { continue }
            result[app.target.identity, default: []].append(file)
        }
        return result
    }

    private func dockDependencies(named name: String, installations: [URL], paths: Set<String>) -> [DepRecord] {
        installations.compactMap { url in
            guard paths.contains(url.path) else { return nil }
            let item = DockItem(url: url, name: name)
            return DepRecord(id: item.id, name: name, path: url, kind: "Dock 图标", size: 0, isDirectory: false,
                             counts: FileCounts(files: 1), dockItem: item)
        }
    }

    private func bundleCandidates(in folder: String, extensions: Set<String>, depth: Int? = nil,
                                  appLinks: Bool = false, onScanError: ((URL, Error) -> Void)? = nil,
                                  onAlias: ((URL, FinderAlias.Resolution) -> Void)? = nil) -> [URL] {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        var keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        if appLinks { keys.insert(.isAliasFileKey) }
        guard !appLinks || !isOnReadOnlyMountedVolume(root.resolvingSymlinksInPath()),
              let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                       errorHandler: scanErrorHandler(onScanError)) else { return [] }
        var bundles: [URL] = []
        for case let url as URL in files {
            if appLinks && Self.isNonInstallationFolder(url.lastPathComponent) {
                files.skipDescendants()
                continue
            }
            if let depth, files.level >= depth { files.skipDescendants() }
            let matchesExtension = extensions.contains(url.pathExtension.lowercased())
            guard (appLinks || matchesExtension),
                  let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true || (appLinks && values.isAliasFile == true) {
                if appLinks {
                    let resolution = FinderAlias.resolve(url)
                    onAlias?(url, resolution)
                    if let target = resolution.resolvedURL, isIndependentApplication(target) { bundles.append(target) }
                }
                continue
            }
            guard matchesExtension, values.isDirectory == true else { continue }
            files.skipDescendants()
            bundles.append(url)
        }
        return bundles
    }

    func scanDirectoryContents(at url: URL, keys: [URLResourceKey]? = nil,
                               options: FileManager.DirectoryEnumerationOptions = [],
                               onScanError: ((URL, Error) -> Void)?) -> [URL]? {
        do { return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: options) }
        catch {
            onScanError?(url, error)
            return nil
        }
    }

    func scanErrorHandler(_ report: ((URL, Error) -> Void)?) -> ((URL, Error) -> Bool)? {
        report.map { report in
            { url, error in
                report(url, error)
                return true
            }
        }
    }

    private func scanDesktopAliases(in home: URL, onScanError: ((URL, Error) -> Void)? = nil,
                                    found: (URL, FinderAlias.Resolution) -> Void) {
        let desktop = home.appendingPathComponent("Desktop", isDirectory: true).resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.isAliasFileKey, .isSymbolicLinkKey]
        guard let files = scanDirectoryContents(at: desktop, keys: Array(keys), options: .skipsHiddenFiles,
                                                onScanError: onScanError) else { return }
        for file in files {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isAliasFile == true || values.isSymbolicLink == true else { continue }
            found(file, FinderAlias.resolve(file))
        }
    }

    private func aliasDependency(_ alias: FinderAlias, kind: String) -> DepRecord? {
        if let destination = alias.file.identity.symbolicLinkDestination {
            let url = alias.file.url
            return DepRecord(id: url.path, name: url.lastPathComponent, path: url, kind: kind,
                             size: Int64(destination.count), isDirectory: false, counts: FileCounts(files: 1),
                             removalTarget: alias.file, finderAlias: alias)
        }
        guard var item = serviceFile(alias.file.url, kind: kind), item.removalTarget == alias.file else { return nil }
        item.finderAlias = alias
        return item
    }

    private func indexedPaths(_ query: String, in roots: [URL]) -> [URL] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-0"] + roots.flatMap { ["-onlyin", $0.path] } + [query]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return data.split(separator: 0).compactMap {
            String(data: $0, encoding: .utf8).map { URL(fileURLWithPath: $0) }
        }
    }

    func localizedAppName(_ app: URL, keys: [String] = ["CFBundleDisplayName", "CFBundleName"]) -> String? {
        BundleInfoLocalization(app: app).string(for: keys)
    }

    func allocatedSize(_ url: URL) -> Int64 {
        FileMeasurement.read(at: url, using: fm).bytes
    }

    private func serviceIdentifier(_ file: URL, in root: URL) -> String? {
        let name = file.lastPathComponent.lowercased()
        let stem = file.deletingPathExtension().lastPathComponent.lowercased()
        let ext = file.pathExtension.lowercased()
        switch root.lastPathComponent {
        case "Preferences", "LaunchAgents", "LaunchDaemons":
            return ext == "plist" ? stem : nil
        case "ByHost":
            guard ext == "plist", let dot = stem.lastIndex(of: "."),
                  UUID(uuidString: String(stem[stem.index(after: dot)...])) != nil else { return nil }
            let id = String(stem[..<dot])
            return id.hasSuffix(".shipit") ? String(id.dropLast(7)) : id
        case "Saved Application State":
            return ext == "savedstate" ? stem : nil
        case "Cookies", "HTTPStorages":
            return ext == "binarycookies" ? stem : name
        case "com.apple.LSSharedFileList.ApplicationRecentDocuments":
            return ["sfl", "sfl2", "sfl3", "sfl4"].contains(ext) ? stem : nil
        case "X" where root.path.hasPrefix("/private/var/folders/"):
            let suffix = ".code_sign_clone"
            return name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : nil
        case let folder where (folder == "C" || folder == "T") && root.path.hasPrefix("/private/var/folders/"):
            let prefixes = ["com.apple.webkit.networking+", "com.apple.webkit.webcontent+", "com.apple.webkit.gpu+"]
            if let prefix = prefixes.first(where: { name.hasPrefix($0) }) {
                return String(name.dropFirst(prefix.count))
            }
            return name
        default:
            return name
        }
    }

    private func darwinServiceRoots() -> [(String, String)] {
        let paths: [(String, String)] = [("DARWIN_USER_CACHE_DIR", "系统缓存"), ("DARWIN_USER_TEMP_DIR", "临时文件")].compactMap { key, kind in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/getconf")
            process.arguments = [key]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let raw = String(data: data, encoding: .utf8) else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let canonical = value.withCString({ realpath($0, nil) }) else { return nil }
            defer { free(canonical) }
            let path = String(cString: canonical)
            return path.hasPrefix("/private/var/folders/") ? (path, kind) : nil
        }
        guard let cache = paths.first(where: { $0.1 == "系统缓存" }) else { return paths }
        let sibling = URL(fileURLWithPath: cache.0, isDirectory: true).deletingLastPathComponent().appendingPathComponent("X")
        guard let values = try? sibling.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink == false else { return paths }
        return paths + [(sibling.path, "临时文件")]
    }

    private func embeddedIdentifiers(of app: AppRecord) -> Set<String> {
        let parent = app.bundleID.lowercased()
        let parts = parent.split(separator: ".")
        guard !app.isSystem, parts.count >= 3 else { return [] }
        let prefix = parts.prefix(2).joined(separator: ".") + "."
        let contents = app.path.appendingPathComponent("Contents")
        var ids: Set<String> = []
        let frameworkRoot = contents.appendingPathComponent("Frameworks")
        let frameworks = (try? fm.contentsOfDirectory(at: frameworkRoot, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        let frameworkHelpers = frameworks.filter {
            $0.pathExtension == "framework" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
        }.map { $0.appendingPathComponent("Versions/Current/Helpers") }
        let roots = [contents] + ["Frameworks", "Helpers", "Library/LoginItems", "MacOS", "PlugIns", "XPCServices"]
            .map { contents.appendingPathComponent($0) } + frameworkHelpers
        for root in roots {
            let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
            for child in children where ["app", "xpc", "appex"].contains(child.pathExtension) {
                guard (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      let info = NSDictionary(contentsOf: child.appendingPathComponent("Contents/Info.plist")),
                      let id = (info["CFBundleIdentifier"] as? String)?.lowercased(),
                      id != parent, id.hasPrefix(prefix) else { continue }
                ids.insert(id)
            }
        }
        ids.formUnion(EmbeddedHelperIdentifiers.scan(in: app.path, bundleIdentifier: app.bundleID))
        switch parent {
        case "com.sogou.inputmethod.sogou":
            ids.formUnion(["com.sogou.sogouinstaller", "com.sogou.pinyin", "sogouservices"])
        case "com.google.googleupdater":
            ids.formUnion(["com.google.googleupdater.wake", "com.google.keystone.agent"])
        case "com.metacubex.clashx.meta":
            ids.formUnion(["com.metacubex.clashx.proxyconfighelper", "com.metacubex.clashx.proxyconfighelper.meta"])
        case "com.docker.docker":
            ids.formUnion(["com.electron.dockerdesktop", "com.docker.helper", "group.com.docker"])
        default: break
        }
        return ids
    }

    private func serviceFile(_ url: URL, kind: String, selectable: Bool = true, name: String? = nil) -> DepRecord? {
        guard let values = try? url.resourceValues(forKeys: FileMeasurement.inventoryKeys),
              values.isSymbolicLink == false,
              values.isDirectory == true || values.isRegularFile == true else { return nil }
        let target = selectable ? RemovalTarget(url) : nil
        let measurement = FileMeasurement.read(at: url, using: fm, inventoryRoot: values)
        return DepRecord(id: url.path, name: name ?? url.lastPathComponent, path: url, kind: kind,
                         size: measurement.bytes, isDirectory: values.isDirectory == true,
                         counts: measurement.counts, selectable: target != nil, removalTarget: target)
    }

    private func groupContainerDependencies(for app: AppRecord, in root: URL, excluding existing: [DepRecord]) -> [DepRecord] {
        guard !app.isSystem, FileIdentity(root)?.isDirectory == true else { return [] }
        let knownPaths = Set(existing.map(\.id))
        let groups = Set(app.installations.flatMap { ApplicationInspection.declaredAppGroups(at: $0.path) })
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return groups.sorted().compactMap { group in
            let components = group.split(separator: ".", omittingEmptySubsequences: false)
            guard components.count >= 2, components.allSatisfy({ !$0.isEmpty }),
                  group.rangeOfCharacter(from: allowed.inverted) == nil else { return nil }
            let path = root.appendingPathComponent(group, isDirectory: true)
            guard !knownPaths.contains(path.path),
                  (try? path.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return serviceFile(path, kind: "共享容器", selectable: false)
        }
    }

    private func serviceFileCandidates(_ file: URL, in root: URL) -> [URL] {
        let sparkle = "org.sparkle-project.Sparkle"
        guard root.lastPathComponent == "Caches", fm.fileExists(atPath: file.appendingPathComponent(sparkle).path),
              let children = try? fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) else { return [file] }
        return children.filter { $0.lastPathComponent != sparkle }
    }

    private struct ServiceFileIndex {
        struct Entry {
            let file: URL
            let root: URL
            let kind: String
            let identifiers: [String]
        }

        private var entries: [Entry] = []
        private var byIdentifier: [String: [Int]] = [:]
        private var byAppName: [String: [Int]] = [:]

        mutating func add(_ entry: Entry, appName: String?) {
            let index = entries.count
            entries.append(entry)
            for id in entry.identifiers { byIdentifier[id, default: []].append(index) }
            if let appName { byAppName[appName, default: []].append(index) }
        }

        func matches(identifiers: Set<String>, appNames: Set<String>) -> [Entry] {
            var indexes = Set<Int>()
            for id in identifiers { indexes.formUnion(byIdentifier[id, default: []]) }
            for name in appNames { indexes.formUnion(byAppName[name, default: []]) }
            return indexes.sorted().map { entries[$0] }
        }
    }

    private func indexServiceFiles(onScanError: ((URL, Error) -> Void)? = nil) -> ServiceFileIndex {
        var index = ServiceFileIndex()
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        for (path, kind) in serviceRoots + darwinServiceRoots() {
            let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let isDarwinTemp = root.lastPathComponent == "T" && root.path.hasPrefix("/private/var/folders/")
            guard let children = scanDirectoryContents(at: root, keys: Array(keys), onScanError: onScanError) else { continue }
            for file in children {
                guard let values = try? file.resourceValues(forKeys: keys), values.isSymbolicLink == false else { continue }
                let id = serviceIdentifier(file, in: root)
                let temporaryID = isDarwinTemp && values.isRegularFile == true
                    ? temporaryPreferenceIdentifier(file)
                        ?? RemainsOrigin.temporaryFileIdentifier(file.lastPathComponent, acceptsUnprefixed: true) : nil
                let identifiers = [id, temporaryID == id ? nil : temporaryID].compactMap { $0 }
                let appName = serviceApplicationName(file, in: root)
                guard !identifiers.isEmpty || appName != nil else { continue }
                index.add(.init(file: file, root: root, kind: kind, identifiers: identifiers), appName: appName)
            }
        }
        return index
    }

    private func serviceApplicationName(_ file: URL, in root: URL) -> String? {
        switch root.lastPathComponent {
        case "CrashReporter":
            let stem = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension == "plist", let split = stem.lastIndex(of: "_"),
                  UUID(uuidString: String(stem[stem.index(after: split)...])) != nil else { return nil }
            return stem[..<split].lowercased()
        case "Application Support", "Logs", "Caches":
            return file.lastPathComponent.lowercased()
        default:
            return nil
        }
    }

    private func temporaryPreferenceIdentifier(_ file: URL) -> String? {
        guard file.pathExtension.lowercased() == "plist" else { return nil }
        let parts = file.deletingPathExtension().lastPathComponent.lowercased()
            .split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, UUID(uuidString: String(parts[0])) != nil, parts[1] == "tmp",
              RemainsOrigin.isServiceIdentifier(String(parts[2])) else { return nil }
        return String(parts[2])
    }

    private func dependencies(for app: AppRecord, helperIDs: Set<String>, serviceFiles: ServiceFileIndex) -> [DepRecord] {
        let bundleID = app.bundleID.lowercased()
        guard !bundleID.isEmpty else { return [] }
        let names = Set(app.installations.flatMap(\.searchableNames).map { $0.lowercased() })
        let matched = serviceFiles.matches(identifiers: helperIDs.union([bundleID]), appNames: names)
        let registeredHelpers = helperIDs.intersection(matched.flatMap(\.identifiers))
            .filter(hasRegisteredApplication(withIdentifier:))
        var items = matched.flatMap { entry -> [DepRecord] in
            let relatedHelpers = helperIDs.intersection(entry.identifiers)
            guard relatedHelpers.isDisjoint(with: registeredHelpers) else { return [] }
            let file = URL(fileURLWithPath: entry.file.path, isDirectory: entry.file.hasDirectoryPath)
            guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return [] }
            let selectable = entry.kind != "启动项" && entry.kind != "临时文件"
            return serviceFileCandidates(file, in: entry.root).compactMap { candidate in
                guard var item = serviceFile(candidate, kind: entry.kind, selectable: selectable) else { return nil }
                item.helperIdentifiers = relatedHelpers
                return item
            }
        }
        let productPaths: [String: [(String, String)]] = [
            "com.openai.codex": [("Library/Application Support/Codex", "应用程序支持"),
                                ("Library/Application Support/com.openai.codex.installer", "应用程序支持"),
                                ("Library/Application Support/Google/Chrome/NativeMessagingHosts/com.openai.codexextension.json", "应用程序支持")],
            "com.jlcodes.cockpit-tools": [(".cockpit_tools", "应用程序支持")],
            "com.ccswitch.desktop": [(".cc-switch", "应用程序支持")],
            "ai.storyteller.craft-anything": [("Library/Application Support/craft-anything", "应用程序支持")],
            "com.docker.docker": [(".docker", "应用程序支持"),
                                  ("Library/Application Support/Docker Desktop", "应用程序支持"),
                                  ("Library/Application Support/docker-secrets-engine", "应用程序支持"),
                                  ("Library/Group Containers/group.com.docker", "沙盒容器")],
            "com.google.chrome": [("Library/Application Support/Google/Chrome", "应用程序支持"),
                                  ("Library/Caches/Google/Chrome", "缓存"),
                                  ("Library/Google/GoogleSoftwareUpdate/Actives/com.google.Chrome", "应用程序支持")],
            "com.google.android.studio": [("Library/Android", "开发工具数据"), (".android", "开发工具数据")],
            Self.feishuBundleID: [("Library/Application Support/LarkShell/iron", "应用程序支持"),
                                  ("Library/Application Support/com.electron.lark.font_workaround", "应用程序支持")]
                + Self.feishuProcessSupportPaths.map { ($0, "应用程序支持") },
            "com.sogou.inputmethod.sogou": [("Library/Application Support/Sogou", "应用程序支持"), (".sogouinput", "应用程序支持")],
            "com.macpaw.zh.cleanmymac4": [("Library/Application Support/CleanMyMac-X Menu", "应用程序支持"),
                                         ("Library/Application Support/CleanMyMac X 菜单", "应用程序支持")],
        ]
        let home = fm.homeDirectoryForCurrentUser
        for (path, kind) in productPaths[bundleID, default: []] {
            let url = home.appendingPathComponent(path)
            if !items.contains(where: { $0.path == url }), let item = serviceFile(url, kind: kind) {
                items.append(item)
            }
        }
        if bundleID == "com.metacubex.clashx.meta" {
            let helper = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.metacubex.ClashX.ProxyConfigHelper")
            if let item = serviceFile(helper, kind: "应用程序支持", selectable: false) { items.append(item) }
        }
        if bundleID == Self.feishuBundleID {
            let httpStorage = home.appendingPathComponent("Library/HTTPStorages/com.electron.lark.helper")
            if let index = items.firstIndex(where: { $0.path.path == httpStorage.path }) {
                items[index].kind = "应用程序支持"
            }
            let lock = home.appendingPathComponent("Library/Application Support/JianyingHubMCP/mcp.lock")
            if let ownership = ProcessOwnedLock(at: lock, appBundles: app.installations.map(\.path)),
               var item = serviceFile(lock, kind: "应用程序支持") {
                item.ownedLock = ownership
                items.append(item)
            }
        }
        if bundleID == "com.google.googleupdater" {
            let version = app.path.deletingLastPathComponent()
            let root = version.deletingLastPathComponent()
            let personal = root.path == home.appendingPathComponent("Library/Application Support/Google/GoogleUpdater").path
            if personal || root.path == "/Library/Application Support/Google/GoogleUpdater" {
                var urls = ["prefs.json", "Crashpad"].map { version.appendingPathComponent($0) }
                urls += ["prefs.json", "updater.log", "updater.log.old", "updater_history.jsonl", "updater_history.jsonl.old", "crx_cache"].map { root.appendingPathComponent($0) }
                if personal { urls.append(home.appendingPathComponent("Library/Google/GoogleSoftwareUpdate")) }
                items += urls.compactMap { serviceFile($0, kind: "更新服务数据", selectable: personal) }
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    func registeredApplicationOwnsService(_ identifier: String, descendantIDs: [String: Set<String>]? = nil) -> Bool {
        let identifier = identifier.lowercased()
        var candidates = [identifier]
        if let owner = RemainsOrigin.installedOwner(of: identifier) { candidates.append(owner) }
        candidates.append(contentsOf: RemainsOrigin.serviceAncestors(of: identifier))
        if candidates.contains(where: hasRegisteredApplication(withIdentifier:)) { return true }
        let descendants = descendantIDs ?? registeredDescendantApplicationIDs()
        return descendants[identifier]?.contains(where: hasRegisteredApplication(withIdentifier:)) == true ||
            registeredHostOwnsEmbeddedApplication(identifier, descendantIDs: descendants)
    }

    func registeredApplicationOwnsShortPreference(_ identifier: String, sourceDomain: String) -> Bool {
        let descendants = registeredDescendantApplicationIDs()
        if registeredApplicationOwnsService(identifier, descendantIDs: descendants) { return true }
        guard identifier != sourceDomain, let vendor = RemainsOrigin.preferenceVendor(of: identifier) else { return false }
        return registeredApplicationOwnsService(sourceDomain, descendantIDs: descendants) ||
            !registeredShortPreferenceDomains(vendors: [vendor], descendantIDs: descendants).isEmpty
    }

    private func registeredShortPreferenceDomains(vendors: Set<String>,
                                                  descendantIDs: [String: Set<String>]) -> Set<String> {
        Set(descendantIDs.keys.filter { domain in
            guard RemainsOrigin.isShortPreferenceIdentifier(domain),
                  let vendor = RemainsOrigin.preferenceVendor(of: domain), vendors.contains(vendor) else { return false }
            return registeredApplicationOwnsService(domain, descendantIDs: descendantIDs)
        })
    }

    private func registeredDescendantApplicationIDs() -> [String: Set<String>] {
        typealias CopyApplicationURLs = @convention(c) (UnsafeMutablePointer<Unmanaged<CFArray>?>) -> OSStatus
        guard let launchServices = CFBundleGetBundleWithIdentifier("com.apple.LaunchServices" as CFString),
              let entryPoint = CFBundleGetFunctionPointerForName(launchServices, "_LSCopyAllApplicationURLs" as CFString)
        else { return [:] }
        let copyApplicationURLs = unsafeBitCast(entryPoint, to: CopyApplicationURLs.self)
        var result: Unmanaged<CFArray>?
        let status = copyApplicationURLs(&result)
        guard let applications = result?.takeRetainedValue() as? [URL], status == noErr else { return [:] }

        var descendants: [String: Set<String>] = [:]
        for url in applications {
            let app = url.resolvingSymlinksInPath()
            guard isIndependentApplication(app),
                  let info = bundleInfo(at: app), (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL",
                  let identifier = (info["CFBundleIdentifier"] as? String)?.lowercased() else { continue }
            for ancestor in RemainsOrigin.serviceAncestors(of: identifier) {
                descendants[ancestor, default: []].insert(identifier)
            }
            if let domain = RemainsOrigin.shortPreferenceDomain(of: identifier) {
                descendants[domain, default: []].insert(identifier)
            }
        }
        return descendants
    }

    func hasRegisteredApplication(withIdentifier id: String) -> Bool {
        hasRegisteredApplication(withIdentifier: id, excluding: [])
    }

    private func hasRegisteredApplication(withIdentifier id: String, excluding paths: Set<String>) -> Bool {
        guard !id.isEmpty else { return false }
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains { registered in
            let app = registered.resolvingSymlinksInPath()
            return !paths.contains(app.path) && isIndependentApplication(app) &&
                usableApplicationExecutable(at: app, identifier: id) != nil
        }
    }

    private func usableApplicationExecutable(at app: URL, identifier: String) -> URL? {
        guard let info = bundleInfo(at: app), (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL",
              (info["CFBundleIdentifier"] as? String)?.caseInsensitiveCompare(identifier) == .orderedSame,
              let executable = Bundle(url: app)?.executableURL, executable.path.hasPrefix(app.path + "/")
        else { return nil }
        // Launch Services can retain paths after a bundle has moved or been replaced.
        let resolved = executable.resolvingSymlinksInPath()
        guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              fm.isExecutableFile(atPath: resolved.path) else { return nil }
        return resolved
    }

    private func registeredHostOwnsEmbeddedApplication(_ identifier: String, descendantIDs: [String: Set<String>]) -> Bool {
        guard RemainsOrigin.isServiceIdentifier(identifier),
              let domain = RemainsOrigin.shortPreferenceDomain(of: identifier),
              let hostIDs = descendantIDs[domain] else { return false }
        return hostIDs.contains { hostID in
            NSWorkspace.shared.urlsForApplications(withBundleIdentifier: hostID).contains { registered in
                let host = registered.resolvingSymlinksInPath()
                guard isIndependentApplication(host), !isOnReadOnlyMountedVolume(host),
                      let hostExecutable = usableApplicationExecutable(at: host, identifier: hostID),
                      hostExecutable.path.hasPrefix(host.path + "/") else { return false }

                // SogouInput-style sibling IDs may belong to apps directly inside Contents.
                let contents = host.appendingPathComponent("Contents", isDirectory: true)
                guard FileIdentity(contents)?.isDirectory == true,
                      let children = try? fm.contentsOfDirectory(at: contents, includingPropertiesForKeys: nil)
                else { return false }
                return children.contains { helper in
                    guard helper.pathExtension.lowercased() == "app", FileIdentity(helper)?.isDirectory == true,
                          let executable = usableApplicationExecutable(at: helper, identifier: identifier)
                    else { return false }
                    return executable.path.hasPrefix(helper.path + "/")
                }
            }
        }
    }

    func hasInstalledCopy(withIdentifier id: String, knownAt locations: [URL], excluding paths: Set<String> = []) -> Bool {
        guard !id.isEmpty else { return false }
        return locations.contains { url in
            guard !paths.contains(url.path), isIndependentApplication(url), FileIdentity(url)?.isDirectory == true,
                  let info = bundleInfo(at: url), (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL" else { return false }
            return (info["CFBundleIdentifier"] as? String)?.caseInsensitiveCompare(id) == .orderedSame
        } || hasRegisteredApplication(withIdentifier: id, excluding: paths)
    }

    func orphanedFiles(apps: [AppRecord], onScanError: ((URL, Error) -> Void)? = nil) -> [DepRecord] {
        let ids = Set(apps.map { $0.bundleID.lowercased() }.filter { !$0.isEmpty })
        let owned = apps.flatMap { $0.installations.map(\.path) + $0.dependencies.map(\.path) }
        let claimedPaths = Set(owned.map(\.path))
        var enclosingPaths = Set<String>()
        for url in owned {
            var parent = url.deletingLastPathComponent()
            while parent.path != "/" && enclosingPaths.insert(parent.path).inserted {
                parent.deleteLastPathComponent()
            }
        }
        let supportedFolders: Set<String> = [
            "Application Support", "HTTPStorages", "Caches", "Preferences", "Saved Application State", "Logs"
        ]
        let roots = serviceRoots.compactMap { path, kind -> (String, String)? in
            let folder = (path as NSString).lastPathComponent
            guard path.hasPrefix("~/"), supportedFolders.contains(folder) else { return nil }
            return (path, folder == "HTTPStorages" ? "应用程序支持" : kind)
        } + darwinServiceRoots().filter { $0.1 == "系统缓存" || $0.0.hasSuffix("/T") }

        func isUnclaimed(_ file: URL) -> Bool {
            guard !enclosingPaths.contains(file.path) else { return false }
            var ancestor = file
            while ancestor.path != "/" {
                if claimedPaths.contains(ancestor.path) { return false }
                ancestor.deleteLastPathComponent()
            }
            return true
        }

        var registeredOwnership: [String: Bool] = [:]
        var descendantIDs: [String: Set<String>]?
        func isOrphaned(_ id: String) -> Bool {
            guard !RemainsOrigin.isSharedIdentifier(id) else { return false }
            if let owner = RemainsOrigin.installedOwner(of: id), ids.contains(owner) { return false }
            guard !ids.contains(where: { id == $0 || id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".") }) else { return false }
            if let owned = registeredOwnership[id] { return !owned }
            if descendantIDs == nil { descendantIDs = registeredDescendantApplicationIDs() }
            let owned = registeredApplicationOwnsService(id, descendantIDs: descendantIDs)
            registeredOwnership[id] = owned
            return !owned
        }

        let home = fm.homeDirectoryForCurrentUser
        let preferencesPath = home.appendingPathComponent("Library/Preferences", isDirectory: true).path
        var remains: [DepRecord] = []
        var shortPreferences: [(file: URL, identifier: String)] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func append(_ file: URL, id: String, kind: String, sourceName: String? = nil,
                    shortPreferenceSource: String? = nil) {
            guard isUnclaimed(file), var item = serviceFile(file, kind: kind),
                  shortPreferenceSource == nil || !item.isDirectory else { return }
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            item.remainsOrigin = RemainsOrigin(identifier: id, modified: modified, sourceName: sourceName,
                                               shortPreferenceSource: shortPreferenceSource)
            remains.append(item)
        }

        for (path, kind) in roots {
            let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileIdentity.hasDirectPath(root),
                  let files = scanDirectoryContents(at: root, keys: Array(keys), onScanError: onScanError) else { continue }
            let isDarwinCache = kind == "系统缓存"
            let isDarwinTemp = kind == "临时文件"
            let category = isDarwinCache || isDarwinTemp ? "缓存" : kind
            let previousSources = (isDarwinCache || isDarwinTemp) ? Set(remains.compactMap(\.remainsOrigin)) : []
            let previousDomains = Set(previousSources.map(\.domain))
            let previousIDs = Set(previousSources.map(\.identifier))
            for file in files {
                guard let values = try? file.resourceValues(forKeys: keys), values.isSymbolicLink == false else { continue }
                let namedID = RemainsOrigin.namedLibraryIdentifier(folder: root.lastPathComponent, name: file.lastPathComponent)
                if namedID == nil, root.lastPathComponent == "Application Support", values.isDirectory == true,
                   fm.fileExists(atPath: file.appendingPathComponent("NativeMessagingHosts").path),
                   let children = try? fm.contentsOfDirectory(atPath: file.path),
                   children.filter({ $0 != ".DS_Store" }) == ["NativeMessagingHosts"] { continue }
                let identifier: String?
                if isDarwinTemp {
                    guard values.isRegularFile == true else { continue }
                    identifier = RemainsOrigin.temporaryFileIdentifier(file.lastPathComponent)
                } else {
                    if isDarwinCache && values.isDirectory != true { continue }
                    identifier = namedID ?? serviceIdentifier(file, in: root)
                }
                guard let id = identifier else { continue }
                if root.path == preferencesPath, values.isRegularFile == true,
                   !RemainsOrigin.isServiceIdentifier(id), RemainsOrigin.isShortPreferenceIdentifier(id) {
                    shortPreferences.append((file, id))
                    continue
                }
                guard RemainsOrigin.isServiceIdentifier(id), isOrphaned(id), isUnclaimed(file) else { continue }
                if isDarwinTemp && !previousIDs.contains(id) { continue }
                if isDarwinCache && !previousDomains.contains(RemainsOrigin(identifier: id, modified: nil).domain) { continue }
                for candidate in serviceFileCandidates(file, in: root) {
                    append(candidate, id: id, kind: category, sourceName: file.lastPathComponent)
                }
            }
        }
        if !shortPreferences.isEmpty {
            let anchors = Set(remains.compactMap { file -> String? in
                guard let origin = file.remainsOrigin, origin.identifier != origin.domain,
                      RemainsOrigin.isShortPreferenceIdentifier(origin.domain) else { return nil }
                return origin.domain
            })
            let vendors = Set(anchors.compactMap(RemainsOrigin.preferenceVendor(of:)))
                .intersection(shortPreferences.compactMap { RemainsOrigin.preferenceVendor(of: $0.identifier) })
            if !vendors.isEmpty {
                if descendantIDs == nil { descendantIDs = registeredDescendantApplicationIDs() }
                let installed = Set(ids.compactMap(RemainsOrigin.shortPreferenceDomain(of:)))
                    .union(registeredShortPreferenceDomains(vendors: vendors, descendantIDs: descendantIDs ?? [:]))
                for (file, identifier) in shortPreferences {
                    guard let source = RemainsOrigin.matchedShortPreferenceDomain(identifier, anchors: anchors, installed: installed),
                          isOrphaned(identifier) else { continue }
                    append(file, id: identifier, kind: "偏好设置", shortPreferenceSource: source)
                }
            }
        }
        let claudeCode = "com.anthropic.claudecode"
        if isOrphaned(claudeCode) {
            for name in [".claude", ".claude.json"] {
                append(home.appendingPathComponent(name), id: claudeCode, kind: "应用程序支持")
            }
        }
        return remains
    }

    private static let pluginLocations: [(String, Set<String>, ExtensionKind)] = [
        ("Screen Savers", ["saver"], .screenSaver), ("PreferencePanes", ["prefpane"], .preferencePane),
        ("Internet Plug-Ins", ["plugin", "webplugin"], .internetPlugin), ("Widgets", ["wdgt"], .widget),
    ]

    private static let importerLocations: [(String, Set<String>, ExtensionKind)] = [
        ("QuickLook", ["qlgenerator"], .quickLook), ("Spotlight", ["mdimporter"], .spotlight),
    ]

    func extensions(apps: [AppRecord], extraLocations: [String] = [],
                    searchSystemFolders: Bool = false, onScanError: ((URL, Error) -> Void)? = nil) -> [ExtensionRecord] {
        let home = fm.homeDirectoryForCurrentUser
        var out = chromeExtensions(in: home, onScanError: onScanError)
        out += firefoxExtensions(in: home, onScanError: onScanError)
        out += operaExtensions(in: home, onScanError: onScanError)
        out += safariExtensions(in: apps, onScanError: onScanError)
        out += localExtensions(in: home.appendingPathComponent("Library"), systemLibrary: URL(fileURLWithPath: "/Library"),
                               searchSystemFolders: searchSystemFolders, onScanError: onScanError)
        let locations = Self.pluginLocations + Self.importerLocations
        let types = Dictionary(uniqueKeysWithValues: locations.flatMap { _, suffixes, kind in
            suffixes.map { ($0, kind) }
        })
        let pluginKinds = Set(Self.pluginLocations.map { $0.2 })
        var existingExtensions = Set(out.map(\.id))
        for folder in extraLocations {
            for candidate in bundleCandidates(in: folder, extensions: Set(types.keys), onScanError: onScanError) {
                let path = candidate.resolvingSymlinksInPath()
                guard let kind = types[path.pathExtension.lowercased()],
                      existingExtensions.insert(path.path).inserted else { continue }
                let removable = !path.path.hasPrefix("/System/") && fm.isWritableFile(atPath: path.deletingLastPathComponent().path)
                if pluginKinds.contains(kind) {
                    if let plugin = localPlugin(at: path, kind: kind, enabled: nil, removable: removable) { out.append(plugin) }
                } else {
                    let name = localizedAppName(path) ?? path.deletingPathExtension().lastPathComponent
                    out.append(ExtensionRecord(name: name, path: path, kind: kind, size: allocatedSize(path), removable: removable))
                }
            }
        }
        out += installers(in: home, extraLocations: extraLocations, searchStartupVolume: searchSystemFolders,
                          onScanError: onScanError)
        return out.map { item in
            var item = item
            if item.removable && item.removalTarget == nil { item.removalTarget = RemovalTarget(item.path) }
            return item
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func localExtensions(in userLibrary: URL, systemLibrary: URL, searchSystemFolders: Bool,
                         onScanError: ((URL, Error) -> Void)? = nil) -> [ExtensionRecord] {
        var items: [ExtensionRecord] = []
        for (folder, _, kind) in Self.pluginLocations {
            items += localPlugins(in: userLibrary.appendingPathComponent(folder), kind: kind, enabled: true, removable: true,
                                  onScanError: onScanError)
            items += localPlugins(in: userLibrary.appendingPathComponent(folder + " Disabled"), kind: kind, enabled: false, removable: true,
                                  onScanError: onScanError)
            if searchSystemFolders {
                items += localPlugins(in: systemLibrary.appendingPathComponent(folder), kind: kind, enabled: true, removable: false,
                                      onScanError: onScanError)
            }
        }
        for (library, removable) in [(userLibrary, true), (systemLibrary, false)] {
            for (folder, suffixes, kind) in Self.importerLocations {
                let dir = library.appendingPathComponent(folder)
                let children = scanDirectoryContents(at: dir, keys: [.isSymbolicLinkKey], options: .skipsHiddenFiles,
                                                     onScanError: onScanError) ?? []
                for url in children where suffixes.contains(url.pathExtension.lowercased()) {
                    guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { continue }
                    let name = localizedAppName(url) ?? url.deletingPathExtension().lastPathComponent
                    items.append(ExtensionRecord(name: name, path: url, kind: kind, size: allocatedSize(url), removable: removable))
                }
            }
        }
        return items
    }

    private func localPlugins(in root: URL, kind: ExtensionKind, enabled: Bool, removable: Bool,
                              onScanError: ((URL, Error) -> Void)?) -> [ExtensionRecord] {
        guard let rootIdentity = FileIdentity(root), rootIdentity.isDirectory,
              let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: scanErrorHandler(onScanError)) else { return [] }
        let preferencePaneParent = kind == .preferencePane && enabled ? rootIdentity : nil
        var items: [ExtensionRecord] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false,
                  let item = localPlugin(at: url, kind: kind, enabled: enabled, removable: removable,
                                         preferencePaneParent: preferencePaneParent) else { continue }
            items.append(item)
            walker.skipDescendants()
        }
        return items
    }

    private func localPlugin(at url: URL, kind: ExtensionKind, enabled: Bool?, removable: Bool,
                             preferencePaneParent: FileIdentity? = nil) -> ExtensionRecord? {
        guard let identity = FileIdentity(url), identity.isDirectory, let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty else { return nil }
        let key = kind == .internetPlugin ? "WebPluginName" : "CFBundleName"
        let bundleName = bundle.object(forInfoDictionaryKey: key) as? String
        let name = localizedAppName(url, keys: [key])
            ?? bundleName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? url.lastPathComponent
        var item = ExtensionRecord(name: name, path: url, kind: kind, size: allocatedSize(url), localEnabled: enabled, removable: removable)
        if let preferencePaneParent, url.pathExtension.lowercased() == "prefpane", let target = RemovalTarget(url),
           target.identity == identity, target.parentIdentity == preferencePaneParent {
            item.preferencePane = .init(target: target)
        }
        return item
    }

    private func installers(in home: URL, extraLocations: [String], searchStartupVolume: Bool,
                            onScanError: ((URL, Error) -> Void)?) -> [ExtensionRecord] {
        let formats: Set<String> = ["dmg", "pkg", "ipa"]
        let packages: Set<String> = ["app", "bundle", "dmg", "ipa", "mpkg", "pkg"]
        let configuredRoots = extraLocations.map { URL(fileURLWithPath: $0, isDirectory: true) }
            .filter { FileIdentity($0)?.isDirectory == true }
        let configured = configuredRoots.flatMap { root -> [URL] in
            guard let files = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                            errorHandler: scanErrorHandler(onScanError)) else { return [] }
            var candidates: [URL] = []
            for case let url as URL in files {
                let format = url.pathExtension.lowercased()
                if packages.contains(format) { files.skipDescendants() }
                if formats.contains(format) { candidates.append(url) }
            }
            return candidates
        }
        let local = ["Downloads", "Music/iTunes/iTunes Media/Downloads", "Music/iTunes/iTunes Media/Mobile Applications"]
            .flatMap { folder -> [URL] in
                let root = home.appendingPathComponent(folder, isDirectory: true)
                guard FileIdentity(root)?.isDirectory == true else { return [] }
                return scanDirectoryContents(at: root, options: .skipsHiddenFiles, onScanError: onScanError) ?? []
            }
        let predicate = "kMDItemFSName == '*.pkg'c || kMDItemFSName == '*.dmg'c || kMDItemFSName == '*.ipa'c"
        let startup = URL(fileURLWithPath: "/", isDirectory: true)
        let indexed = indexedPaths(predicate, in: [searchStartupVolume ? startup : home])
        let personalLibrary = home.appendingPathComponent("Library", isDirectory: true).path + "/"
        let restrictedRoots = ["/System/", "/Volumes/", "/private/", "/dev/", "/usr/", "/bin/", "/sbin/"]
        let startupDevices = Set([FileIdentity(startup)?.device, FileIdentity(home)?.device].compactMap { $0 })
        var seen: Set<String> = []
        return (configured + local + indexed).compactMap { candidate in
            let path = candidate.standardizedFileURL
            let format = path.pathExtension.lowercased()
            guard formats.contains(format), !seen.contains(path.path),
                  !path.pathComponents.contains(where: { $0.hasPrefix(".") }),
                  !path.pathComponents.dropLast().contains(where: { packages.contains(($0 as NSString).pathExtension.lowercased()) }),
                  let target = RemovalTarget(path), format == "pkg" || !target.identity.isDirectory else { return nil }
            let inHome = path.path.hasPrefix(home.path + "/") && !path.path.hasPrefix(personalLibrary)
            let inConfiguredRoot = configuredRoots.contains { path.path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
            let onStartupVolume = searchStartupVolume && startupDevices.contains(target.identity.device)
                && !path.path.hasPrefix(personalLibrary)
                && !restrictedRoots.contains(where: { path.path.hasPrefix($0) })
                && (!path.path.hasPrefix("/Users/") || path.path.hasPrefix("/Users/Shared/"))
            guard inHome || inConfiguredRoot || onStartupVolume else { return nil }
            seen.insert(path.path)
            let removable = (inHome || inConfiguredRoot) && !path.path.hasPrefix("/System/")
                && fm.isDeletableFile(atPath: path.path)
            return ExtensionRecord(name: path.lastPathComponent, path: path, kind: .installer,
                                   size: allocatedSize(path), removable: removable,
                                   removalTarget: removable ? target : nil)
        }
    }

}

func humanSize(_ n: Int64) -> String {
    let bytes = max(0, n)
    switch bytes {
    case 0..<1_000:
        return "\(bytes) B"
    case 1_000..<1_000_000:
        return String(format: "%.0f KB", Double(bytes) / 1_000)
    case 1_000_000..<1_000_000_000:
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    default:
        return String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
    }
}

func lastOpenedDescription(_ date: Date?, asOf now: Date = Date()) -> String {
    guard let date else { return "—" }
    let difference = now.timeIntervalSince(date)
    if abs(difference) < 1 { return "刚刚" }
    if difference < 0 {
        return date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans")))
    }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "zh-Hans")
    return formatter.localizedString(for: date, relativeTo: now)
}

// MARK: - State

@MainActor
final class AppStore: ObservableObject {
    @Published var tab: Tab = .applications
    @Published var applications: [AppRecord] = []
    @Published var remains: [DepRecord] = []
    @Published var startup: [StartupRecord] = []
    @Published private(set) var startupNotes: [String] = []
    @Published private(set) var startupWorking = false
    @Published private var startupBackgroundTask: Task<Void, Never>?
    var startupCheckingBackground: Bool { startupBackgroundTask != nil }
    @Published var startupRequest: StartupRequest?
    @Published var startupError: String?
    @Published var extensions: [ExtensionRecord] = []
    @Published var extensionCategory: ExtensionKind?
    @Published private var extensionSorts: [ExtensionKind?: ExtensionSort] = [:]
    @Published private(set) var selectedExtensionIDs = Set<String>()
    @Published private(set) var newestExtensionIDs = Set<String>()
    private let extensionTracker = ExtensionNewestTracker()
    let updater = UpdateCenter()
    @Published private(set) var defaults: [DefaultRecord] = []
    @Published private(set) var defaultApplicationChanging = false
    @Published var defaultApplicationError: String?
    let networkMonitor = NetworkMonitor()
    @Published private(set) var removals: [RemovalEntry] = []
    @Published private(set) var historyError: String?
    @Published var selectedHistory = Set<UUID>()
    @Published var focusedAppID: String?
    @Published private var selectedAppBundles = Set<String>() {
        didSet {
            if appsFilter == .selected, oldValue != selectedAppBundles { verificationScopeChanged() }
        }
    }
    @Published var selectedDeps = Set<String>()
    @Published private(set) var selectedAssociated = Set<String>() {
        didSet {
            if appsFilter == .selected, oldValue != selectedAssociated { verificationScopeChanged() }
        }
    }
    @Published var search = "" {
        didSet {
            if oldValue != search { verificationScopeChanged() }
        }
    }
    @Published var sort: SortMode = .nameAsc {
        didSet {
            if oldValue.metric != sort.metric {
                updateSortResults()
                finishInventoryFocus()
            }
        }
    }
    @Published var applicationGrouping: ApplicationGrouping? {
        didSet {
            if oldValue != applicationGrouping { finishInventoryFocus() }
        }
    }
    @Published private var sortResults: [ApplicationSortMetric: ApplicationSortResults] = [:]
    private var sortTask: Task<Void, Never>?
    private var verificationTasks: [String: Task<Void, Never>] = [:]
    private var needsInventoryFocus = false
    @Published var appsFilter: AppsFilter = .thirdParty {
        didSet {
            if oldValue != appsFilter { verificationScopeChanged() }
        }
    }
    @Published var remainsFilter: RemainsFilter = .all
    @Published var remainsOrder: RemainsOrder = .standard(.nameAsc)
    @Published var remainsGrouping: RemainsGrouping?
    @Published private var newestRemains = Set<String>()
    @Published var scanning = false
    @Published var progress: Double = 0
    @Published var scanText = "正在扫描…"
    @Published var showPreferences = false
    @Published var preferencesSection: PreferencesSection = .general
    @Published private(set) var scanAccess = ScanAccessReport()
    @Published var showAbout = false
    @Published var showLicense = false
    @Published var showTrialResults = false
    @Published var permissionsApp: AppRecord?
    @Published var showRemove = false
    @Published var infoApp: AppRecord?
    @Published var draggingApps = false
    @Published private(set) var openingReview = false
    @Published private(set) var trashWatchingUnavailable = false
    @Published private(set) var trashOffers: [TrashReviewOffer] = []
    @Published var reviewMessage: String?
    @Published private(set) var appRemovalReview: AppRemovalReview?
    @Published var reviewSelection = Set<String>()
    @Published private(set) var resetReviewError: String?
    @Published private(set) var runningRemovalApps: [RunningRemovalApplication] = []
    @Published private(set) var quittingRemovalApps = false
    @Published private(set) var removalQuitError: String?
    private var removalQuitTask: Task<Void, Never>?
    @Published var preferences = OrganizerPreferences.load() {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save()
            if oldValue.appearance != preferences.appearance { preferences.appearance.apply() }
            if oldValue.showSystemApps != preferences.showSystemApps {
                appsFilter = preferences.showSystemApps ? .all : .thirdParty
            }
            if oldValue.locations != preferences.locations ||
                oldValue.searchesSystemFolders != preferences.searchesSystemFolders {
                settingsNeedScan = true
            }
            if oldValue.watchesTrash != preferences.watchesTrash { syncTrashWatcher() }
            let applicationExclusionsChanged = oldValue.exclusions(in: .applications) != preferences.exclusions(in: .applications)
            if applicationExclusionsChanged {
                let previousRows = applicationRows(from: applications, using: oldValue)
                let nextRows = applicationRows
                reconcileApplicationSelection(from: previousRows, to: nextRows)
                selectedExtensionIDs.formIntersection(visibleExtensions.filter(canRemoveExtension).map(\.id))
                pruneTrashOffers()
                if previousRows != nextRows {
                    refreshInventorySort(previousFocus: previousRows.first { $0.id == focusedAppID })
                }
            }
            if applicationExclusionsChanged || oldValue.remainsExclusions != preferences.remainsExclusions {
                selectedDeps.formIntersection(visibleRemains.filter(canRemoveRemains).map(\.id))
            }
            if applicationExclusionsChanged || oldValue.unusedAge != preferences.unusedAge {
                verificationScopeChanged()
            }
            if oldValue.exclusions(in: .updates) != preferences.exclusions(in: .updates), rescanCount > 0 {
                updater.updateInventory(applications, exclusions: preferences.exclusions(in: .updates))
            }
            if oldValue.exclusions(in: .network) != preferences.exclusions(in: .network) {
                networkMonitor.updateExclusions(preferences.exclusions(in: .network))
            }
            updater.showSuccessSummary = preferences.showRemovalSummary
        }
    }
    var expertMode: Bool {
        get { preferences.expertMode }
        set { preferences.expertMode = newValue }
    }
    @Published var lastRemoved = ""
    @Published private(set) var removalFailures: [FileRemovalFailure] = []
    @Published private(set) var removalProgress: RemovalProgress?
    @Published var removalPreview: [URL] = []
    @Published private(set) var dockPreview: [DockItem] = []
    @Published private(set) var restoring = false
    @Published private(set) var previewRemovalMethod: OrganizerRemoval = .trash
    private let history: RemovalHistory
    private var unwrittenRemovals: [RemovalEntry] = []
    private var unwrittenRestorations: [RemovalEntry] = []
    private let dock: DockPreferences
    private let trashWatcher = TrashFolderWatcher()
    private var trashTargetsDuringRemoval: [RemovalTarget] = []
    private var dismissedTrashTargets = Set<RemovalTarget>()
    private var trashInspectionQueue: [AppRemovalReview.Input] = []
    private var trashInspecting: [AppRemovalReview.Input] = []
    private var preparingTrashReview: [AppRemovalReview.Input] = []
    private var trashInspectionTask: Task<Void, Never>?
    private var previousAppLocations: [FileIdentity: URL] = [:]
    private var settingsNeedScan = false
    private var installationsNeedScan = false
    private var removalTargets: [URL: RemovalTarget] = [:]
    private var previewItems: [URL: RemovalPreviewItem] = [:]
    private var dockApplications: [String: [AppInstallation]] = [:]
    private var removalBatch: RemovalBatch?
    private var restoreBatch: RestoreBatch?
    private var restoreIDs: [UUID] = []
    @Published var rescanCount = 0

    init(history: RemovalHistory = .standard, dock: DockPreferences = .standard) {
        self.history = history
        self.dock = dock
        if preferences.showSystemApps { appsFilter = .all }
        updater.showSuccessSummary = preferences.showRemovalSummary
        updater.refreshInstalledApplications = { [weak self] in
            self?.installationsNeedScan = true
            self?.scanAfterSettings()
        }
        networkMonitor.updateExclusions(preferences.exclusions(in: .network))
        do { removals = try history.load() }
        catch { historyError = error.localizedDescription }
        syncTrashWatcher()
    }

    var selectedRestorable: [RemovalEntry] {
        RestorationPlan(entries: removals.filter { selectedHistory.contains($0.id) }, using: dock).ordered
    }

    func restoreStatus(for entry: RemovalEntry) -> RestoreStatus { entry.status(using: dock) }

    var canClearHistory: Bool {
        canOpenAppReview && !startupWorking && historyError == nil && !removals.isEmpty
    }

    func reloadVisibleHistory() {
        guard tab == .history, canOpenAppReview, !startupWorking,
              unwrittenRemovals.isEmpty, unwrittenRestorations.isEmpty else { return }
        do {
            replaceHistory(try history.load())
            historyError = nil
        } catch {
            historyError = error.localizedDescription
        }
    }

    func clearHistory(day: DateInterval?) throws {
        guard canClearHistory else { return }
        try persistHistory()
        replaceHistory(try history.clear(day: day))
    }

    private func replaceHistory(_ entries: [RemovalEntry]) {
        removals = entries
        selectedHistory.formIntersection(entries.map(\.id))
    }

    private func appendHistory(_ entry: RemovalEntry) {
        removals.append(entry)
        unwrittenRemovals.append(entry)
    }

    private func persistHistory() throws {
        replaceHistory(try history.save(adding: unwrittenRemovals, restoring: unwrittenRestorations))
        unwrittenRemovals.removeAll()
        unwrittenRestorations.removeAll()
    }

    var previewItemCount: Int {
        if restoring { return restoreIDs.count }
        if removalBatch == nil, let review = appRemovalReview {
            return review.uniqueSelectedItems(in: reviewSelection).reduce(0) { $0 + $1.itemCount }
        }
        return preparedRemovalItemCount
    }

    private var preparedRemovalItemCount: Int {
        return previewItems.values.reduce(dockPreview.count) { $0 + $1.itemCount }
    }

    var previewDockCount: Int {
        guard !restoring, removalBatch == nil, let review = appRemovalReview else { return dockPreview.count }
        return review.uniqueSelectedItems(in: reviewSelection).filter { item in
            if case .dock = item.target { return true }
            return false
        }.count
    }

    var isRemovalRetry: Bool { removalBatch != nil }

    var canRetryRemoval: Bool {
        isRemovalRetry && (!removalPreview.isEmpty || !dockPreview.isEmpty || needsRemovalHistorySave ||
                           removalBatch?.legacySafari?.ready.isEmpty == false)
    }

    var previewUpdatesSafariRegistration: Bool { previewItems.values.contains { $0.legacySafari != nil } }

    var canRetryRestore: Bool { restoring && (!restoreIDs.isEmpty || needsRestoreHistorySave) }

    var needsRestoreHistorySave: Bool { restoreBatch?.historyWriteError != nil }

    var wasRestoreStopped: Bool { restoreBatch?.stopped == true }

    var needsRemovalHistorySave: Bool { removalBatch?.historyWriteError != nil }

    var wasRemovalStopped: Bool { removalBatch?.stopped == true }

    func directoryInRemovalPreview(at url: URL) -> RemovalTarget? {
        guard !restoring, let target = removalTargets[url], target.identity.isDirectory,
              (previewItems[url]?.itemCount ?? 0) > 1 else { return nil }
        return target
    }

    private var applicationRows: [AppRecord] {
        applicationRows(from: applications, using: preferences)
    }

    private func applicationRows(from inventory: [AppRecord], using preferences: OrganizerPreferences) -> [AppRecord] {
        guard !preferences.exclusions(in: .applications).isEmpty else { return inventory }
        return inventory.compactMap { $0.excludingApplicationPaths(using: preferences) }
    }

    var selectedApp: AppRecord? {
        applicationRows.first { $0.id == focusedAppID && matchesAppView($0) }
    }

    var queuedAppCount: Int { applicationRows.lazy.filter(appHasRemovalSelection).count }

    var visibleRemains: [DepRecord] {
        let excludedSources = Set(preferences.remainsExclusions.map(\.id))
        return remains.filter {
            !excludedSources.contains(RemainsGroup.sourceID($0)) && !preferences.excludes($0.path, in: .applications)
        }
    }

    var hasNewestRemains: Bool {
        !newestRemains.isEmpty && visibleRemains.contains { newestRemains.contains(RemainsGroup.sourceID($0)) }
    }

    var displayedRemainsOrder: RemainsOrder {
        remainsOrder == .newest && !hasNewestRemains ? .standard(.nameAsc) : remainsOrder
    }

    var remainsSections: [RemainsSection] {
        let order = displayedRemainsOrder
        let groups = RemainsGroup.visibleGroups(from: visibleRemains, query: search, filter: remainsFilter,
                                               selected: selectedDeps, sort: order.sort)
        return RemainsSection.make(from: groups, order: order, grouping: remainsGrouping,
                                   selected: selectedDeps, newest: newestRemains, unusedAge: preferences.unusedAge)
    }

    var selectedRemains: [DepRecord] {
        visibleRemains.filter { selectedDeps.contains($0.id) && canRemoveRemains($0) }
    }

    func canRemoveRemains(_ file: DepRecord) -> Bool {
        file.selectable && mayRemove(file.path, remainsSource: RemainsGroup.sourceID(file))
    }

    func excludeRemains(_ group: RemainsGroup) {
        guard !preferences.excludesRemains(group.id) else { return }
        preferences.remainsExclusions.append(OrganizerRemainsExclusion(id: group.id, name: group.name))
    }

    func setRemainsChecked(_ checked: Bool, files: [DepRecord]) {
        if checked {
            selectedDeps.formUnion(files.filter(canRemoveRemains).map(\.id))
        } else {
            selectedDeps.subtract(files.map(\.id))
        }
    }

    var inactiveApps: [AppRecord] {
        applicationRows.filter(isUnusedApplication)
    }

    private func isUnusedApplication(_ app: AppRecord) -> Bool {
        !app.protected && preferences.unusedAge.matches(app.lastOpened)
    }

    func canRemove(_ app: AppRecord) -> Bool { !app.protected && preferences.mayRemove(app.path) }

    func canRemove(_ file: DepRecord, from app: AppRecord) -> Bool {
        canRemove(app) && file.selectable && preferences.mayRemove(file.path)
    }

    private func removableDependencies(_ app: AppRecord) -> [DepRecord] {
        app.dependencies.filter { canRemove($0, from: app) }
    }

    private func appHasRemovalSelection(_ app: AppRecord) -> Bool {
        selectedAppBundles.contains(app.id) || app.dependencies.contains { selectedAssociated.contains($0.id) }
    }

    func removalCheck(for app: AppRecord) -> AppRemovalCheck {
        guard canRemove(app), appHasRemovalSelection(app) else { return .none }
        if selectedAppBundles.contains(app.id),
           removableDependencies(app).allSatisfy({ selectedAssociated.contains($0.id) }) {
            return .all
        }
        return .some
    }

    func isBundleChecked(_ app: AppRecord) -> Bool { selectedAppBundles.contains(app.id) }

    func setBundleChecked(_ checked: Bool, for app: AppRecord) {
        guard canRemove(app) else { return }
        if checked { selectedAppBundles.insert(app.id) } else { selectedAppBundles.remove(app.id) }
    }

    func setDependenciesChecked(_ checked: Bool, files: [DepRecord], for app: AppRecord) {
        let ids = files.filter { canRemove($0, from: app) }.map(\.id)
        if checked { selectedAssociated.formUnion(ids) } else { selectedAssociated.subtract(ids) }
    }

    private func matchesAppView(_ app: AppRecord) -> Bool {
        if !search.isEmpty, !app.bundleID.localizedCaseInsensitiveContains(search) {
            guard app.installations.contains(where: { $0.matchesName(search) }) else { return false }
        }
        switch appsFilter {
        case .thirdParty: return !app.isSystem
        case .all: return true
        case .incompatible: return !app.isSystem && !app.installationCompatibility.isEmpty
        case .selected: return appHasRemovalSelection(app)
        case .unused: return isUnusedApplication(app)
        }
    }

    var visibleApps: [AppRecord] {
        var list = applicationRows.filter(matchesAppView)
        switch sort {
        case .nameAsc: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .nameDesc: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        case .sizeAsc: list.sort { $0.totalSize < $1.totalSize }
        case .sizeDesc: list.sort { $0.totalSize > $1.totalSize }
        case .dateAsc: list.sort { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
        case .dateDesc: list.sort { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        case .mostPermissions, .fewestPermissions, .unverifiedFirst, .verifiedFirst:
            let ranks = sort.metric.flatMap { sortResults[$0]?.ranks } ?? [:]
            list.sort { lhs, rhs in
                let left = ranks[lhs.id]
                let right = ranks[rhs.id]
                if left == right { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
                guard let left else { return false }
                guard let right else { return true }
                return sort.highestRankFirst ? left > right : left < right
            }
        }
        return list
    }

    var sortLoadingTitle: String? {
        switch sort.metric {
        case .verification:
            let ranks = sortResults[.verification]?.ranks ?? [:]
            return applicationRows.contains { ranks[$0.id] == nil && matchesAppView($0) }
                ? ApplicationSortMetric.verification.loadingTitle : nil
        case .permissions:
            return sortResults[.permissions] == nil && !applicationRows.isEmpty ? ApplicationSortMetric.permissions.loadingTitle : nil
        case nil:
            return nil
        }
    }

    var sortPermissionNotice: String? {
        guard sort.metric == .permissions else { return nil }
        return sortResults[.permissions]?.permissionNotice
    }

    func visibleAppSections(from apps: [AppRecord]) -> [ApplicationSortSection] {
        switch applicationGrouping {
        case .selected:
            return ApplicationSortSection.partition(apps, first: "所选", second: "未选择", by: appHasRemovalSelection)
        case .unused:
            return ApplicationSortSection.partition(apps, first: "未使用", second: "其他", by: isUnusedApplication)
        case nil:
            break
        }

        switch sort {
        case .sizeAsc, .sizeDesc:
            return ApplicationSortSection.consecutive(apps) { fileSizeRangeTitle($0.totalSize) }
        case .dateAsc, .dateDesc:
            let now = Date()
            let calendar = Calendar.current
            return ApplicationSortSection.consecutive(apps) { fileDateRangeTitle($0.lastOpened, now: now, calendar: calendar) }
        default:
            guard let metric = sort.metric else { return [] }
            let result = sortResults[metric]
            guard metric == .verification || result != nil else { return [] }
            return ApplicationSortSection.consecutive(apps) { metric.section(for: result?.ranks[$0.id]) }
        }
    }

    func refreshPermissionsSort(afterChange: Bool = false) {
        guard sort.metric == .permissions, afterChange || sortTask == nil else { return }
        updateSortResults()
    }

    private func updateSortResults() {
        sortTask?.cancel()
        sortTask = nil
        guard let metric = sort.metric, !scanning else { return }
        if metric == .verification {
            requestVisibleVerification()
            return
        }
        let inventory = applicationRows
        guard !inventory.isEmpty else { return }
        sortTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                ApplicationSortResults.readPermissions(inventory)
            }
            let results = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.sortTask = nil
            self.sortResults[metric] = results
            self.finishInventoryFocus()
        }
    }

    private func verificationScopeChanged() {
        guard sort.metric == .verification else { return }
        requestVisibleVerification()
        finishInventoryFocus()
    }

    private func requestVisibleVerification() {
        guard sort.metric == .verification, !scanning, verificationTasks.count < 2 else { return }
        let ranks = sortResults[.verification]?.ranks ?? [:]
        let pending = applicationRows.lazy.filter { app in
            ranks[app.id] == nil && self.verificationTasks[app.id] == nil && self.matchesAppView(app)
        }.prefix(2 - verificationTasks.count)
        for app in Array(pending) {
            let id = app.id
            let url = app.path
            verificationTasks[id] = Task { [weak self] in
                let rank = await Task.detached(priority: .userInitiated) {
                    ApplicationSortResults.verificationRank(at: url)
                }.value
                guard !Task.isCancelled, let self else { return }
                self.verificationTasks.removeValue(forKey: id)
                self.sortResults[.verification, default: ApplicationSortResults()].ranks[id] = rank
                self.requestVisibleVerification()
                self.finishInventoryFocus()
            }
        }
    }

    private func refreshInventorySort(previousFocus: AppRecord?) {
        for task in verificationTasks.values { task.cancel() }
        verificationTasks.removeAll()
        sortResults.removeAll()
        if selectedApp == nil, let previousFocus {
            let candidates = applicationRows.filter(matchesAppView)
            for installation in previousFocus.installations {
                if let row = candidates.first(where: { app in
                    app.installations.contains { $0.identity == installation.identity }
                }) {
                    focusedAppID = row.id
                    break
                }
            }
        }
        needsInventoryFocus = selectedApp == nil
        if needsInventoryFocus { focusedAppID = nil }
        updateSortResults()
        finishInventoryFocus()
    }

    private func finishInventoryFocus() {
        guard needsInventoryFocus, !scanning else { return }
        if selectedApp != nil {
            needsInventoryFocus = false
            return
        }
        let apps = visibleApps
        let firstSection = visibleAppSections(from: apps).first
        let firstApp = firstSection?.apps.first ?? apps.first
        if sortLoadingTitle != nil {
            guard sort.metric == .verification, let firstApp,
                  let ranks = sortResults[.verification]?.ranks, let rank = ranks[firstApp.id] else { return }
            let bestRank: ApplicationVerificationRank = sort.highestRankFirst ? .unverified : .verified
            // When the first row has the best rank, only names that sort before or tie it can still take first place.
            let candidates = applicationGrouping == nil ? apps : firstSection?.apps ?? []
            guard !candidates.contains(where: {
                ranks[$0.id] == nil &&
                    (rank != bestRank.rawValue || $0.name.localizedStandardCompare(firstApp.name) != .orderedDescending)
            }) else { return }
        }
        needsInventoryFocus = false
        focusedAppID = firstApp?.id
    }

    func scan(resetApplicationFocus: Bool = false) {
        guard !scanning && !startupWorking && !defaultApplicationChanging && removalProgress == nil else { return }
        cancelStartupBackground()
        settingsNeedScan = false
        installationsNeedScan = false
        let locations = preferences.locations
        let searchSystemFolders = preferences.searchesSystemFolders
        let dock = self.dock
        let previousFocus = resetApplicationFocus ? nil : selectedApp
        scanning = true; progress = 0; scanText = "正在扫描应用程序…"
        DispatchQueue.global(qos: .userInitiated).async {
            var access = ScanAccessReport()
            access.inspect(locations.map { URL(fileURLWithPath: $0, isDirectory: true) }, for: .applications)
            var brokenAliases: [DepRecord] = []
            let apps = Scanner.shared.applications(extraLocations: locations, dock: dock,
                                                    onScanError: { access.record($1, at: $0, for: .applications) },
                                                    onBrokenAliases: { brokenAliases = $0 })
            let remains = Scanner.shared.orphanedFiles(apps: apps) { access.record($1, at: $0, for: .remains) } + brokenAliases
            let startup = StartupInventory.read(apps: apps)
            let extensions = Scanner.shared.extensions(apps: apps, extraLocations: locations,
                                                       searchSystemFolders: searchSystemFolders) {
                access.record($1, at: $0, for: .extensions)
            }
            let scanAccess = access
            let defaults = DefaultApplicationInventory.scan(apps: apps)
            DispatchQueue.main.async {
                self.previousAppLocations = Dictionary(self.applications.flatMap(\.installations).map { ($0.identity, $0.path) },
                                                       uniquingKeysWith: { first, _ in first })
                let previousSources = self.rescanCount > 0 ? Set(self.remains.map(RemainsGroup.sourceID)) : nil
                self.reconcileRemovalSelection(apps: apps, remains: remains)
                self.applications = apps; self.remains = remains; self.startup = startup.items
                self.updateExtensions(extensions)
                self.newestRemains = previousSources.map { previous in
                    Set(self.visibleRemains.map(RemainsGroup.sourceID)).subtracting(previous)
                } ?? []
                if !self.newestRemains.isEmpty { self.remainsOrder = .newest }
                else if self.remainsOrder == .newest { self.remainsOrder = .standard(.nameAsc) }
                self.selectedDeps.formIntersection(self.visibleRemains.filter(self.canRemoveRemains).map(\.id))
                self.startupNotes = startup.notes
                self.defaults = defaults
                self.scanAccess = scanAccess
                self.updater.updateInventory(apps, exclusions: self.preferences.exclusions(in: .updates))
                self.networkMonitor.updateNames(from: apps)
                if resetApplicationFocus { self.focusedAppID = nil }
                self.scanning = false; self.progress = 1; self.rescanCount += 1
                self.refreshInventorySort(previousFocus: previousFocus)
                self.scanText = "\(apps.count) 个应用，\(remains.count) 个关联文件"
                self.scanAfterSettings()
                self.readStartupBackground()
            }
        }
    }

    func scanAfterSettings() {
        if (settingsNeedScan || installationsNeedScan) && !showPreferences && !showRemove { scan() }
    }

    func openDiskAccessSettings() {
        preferencesSection = .diskAccess
        showPreferences = true
    }

    func rescanAfterCheckingDiskAccess() {
        settingsNeedScan = true
        showPreferences = false
    }

    var blockedScanFolderCount: Int {
        switch tab {
        case .applications: return scanAccess.blocked(in: .applications).count
        case .remains:
            return Set(scanAccess.blocked(in: .applications) + scanAccess.blocked(in: .remains)).count
        case .extensions: return scanAccess.blocked(in: .extensions).count
        default: return 0
        }
    }

    private func reconcileRemovalSelection(apps: [AppRecord], remains newRemains: [DepRecord]) {
        reconcileApplicationSelection(from: applicationRows, to: applicationRows(from: apps, using: preferences))
        let previousRemains = Dictionary(remains.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        selectedDeps.formIntersection(newRemains.lazy.filter { file in
            guard let previous = previousRemains[file.id] else { return false }
            return file.matchesRemovalPath(previous) && RemainsGroup.sourceID(file) == RemainsGroup.sourceID(previous)
        }.map(\.id))
    }

    private func reconcileApplicationSelection(from previousRows: [AppRecord], to nextRows: [AppRecord]) {
        guard !selectedAppBundles.isEmpty || !selectedAssociated.isEmpty else { return }
        let previous = Dictionary(uniqueKeysWithValues: previousRows.map { ($0.id, $0) })
        var checked = [String: AppInstallation]()
        for row in previousRows {
            if selectedAppBundles.contains(row.id), let target = row.removalTarget {
                checked[row.id] = AppInstallation(target: target, revision: row.bundleRevision)
            }
            for copy in row.copies where selectedAssociated.contains(copy.path.path) {
                guard let target = row.dependencies.first(where: { $0.id == copy.path.path })?.removalTarget else { continue }
                checked[copy.path.path] = AppInstallation(target: target, revision: copy.bundleRevision)
            }
        }
        var bundles = Set<String>()
        var dependencies = Set<String>()
        for row in nextRows where canRemove(row) {
            if let target = row.removalTarget,
               checked[row.id] == AppInstallation(target: target, revision: row.bundleRevision) {
                bundles.insert(row.id)
            }
            let copies = Dictionary(uniqueKeysWithValues: row.copies.map { ($0.path.path, $0.bundleRevision) })
            let old = previous[row.id]
            let samePrimary = row.removalTarget != nil && row.removalTarget == old?.removalTarget && row.bundleRevision == old?.bundleRevision
            let oldFiles = Dictionary((old?.dependencies ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let oldCopyPaths = Set((old?.copies ?? []).map { $0.path.path })
            for file in removableDependencies(row) {
                if let revision = copies[file.id], let target = file.removalTarget {
                    if checked[file.id] == AppInstallation(target: target, revision: revision) { dependencies.insert(file.id) }
                } else if samePrimary, selectedAssociated.contains(file.id), let previousFile = oldFiles[file.id],
                          !oldCopyPaths.contains(file.id), file.matchesRemovalPath(previousFile) {
                    dependencies.insert(file.id)
                }
            }
        }
        selectedAppBundles = bundles
        selectedAssociated = dependencies
    }

    func resetPreferences() {
        preferences = OrganizerPreferences()
        UserDefaults.standard.removeObject(forKey: UpdateCenter.automaticKey)
        networkMonitor.pause()
    }

    func refreshStartup() {
        guard !scanning && !startupWorking else { return }
        cancelStartupBackground()
        startupWorking = true
        let apps = applications
        Task {
            let result = await Task.detached(priority: .userInitiated) { StartupInventory.read(apps: apps) }.value
            finishStartupRefresh(result)
        }
    }

    private func finishStartupRefresh(_ result: StartupInventory) {
        startup = result.items
        startupNotes = result.notes
        startupWorking = false
        scanAfterSettings()
        readStartupBackground()
    }

    private func readStartupBackground() {
        guard tab == .startup, !scanning, !startupWorking, startupBackgroundTask == nil else { return }
        let local = StartupInventory(items: startup, notes: startupNotes)
        startupBackgroundTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) { await local.includingBackgroundDiagnostics() }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.startup = result.items
            self.startupNotes = result.notes
            self.startupBackgroundTask = nil
        }
    }

    fileprivate func cancelStartupBackground() {
        guard let job = startupBackgroundTask else { return }
        job.cancel()
        startupBackgroundTask = nil
    }

    func performStartup(_ request: StartupRequest) {
        guard !scanning && !startupWorking, let action = request.item.action else { return }
        if case (.remove, .agent) = (request.change, action) {
            if let historyError {
                startupError = "无法读取移除历史。\(historyError)"
                return
            }
            do { try persistHistory() }
            catch {
                startupError = "无法写入移除历史。\(error.localizedDescription)"
                return
            }
        }
        cancelStartupBackground()
        startupWorking = true
        let apps = applications
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                var record: RemovalEntry?
                var error: String?
                do {
                    switch (request.change, action) {
                    case (.toggle(let enabled), .agent(let agent)):
                        try agent.setEnabled(enabled, home: home)
                    case (.toggle(let enabled), .login(let item)):
                        try StartupLoginList(home: home).setEnabled(enabled, item: item)
                    case (.remove, .agent(let agent)):
                        record = try agent.remove(home: home)
                    case (.remove, .login(let item)):
                        try StartupLoginList(home: home).remove(item)
                    }
                } catch let failure {
                    error = failure.localizedDescription
                }
                return (StartupInventory.read(apps: apps, home: home), record, error)
            }.value
            if let record = result.1 {
                appendHistory(record)
                do { try persistHistory() }
                catch { startupError = "启动项已移到废纸篓，写入移除记录失败。\(error.localizedDescription)" }
            }
            if let error = result.2 { startupError = error }
            finishStartupRefresh(result.0)
        }
    }

    func toggle(_ app: AppRecord) {
        guard canRemove(app) else { return }
        focusedAppID = app.id
        let checked = removalCheck(for: app) != .all
        setBundleChecked(checked, for: app)
        setDependenciesChecked(checked, files: app.dependencies, for: app)
    }

    func canSelectFocusedApp(includeBundle: Bool) -> Bool {
        guard tab == .applications, expertMode, !scanning, let app = selectedApp, canRemove(app) else { return false }
        if includeBundle && !isBundleChecked(app) { return true }
        return removableDependencies(app).contains { !selectedAssociated.contains($0.id) }
    }

    func selectFocusedApp(includeBundle: Bool) {
        guard canSelectFocusedApp(includeBundle: includeBundle), let app = selectedApp else { return }
        if includeBundle { setBundleChecked(true, for: app) }
        setDependenciesChecked(true, files: app.dependencies, for: app)
    }

    func selectAll() {
        switch tab {
        case .applications:
            let apps = visibleApps.filter(canRemove)
            selectedAppBundles = Set(apps.map(\.id))
            selectedAssociated = Set(apps.flatMap(removableDependencies).map(\.id))
        case .remains:
            setRemainsChecked(true, files: remainsSections.flatMap(\.groups).flatMap(\.files))
        case .extensions:
            setExtensionsChecked(true, items: extensionMatches)
        default: break
        }
    }

    func deselectAll() {
        if tab == .extensions {
            selectedExtensionIDs.removeAll()
            return
        }
        selectedAppBundles.removeAll()
        selectedDeps.removeAll()
        selectedAssociated.removeAll()
        selectedHistory.removeAll()
    }

    func removeSelected() {
        guard canOpenAppReview && !scanning else { return }
        switch tab {
        case .applications:
            let selected = applicationRows.filter { appHasRemovalSelection($0) && canRemove($0) }
            previewRemoval(selected.flatMap { removalItems(for: $0, includeAll: false) })
        case .remains:
            previewRemoval(selectedRemains.map {
                RemovalPreviewItem(path: $0.path, size: $0.size, itemCount: $0.counts.total,
                                   remainsSource: RemainsGroup.sourceID($0),
                                   owner: $0.finderAlias == nil ? $0.remainsOrigin.map { origin in
                                       if let source = origin.shortPreferenceSource {
                                           return .shortPreference(identifier: origin.identifier, sourceDomain: source)
                                       }
                                       return .remainingFile(origin.identifier)
                                   } : nil,
                                   scannedTarget: $0.removalTarget, finderAlias: $0.finderAlias)
            })
        case .extensions:
            previewExtensions(visibleExtensions.filter { selectedExtensionIDs.contains($0.id) })
        default:
            return
        }
    }

    func previewAppRemoval(_ app: AppRecord) {
        guard canOpenAppReview && !scanning && canRemove(app) else { return }
        previewRemoval(removalItems(for: app, includeAll: !expertMode || !appHasRemovalSelection(app)))
    }

    private func removalItems(for app: AppRecord, includeAll: Bool) -> [RemovalPreviewItem] {
        guard let target = app.removalTarget, target.isCurrent else {
            reviewMessage = "应用的位置已变化，请重新扫描后选择。"
            return []
        }
        let source = AppInstallation(target: target, revision: app.bundleRevision)
        guard source.matches() else {
            reviewMessage = "应用的标识或版本已变化，请重新扫描后选择。"
            return []
        }
        var items: [RemovalPreviewItem] = []
        if includeAll || selectedAppBundles.contains(app.id) {
            items.append(RemovalPreviewItem(path: app.path, size: app.size, scannedTarget: target, applications: [source]))
        }
        items += removableDependencies(app).filter { includeAll || selectedAssociated.contains($0.id) }
            .compactMap { item in
                if let alias = item.finderAlias, let linked = alias.application {
                    return RemovalPreviewItem(path: item.path, size: item.size, itemCount: item.counts.total,
                                              scannedTarget: alias.file, applications: [linked], finderAlias: alias)
                }
                if let dock = item.dockItem {
                    guard let copy = app.installations.first(where: { $0.path.path == dock.url.path }),
                          let target = RemovalTarget(copy.path), target.identity == copy.identity else { return nil }
                    let installation = AppInstallation(target: target, revision: copy.bundleRevision)
                    return RemovalPreviewItem(path: item.path, size: item.size, itemCount: item.counts.total,
                                              dockItem: dock, applications: [installation])
                }
                var applications = [source]
                if let target = item.removalTarget,
                   let copy = app.copies.first(where: { $0.path.path == target.url.path }) {
                    applications.append(.init(target: target, revision: copy.bundleRevision))
                }
                return RemovalPreviewItem(path: item.path, size: item.size, itemCount: item.counts.total,
                                          ownedLock: item.ownedLock, dockItem: item.dockItem,
                                          owner: .registeredApplications(item.helperIdentifiers),
                                          scannedTarget: item.removalTarget, applications: applications)
            }
        return items
    }

    private var canOpenAppReview: Bool {
        !openingReview && !showRemove && !showPreferences && !showAbout && !showLicense &&
            !showTrialResults && permissionsApp == nil && infoApp == nil && startupRequest == nil
    }

    var canStartReset: Bool { canOpenAppReview && !scanning }

    func managePermissions(for app: AppRecord) {
        guard canOpenAppReview && !scanning else { return }
        permissionsApp = app
    }

    func canAcceptDrop(_ files: [URL]) -> Bool {
        canOpenAppReview && !scanning && files.contains { url in
            !TrashFolderWatcher.contains(url) && preferences.mayRemove(url)
        }
    }

    func acceptDrop(_ files: [URL]) -> Bool {
        guard canAcceptDrop(files) else { return false }
        let eligible = appReviewInputs(files)
        guard !eligible.isEmpty else { return false }
        prepareAppReview(eligible, origin: .drop)
        return true
    }

    func resetApps(_ files: [URL]) {
        guard canStartReset else { return }
        let eligible = appReviewInputs(files)
        guard !eligible.isEmpty else {
            reviewMessage = "没有找到可重置的应用程序。"
            return
        }
        prepareAppReview(eligible, origin: .reset)
    }

    private func appReviewInputs(_ files: [URL]) -> [AppRemovalReview.Input] {
        files.compactMap { url -> AppRemovalReview.Input? in
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            guard url.isFileURL, canonical.pathExtension.lowercased() == "app",
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  !TrashFolderWatcher.contains(canonical),
                  preferences.mayRemove(canonical), let target = RemovalTarget(canonical), target.identity.isDirectory else { return nil }
            return .init(target: target, original: canonical)
        }
    }

    var canReviewTrashOffers: Bool { canOpenAppReview && !scanning && !trashOffers.isEmpty }

    func reviewTrashOffers() {
        pruneTrashOffers()
        guard canReviewTrashOffers else { return }
        let inputs = trashOffers.map(\.input)
        trashOffers.removeAll()
        prepareAppReview(inputs, origin: .trash)
    }

    var canReviewTrashAssistantItems: Bool { !scanning && rescanCount > 0 && canOpenAppReview }

    func reviewTrashAssistantItems(_ requests: [AppRemovalReview.Input]) -> Bool {
        guard canReviewTrashAssistantItems else { return false }
        guard preferences.watchesTrash else {
            reviewMessage = "废纸篓提醒已关闭。"
            return true
        }
        let requested = Set(requests.map { $0.target.identity })
        let newTargets = trashWatcher.collectNewItems { [weak self] in self?.trashWatchingUnavailable = $0 }
        offerTrashReview(newTargets.filter { !requested.contains($0.identity) })
        let inputs = requests.compactMap { trashReviewInput($0.target, original: $0.original) }
        guard !inputs.isEmpty else {
            reviewMessage = "废纸篓项目已变化，请重新检查。"
            return true
        }
        let identities = Set(inputs.map { $0.target.identity })
        trashOffers.removeAll { identities.contains($0.id) }
        prepareAppReview(inputs, origin: .trash)
        return true
    }

    func acceptForwardedTrashReminders(for parent: URL) {
        guard preferences.watchesTrash, canReviewTrashAssistantItems, trashInspectionTask == nil else { return }
        let requests = TrashAssistantHandoff.takeForwardedReminders(for: parent)
        guard !requests.isEmpty else { return }
        var originals: [FileIdentity: URL] = [:]
        for request in requests {
            if let original = request.original { originals[request.target.identity] = original }
        }
        trashOffers.removeAll { originals[$0.id] != nil }
        let newTargets = trashWatcher.collectNewItems { [weak self] in self?.trashWatchingUnavailable = $0 }
        offerTrashReview(requests.map(\.target) + newTargets, originalLocations: originals)
    }

    func dismissTrashOffers() {
        dismissedTrashTargets.formUnion(trashOffers.map(\.input.target))
        trashOffers.removeAll()
    }

    func deferTrashReviews(for parent: URL) throws {
        guard preferences.watchesTrash else { return }
        let newTargets = trashTargetsDuringRemoval + trashWatcher.collectNewItems()
        let openReview: [AppRemovalReview.Input]
        if showRemove, removalProgress == nil, removalBatch == nil,
           let review = appRemovalReview, review.origin == .trash {
            openReview = review.groups.filter { !$0.items.isEmpty }.map(\.input)
        } else {
            openReview = []
        }
        let unresolved = preparingTrashReview + openReview + trashOffers.map(\.input)
        let queued = unresolved + trashInspecting + trashInspectionQueue
        var seen = Set<FileIdentity>()
        let requests = (queued + newTargets.map { .init(target: $0, original: nil) }).compactMap { request -> AppRemovalReview.Input? in
            guard seen.insert(request.target.identity).inserted else { return nil }
            return trashReviewInput(request.target, original: request.original)
        }
        try TrashAssistantHandoff.deferReview(requests, for: parent)
    }

    func stopTrashWatcher() {
        trashWatcher.stop()
        trashInspectionTask?.cancel()
        trashInspectionTask = nil
        trashInspectionQueue.removeAll()
        trashInspecting.removeAll()
    }

    private func syncTrashWatcher() {
        trashWatchingUnavailable = false
        guard preferences.watchesTrash else {
            stopTrashWatcher()
            dismissedTrashTargets.removeAll()
            trashOffers.removeAll()
            trashTargetsDuringRemoval.removeAll()
            _ = TrashAssistantHandoff.takeForwardedReminders(for: Bundle.main.bundleURL)
            return
        }
        trashWatcher.start(onChange: { [weak self] in self?.offerTrashReview($0) },
                           onAvailabilityChange: { [weak self] unavailable in self?.trashWatchingUnavailable = unavailable },
                           afterPoll: { [weak self] in self?.acceptForwardedTrashReminders(for: Bundle.main.bundleURL) })
    }

    private func offerTrashReview(_ targets: [RemovalTarget], originalLocations: [FileIdentity: URL] = [:]) {
        pruneTrashOffers()
        dismissedTrashTargets = dismissedTrashTargets.filter { trashWatcher.canInspect($0) && $0.isCurrent }
        if removalProgress != nil {
            trashTargetsDuringRemoval.append(contentsOf: targets)
            return
        }
        var queued = Set(trashOffers.map(\.id) + (trashInspecting + trashInspectionQueue).map { $0.target.identity })
        for target in targets where !dismissedTrashTargets.contains(target) {
            guard queued.insert(target.identity).inserted,
                  let input = trashReviewInput(target, original: originalLocations[target.identity]) else { continue }
            trashInspectionQueue.append(input)
        }
        inspectTrashOffers()
    }

    private func trashReviewInput(_ target: RemovalTarget, original suggestedOriginal: URL? = nil) -> AppRemovalReview.Input? {
        guard target.isCurrent, target.identity.isDirectory, target.url.pathExtension.lowercased() == "app",
              trashWatcher.canInspect(target), TrashFolderWatcher.contains(target.url), !trackedTrashTarget(target),
              preferences.mayRemove(target.url) else { return nil }
        let known = applications.lazy.flatMap(\.installations).first { $0.identity == target.identity }
        let original = known?.path ?? previousAppLocations[target.identity]
        guard known?.removable != false, original.map(preferences.mayRemove) != false,
              suggestedOriginal.map(preferences.mayRemove) != false else { return nil }
        return .init(target: target, original: original ?? suggestedOriginal)
    }

    private func trackedTrashTarget(_ target: RemovalTarget) -> Bool {
        removals.contains { !$0.restored && $0.trashed?.identity == target.identity && $0.trashed?.url.path == target.url.path }
    }

    private func pruneTrashOffers() {
        let eligible = trashOffers.filter { offer in
            trashWatcher.canInspect(offer.input.target) && offer.input.target.isCurrent &&
                offer.input.original.map(preferences.mayRemove) != false
        }
        if eligible.count != trashOffers.count { trashOffers = eligible }
    }

    private func inspectTrashOffers() {
        guard trashInspectionTask == nil, !trashInspectionQueue.isEmpty else { return }
        let inputs = trashInspectionQueue
        trashInspectionQueue.removeAll()
        trashInspecting = inputs
        let installed = applications
        let dock = self.dock
        trashInspectionTask = Task { [weak self] in
            let review = await Task.detached(priority: .utility) {
                Scanner.shared.removalReview(for: inputs, origin: .trash, installed: installed, dock: dock)
            }.value
            guard !Task.isCancelled, let self, self.preferences.watchesTrash else { return }
            self.trashInspectionTask = nil
            self.trashInspecting.removeAll()
            self.pruneTrashOffers()
            let existing = Set(self.trashOffers.map(\.id))
            let newOffers = review.groups.compactMap { group -> TrashReviewOffer? in
                let input = group.input
                guard !existing.contains(input.target.identity), self.trashWatcher.canInspect(input.target),
                      input.target.isCurrent, !self.trackedTrashTarget(input.target),
                      input.original.map(self.preferences.mayRemove) != false else { return nil }
                let items = group.items.filter { item in
                    guard self.preferences.mayRemove(item.target.url) else { return false }
                    if case .file(let target) = item.target { return target.isCurrent }
                    return true
                }
                guard !items.isEmpty else { return nil }
                return TrashReviewOffer(input: input, name: group.app.name,
                                        bytes: items.reduce(0) { $0 + $1.size }, itemCount: items.count)
            }
            if !newOffers.isEmpty { self.trashOffers.append(contentsOf: newOffers) }
            self.inspectTrashOffers()
        }
    }

    private func prepareAppReview(_ inputs: [AppRemovalReview.Input], origin: AppRemovalReview.Origin) {
        var seen = Set<FileIdentity>()
        let unique = inputs.filter { seen.insert($0.target.identity).inserted }
        let installed = applications
        let dock = self.dock
        if origin == .trash { preparingTrashReview = unique }
        openingReview = true
        reviewMessage = nil
        resetReviewError = nil
        Task {
            let review = await Task.detached(priority: .userInitiated) {
                Scanner.shared.removalReview(for: unique, origin: origin, installed: installed, dock: dock)
            }.value
            if origin == .trash { preparingTrashReview.removeAll() }
            openingReview = false
            guard canOpenAppReview else {
                if origin == .trash && preferences.watchesTrash {
                    let originals = Dictionary(uniqueKeysWithValues: unique.compactMap { input in
                        input.original.map { (input.target.identity, $0) }
                    })
                    offerTrashReview(unique.map(\.target), originalLocations: originals)
                } else if origin == .drop {
                    reviewMessage = "请关闭当前窗口中的对话框，再拖入应用。"
                } else {
                    reviewMessage = "请关闭当前对话框，再重置应用程序。"
                }
                return
            }
            var itemIDs = Set<String>()
            let groups = review.groups.compactMap { group -> AppRemovalReview.Group? in
                guard group.input.target.isCurrent, group.input.original.map(preferences.mayRemove) != false,
                      origin != .trash || trashWatcher.canInspect(group.input.target) else { return nil }
                let eligible = group.items.filter { preferences.mayRemove($0.target.url) }
                itemIDs.formUnion(eligible.map(\.id))
                return .init(app: group.app, input: group.input, items: eligible)
            }
            guard !itemIDs.isEmpty else {
                switch origin {
                case .trash: reviewMessage = "没有找到可移除的关联文件。"
                case .drop: reviewMessage = "没有找到可移除的应用。"
                case .reset: reviewMessage = "没有找到可重置的数据。"
                }
                return
            }
            guard origin != .trash || preferences.watchesTrash else { return }
            appRemovalReview = .init(origin: origin, groups: groups)
            reviewSelection = itemIDs
            removalPreview = []
            dockPreview = []
            removalTargets = [:]
            previewItems = [:]
            dockApplications = [:]
            restoring = false
            previewRemovalMethod = preferences.removal
            lastRemoved = ""
            showRemove = true
        }
    }

    func endRemovalSheet() {
        guard removalProgress == nil else { return }
        cancelRunningRemoval()
        removalBatch = nil
        restoreBatch = nil
        restoreIDs = []
        removalFailures = []
        removalPreview = []
        dockPreview = []
        removalTargets = [:]
        previewItems = [:]
        dockApplications = [:]
        appRemovalReview = nil
        reviewSelection.removeAll()
        resetReviewError = nil
        scanAfterSettings()
    }

    private func mayRemove(_ path: URL, remainsSource: String?) -> Bool {
        remainsSource.map(preferences.excludesRemains) != true && preferences.mayRemove(path)
    }

    private func preservingSharedApplicationFiles(in files: [RemovalPreviewItem],
                                                 additionalApplications: [AppRecord] = []) -> [RemovalPreviewItem] {
        let selected = Dictionary(grouping: files.compactMap(\.applicationBundle), by: \.revision.identifier)
        let applicable = files.compactMap { file -> RemovalPreviewItem? in
            guard let linked = file.finderAlias?.application,
                  let bundles = selected[linked.revision.identifier] else { return file }
            guard bundles.contains(where: { $0.target.identity == linked.target.identity }) else { return nil }
            var checked = file
            checked.removesAliasApplication = true
            return checked
        }
        if applicable.count != files.count { reviewMessage = "已保留指向其他应用副本的别名。" }
        let selectedIDs = Set(selected.keys)
        let sharedIDs = Set(files.flatMap { file -> Set<String> in
            let owners = file.associatedApplicationIDs
            return owners.isDisjoint(with: selectedIDs) ? [] : owners
        })
        guard !sharedIDs.isEmpty else { return applicable }
        let installed = Dictionary(grouping: (applications + additionalApplications).flatMap(\.installations),
                                   by: \.bundleRevision.identifier)
        let knownPaths = installed.mapValues { $0.map(\.path) }
        let surviving = sharedIDs.filter { identifier in
            let removing = Set(selected[identifier, default: []].map { $0.url.path })
            return Scanner.shared.hasInstalledCopy(withIdentifier: identifier, knownAt: knownPaths[identifier] ?? [],
                                                   excluding: removing)
        }
        let remaining = applicable.compactMap { file -> RemovalPreviewItem? in
            let owners = file.associatedApplicationIDs
            guard !owners.isDisjoint(with: selectedIDs),
                  case .registeredApplications(let helpers)? = file.owner else { return file }
            guard surviving.isDisjoint(with: owners) else { return nil }
            // Validate a process-owned lock while its planned executable is still in place.
            guard file.ownedLock == nil else { return file }
            var checked = file
            let paths = Dictionary(uniqueKeysWithValues: owners.map { ($0, knownPaths[$0] ?? []) })
            checked.owner = .sharedApplicationFiles(knownPaths: paths, helpers: helpers)
            return checked
        }
        if remaining.count < applicable.count { reviewMessage = "检测到其他安装，已保留共享关联文件。" }
        return remaining
    }

    private func previewRemoval(_ items: [RemovalPreviewItem]) {
        guard removalProgress == nil else { return }
        var seen: Set<URL> = []
        var seenDock = Set<String>()
        let allowed = items.filter { mayRemove($0.path, remainsSource: $0.remainsSource) }
        let changed = Set(Set(allowed.flatMap(\.applications)).filter { !$0.matches() })
        let current = allowed.filter { !$0.applications.contains(where: changed.contains) }
        let paths = current.filter { $0.dockItem == nil }
        let staleAliases = Set(paths.filter { $0.finderAlias?.matches() == false }.map(\.path))
        let files = preservingSharedApplicationFiles(in: paths.filter {
            !staleAliases.contains($0.path) && $0.scannedTarget?.isCurrent == true && seen.insert($0.path).inserted
        })
        if !staleAliases.isEmpty { reviewMessage = "部分别名已变化，请重新扫描后选择。" }
        if paths.contains(where: { $0.scannedTarget?.isCurrent != true }) {
            reviewMessage = "部分文件的位置已变化，请重新扫描后选择。"
        }
        if current.count != allowed.count { reviewMessage = "部分应用的标识或版本已变化，请重新扫描后选择。" }
        let dockItems = current.compactMap { item -> (DockItem, [AppInstallation])? in
            guard let dock = item.dockItem, seenDock.insert(dock.id).inserted else { return nil }
            return (dock, item.applications)
        }
        setRemovalDockPreview(dockItems, removing: allowed)
        removalPreview = files.map(\.path)
        guard !removalPreview.isEmpty || !dockPreview.isEmpty else { return }
        restoring = false
        previewRemovalMethod = preferences.removal
        removalTargets = [:]
        previewItems = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        for item in files { removalTargets[item.path] = item.scannedTarget }
        lastRemoved = ""
        showRemove = true
    }

    private func setRemovalDockPreview(_ candidates: [(DockItem, [AppInstallation])],
                                        removing files: [RemovalPreviewItem]) {
        let bundles = Dictionary(grouping: files.compactMap(\.applicationBundle), by: \.revision.identifier)
        let items = candidates.filter { _, installations in
            installations.allSatisfy { owner in
                guard let selected = bundles[owner.revision.identifier] else { return true }
                return selected.contains(owner)
            }
        }
        if items.count < candidates.count, reviewMessage == nil {
            reviewMessage = "已保留其他安装的 Dock 图标。"
        }
        dockPreview = items.map(\.0)
        dockApplications = Dictionary(uniqueKeysWithValues: items.map { ($0.0.id, $0.1) })
    }

    func previewRestore() {
        guard canOpenAppReview else { return }
        let entries = selectedRestorable
        guard !entries.isEmpty else { return }
        restoring = true
        restoreBatch = RestoreBatch(total: entries.count)
        setRestorePreview(entries)
        lastRemoved = ""
        showRemove = true
    }

    private func setRestorePreview(_ entries: [RemovalEntry]) {
        restoreIDs = entries.map(\.id)
        removalPreview = entries.compactMap { $0.original?.url }
        dockPreview = entries.compactMap { $0.dockRemoval?.item }
    }

    func confirmPreview() {
        guard showRemove, lastRemoved.isEmpty, !quittingRemovalApps, removalProgress == nil else { return }
        let savedPendingHistory = needsRemovalHistorySave
        if savedPendingHistory {
            guard ensureRemovalHistoryIsWritable() else { return }
            removalBatch?.historyWriteError = nil
        }
        guard prepareRemovalReview() else {
            cancelRunningRemoval()
            return
        }
        guard restoring || validateLegacySafariRemovalReview() else { return }
        if let historyError {
            lastRemoved = "无法读取移除历史。\n\(historyError)"
            cancelRunningRemoval()
            return
        }
        if !restoring {
            runningRemovalApps = activeRemovalApplications()
            removalQuitError = nil
            guard runningRemovalApps.isEmpty else { return }
        }
        guard savedPendingHistory || ensureRemovalHistoryIsWritable() else { return }
        if restoring {
            restoreBatch?.historyWriteError = nil
            removalProgress = RemovalProgress(total: restoreIDs.count)
            Task { await confirmRestore() }
        } else {
            removalProgress = RemovalProgress(total: preparedRemovalItemCount)
            Task { await confirmRemoval() }
        }
    }

    func stopRemoval() { removalProgress?.stopRequested = true }

    func retryRemoval() {
        guard showRemove, !lastRemoved.isEmpty, canRetryRemoval, removalProgress == nil else { return }
        lastRemoved = ""
        confirmPreview()
    }

    func retryRestore() {
        guard showRemove, !lastRemoved.isEmpty, canRetryRestore, removalProgress == nil else { return }
        lastRemoved = ""
        confirmPreview()
    }

    private func ensureRemovalHistoryIsWritable() -> Bool {
        do {
            try persistHistory()
            return true
        } catch {
            let message = "无法写入移除历史。\n\(error.localizedDescription)"
            if var batch = restoreBatch, restoring {
                batch.historyWriteError = "无法保存恢复记录。\n\(error.localizedDescription)"
                restoreBatch = batch
                lastRemoved = batch.summary
            } else if var batch = removalBatch {
                batch.historyWriteError = message
                removalBatch = batch
                lastRemoved = batch.summary
            } else {
                lastRemoved = message
            }
            return false
        }
    }

    private func prepareRemovalReview() -> Bool {
        if let review = appRemovalReview {
            if isRemovalRetry && (review.origin != .reset || removalPreview.isEmpty) {
                return validateReviewedApplications()
            }
            let selected = isRemovalRetry ? Set(removalPreview.map(\.path)) : reviewSelection
            let candidates = isRemovalRetry ? review.groups.filter { group in
                group.items.contains { selected.contains($0.id) }
            } : review.groups
            let groups = candidates.filter { group in
                group.input.target.isCurrent && group.input.original.map(preferences.mayRemove) != false
            }
            guard groups.count == candidates.count else {
                lastRemoved = "应用位置或排除规则已变化。请重新检查移除项目。"
                return false
            }
            let selectedGroups = groups.filter { group in group.items.contains { selected.contains($0.id) } }
            var owners: [String: Set<String>] = [:]
            var applications: [String: Set<AppInstallation>] = [:]
            for group in selectedGroups {
                let app = AppInstallation(target: group.input.target, revision: group.app.bundleRevision)
                guard app.matches() else {
                    lastRemoved = "应用的标识或版本已变化，请重新检查移除项目。"
                    return false
                }
                for item in group.items where selected.contains(item.id) {
                    applications[item.id, default: []].insert(app)
                    if review.origin == .trash, case .file = item.target {
                        owners[item.id, default: []].insert(app.revision.identifier)
                    }
                }
            }
            if review.origin == .trash {
                if Set(owners.values.flatMap { $0 }).contains(where: Scanner.shared.hasRegisteredApplication(withIdentifier:)) {
                    lastRemoved = "检测到应用的其他副本。请关闭窗口后重新检查关联文件。"
                    return false
                }
            }
            let items = selectedGroups.flatMap(\.items).filter { selected.contains($0.id) }
            guard !items.isEmpty else { return false }
            if review.origin == .reset {
                let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
                let apps = groups.filter { group in
                    group.items.contains { selected.contains($0.id) }
                }.map(\.app)
                let active = apps.filter { app in
                    running.contains { process in
                        process.bundleURL?.resolvingSymlinksInPath().path == app.path.path ||
                            (!app.bundleID.isEmpty && process.bundleIdentifier?.caseInsensitiveCompare(app.bundleID) == .orderedSame)
                    }
                }
                guard active.isEmpty else {
                    resetReviewError = "请先退出正在运行的应用：\(active.map(\.name).joined(separator: "、"))。"
                    return false
                }
                resetReviewError = nil
            }
            if isRemovalRetry { return validateReviewedApplications() }
            let occurrences = Dictionary(grouping: items, by: \.id)
            var reviewedFiles: [RemovalPreviewItem] = []
            var dockItems: [(DockItem, [AppInstallation])] = []
            for item in review.uniqueSelectedItems(in: selected) {
                let matches = occurrences[item.id, default: []]
                let locks = Set(matches.compactMap(\.ownedLock))
                let aliases = Set(matches.compactMap(\.finderAlias))
                guard matches.allSatisfy({ $0.target == item.target }), locks.count <= 1, aliases.count <= 1 else {
                    lastRemoved = "关联文件的位置或文件身份已变化，请重新检查移除项目。"
                    return false
                }
                let installations = Array(applications[item.id, default: []])
                switch item.target {
                case .dock(let tile):
                    dockItems.append((tile, installations))
                case .file(let target):
                    let registeredOwners = matches.reduce(into: owners[item.id, default: []]) {
                        $0.formUnion($1.helperIdentifiers)
                    }
                    reviewedFiles.append(RemovalPreviewItem(
                        path: target.url, size: item.size, itemCount: item.itemCount, ownedLock: locks.first,
                        owner: aliases.isEmpty ? .registeredApplications(registeredOwners) : nil,
                        scannedTarget: target, applications: installations, finderAlias: aliases.first
                    ))
                }
            }
            let preparedFiles = review.origin == .drop
                ? preservingSharedApplicationFiles(in: reviewedFiles, additionalApplications: review.groups.map(\.app))
                : reviewedFiles
            setRemovalDockPreview(dockItems, removing: review.origin == .drop ? reviewedFiles : [])
            removalPreview = preparedFiles.map(\.path)
            removalTargets = Dictionary(uniqueKeysWithValues: preparedFiles.compactMap { file in
                file.scannedTarget.map { (file.path, $0) }
            })
            previewItems = Dictionary(uniqueKeysWithValues: preparedFiles.map { ($0.path, $0) })
            guard !removalPreview.isEmpty || !dockPreview.isEmpty else { return false }
        }
        return restoring || validateReviewedApplications()
    }

    private func validateReviewedApplications() -> Bool {
        let applications = Set(previewItems.values.flatMap(\.applications) + dockApplications.values.flatMap { $0 })
        let removed = removalBatch?.removedApplications ?? []
        guard applications.allSatisfy({ $0.matches(afterRemoving: removed) }) else {
            lastRemoved = "应用的位置、标识或版本已变化，请重新检查移除项目。"
            return false
        }
        guard previewItems.values.allSatisfy({ $0.finderAlias?.matches(afterRemoving: removed) != false }) else {
            lastRemoved = "别名的目标已变化，请重新扫描后选择。"
            return false
        }
        return true
    }

    private func activeRemovalApplications() -> [RunningRemovalApplication] {
        let appTargets = removalPreview.compactMap { url -> RemovalTarget? in
            guard url.pathExtension.lowercased() == "app", mayRemove(url, remainsSource: previewItems[url]?.remainsSource),
                  let target = removalTargets[url], target.identity.isDirectory, target.isCurrent else { return nil }
            return target
        }
        var running = RunningRemovalApplication.active(for: appTargets)
        for owner in Self.activeFeishuOwners(for: removalPreview) where !running.contains(where: { $0.id == owner.id }) {
            running.append(owner)
        }
        return running
    }

    private nonisolated static func runningFeishu(for paths: [URL]) -> [NSRunningApplication] {
        guard paths.contains(where: Scanner.isFeishuProcessSupport) else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: Scanner.feishuBundleID)
            .filter { !$0.isTerminated }
    }

    private nonisolated static func activeFeishuOwners(for paths: [URL]) -> [RunningRemovalApplication] {
        let targets = runningFeishu(for: paths)
            .reduce(into: [String: RemovalTarget]()) { targets, app in
                guard let bundle = app.bundleURL?.resolvingSymlinksInPath(),
                      let target = RemovalTarget(bundle), target.identity.isDirectory else { return }
                targets[bundle.path] = target
            }
        return RunningRemovalApplication.active(for: Array(targets.values))
    }

    func cancelRunningRemoval() {
        removalQuitTask?.cancel()
        removalQuitTask = nil
        quittingRemovalApps = false
        runningRemovalApps = []
        removalQuitError = nil
    }

    func forceQuitForRemoval() {
        guard showRemove, lastRemoved.isEmpty, !quittingRemovalApps, !runningRemovalApps.isEmpty,
              removalProgress == nil else { return }
        guard prepareRemovalReview() else {
            cancelRunningRemoval()
            return
        }
        let active = activeRemovalApplications()
        if active.isEmpty {
            confirmPreview()
            return
        }
        guard active.allSatisfy({ app in runningRemovalApps.contains(where: { $0.matches(app) }) }) else {
            runningRemovalApps = active
            removalQuitError = "正在运行的进程已变化。请检查应用列表后再继续。"
            return
        }
        guard ensureRemovalHistoryIsWritable() else {
            cancelRunningRemoval()
            return
        }
        quittingRemovalApps = true
        removalQuitError = nil
        for app in active { _ = app.process.forceTerminate() }

        removalQuitTask = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(8)
            while active.contains(where: { !$0.process.isTerminated }) && ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
            guard !Task.isCancelled, let self, self.showRemove else { return }
            self.removalQuitTask = nil
            self.quittingRemovalApps = false
            self.confirmPreview()
            if !self.runningRemovalApps.isEmpty {
                self.removalQuitError = "仍有应用在运行。退出后可以继续移除。"
            }
        }
    }

    private nonisolated static func removeFile(_ target: RemovalTarget, permanent: Bool,
                                               item: RemovalPreviewItem?, removed: Set<FileIdentity>,
                                               safariRegistry: LegacySafariRegistry?, waitsForOwnerRetry: Bool) -> FileRemovalResult {
        guard item?.applications.allSatisfy({ $0.matches(afterRemoving: removed) }) != false else {
            return .failed("应用的位置、标识或版本已变化，请重新检查移除项目。", retryable: false)
        }
        guard item?.owner?.isInstalled != true else {
            if waitsForOwnerRetry { return .failed("相关应用移除后可重试此文件。", retryable: true) }
            return .failed("已检测到使用此文件的应用，请重新扫描。", retryable: false)
        }
        if let alias = item?.finderAlias {
            if item?.removesAliasApplication == true, let owner = alias.application, !removed.contains(owner.target.identity) {
                return .failed("别名指向的应用尚未移除。", retryable: true)
            }
            guard alias.matches(afterRemoving: removed) else {
                return .failed("别名的目标已变化，请重新扫描后选择。", retryable: false)
            }
        }
        guard target.isCurrent else { return .failed("项目位置已变化，请重新检查。", retryable: false) }
        guard safariRegistry?.isCurrent != false else {
            return .failed("旧版 Safari 扩展的注册记录已变化，请重新扫描。", retryable: false)
        }
        guard item?.ownedLock?.isCurrent != false else { return .failed("锁文件的所属进程已变化。", retryable: false) }
        if !runningFeishu(for: [target.url]).isEmpty {
            return .failed("飞书正在使用此文件，请退出飞书后重试。", retryable: true)
        }
        guard !permanent || target.identity.isSymbolicLink || FileManager.default.isDeletableFile(atPath: target.url.path) else {
            return .failed("当前无法从此位置移除项目。", retryable: true)
        }
        do {
            if permanent {
                if target.identity.isSymbolicLink { try target.unlinkSymbolicLink() }
                else { try FileManager.default.removeItem(at: target.url) }
                return .removed(trashed: nil)
            }
            var trash: NSURL?
            try FileManager.default.trashItem(at: target.url, resultingItemURL: &trash)
            return .removed(trashed: trash.flatMap {
                target.identity.isSymbolicLink ? RemovalTarget(symbolicLinkAt: $0 as URL) : RemovalTarget($0 as URL)
            })
        } catch {
            return .failed(error.localizedDescription, retryable: target.isCurrent)
        }
    }

    private func confirmRemoval() async {
        var removed = Set<String>()
        let dockCount = dockPreview.count
        var batch = removalBatch ?? RemovalBatch(fileCount: preparedRemovalItemCount - dockCount, dockCount: dockCount,
                                                 permanent: previewRemovalMethod == .permanent)
        if removalBatch == nil {
            let extensions = Set(previewItems.values.compactMap(\.legacySafari))
            if let first = extensions.first {
                let pending = Dictionary(uniqueKeysWithValues: extensions.map { item in (item, Set(item.files.map(\.url))) })
                batch.legacySafari = LegacySafariRemovalBatch(registry: first.registry, pendingFiles: pending)
            }
        }
        batch.historyWriteError = nil
        let permanent = batch.permanent
        let dockDeferred = dockCount > 0 && removalProgress?.stopRequested == true
        var removedDockCount = 0
        if dockCount > 0 && !dockDeferred {
            var archived: [RemovalEntry] = []
            do {
                let items = dockPreview.filter { item in
                    guard dockApplications[item.id]?.allSatisfy({ $0.matches(afterRemoving: batch.removedApplications) }) != false else {
                        batch.notices.append("应用的位置、标识或版本已变化。\(item.name)")
                        return false
                    }
                    if preferences.mayRemove(item.url) { return true }
                    batch.notices.append("排除列表保护此项目。\(item.name)")
                    return false
                }
                let changes = try dock.remove(items) { backups in
                    let entries = backups.map {
                        RemovalEntry(id: UUID(), session: batch.id, date: batch.date, size: 0, original: nil,
                                     trashed: nil, restored: false, dockRemoval: $0)
                    }
                    replaceHistory(try history.save(adding: entries))
                    archived = entries
                }
                removedDockCount = changes.count
                let ids = Set(changes.map(\.item.id))
                removed.formUnion(ids)
                batch.notices += items.filter { !ids.contains($0.id) }.map { "Dock 图标已变化。\($0.name)" }
            } catch {
                batch.notices.append("Dock · \(error.localizedDescription)")
                let unchanged = Set(archived.filter { restoreStatus(for: $0) == .dockPresent }.map(\.id))
                if !unchanged.isEmpty {
                    do {
                        replaceHistory(try history.save(dropping: unchanged))
                    } catch {
                        batch.notices.append("无法清理未执行的 Dock 移除记录。\(error.localizedDescription)")
                    }
                }
            }
            removalProgress?.processed += dockCount
        }
        // Check a lock against its owning executable before moving that app bundle.
        let locks = removalPreview.filter { previewItems[$0]?.ownedLock != nil }
        let files = removalPreview.filter { previewItems[$0]?.ownedLock == nil }
        let bundles = files.filter { previewItems[$0]?.applicationBundle != nil }
        let otherFiles = files.filter { previewItems[$0]?.applicationBundle == nil }
        let pending = Set(removalPreview)
        var attempted = Set<URL>()
        var retryable = Set<URL>()
        let registrationRetries = Set(batch.legacySafari?.ready.map(\.archive.url) ?? [])
        var failures = removalFailures.filter { !pending.contains($0.url) && !registrationRetries.contains($0.url) }
        for url in locks + bundles + otherFiles {
            if removalProgress?.stopRequested == true { break }
            let item = previewItems[url]
            let itemCount = item?.itemCount ?? 1
            removalProgress?.currentPath = url.path
            attempted.insert(url)
            defer { removalProgress?.processed += itemCount }
            guard mayRemove(url, remainsSource: item?.remainsSource) else {
                failures.append(.init(url: url, message: "排除列表保护此项目。"))
                continue
            }
            guard let target = removalTargets[url], target.isCurrent else {
                failures.append(.init(url: url, message: "项目位置已变化，请重新检查。"))
                continue
            }
            if target.identity.isDirectory, url.pathExtension.lowercased() == "app",
               !RunningRemovalApplication.active(for: [target]).isEmpty {
                failures.append(.init(url: url, message: "应用程序正在运行，请退出后重试。"))
                retryable.insert(url)
                continue
            }
            let applications = item?.applications ?? []
            let removedApplications = batch.removedApplications
            let safari = item?.legacySafari
            let safariRegistry = safari == nil ? nil : batch.legacySafari?.registry
            let waitsForOwnerRetry = item?.owner?.waitsForRetry(in: retryable) == true
            let result = await Task.detached(priority: .userInitiated) {
                Self.removeFile(target, permanent: permanent, item: item, removed: removedApplications,
                                safariRegistry: safariRegistry, waitsForOwnerRetry: waitsForOwnerRetry)
            }.value
            switch result {
            case .removed(let trashed):
                removed.insert(url.path)
                if applications.contains(where: { $0.target.identity == target.identity }) {
                    batch.removedApplications.insert(target.identity)
                }
                batch.removedFiles += itemCount
                if let safari { batch.legacySafari?.pendingFiles[safari]?.remove(url) }
                appendHistory(RemovalEntry(id: UUID(), session: batch.id, date: batch.date,
                    size: item?.size ?? 0, original: target, trashed: trashed, restored: false,
                    permanent: permanent ? true : nil, operation: appRemovalReview?.origin == .reset ? .reset : nil,
                    legacySafariRegistration: !permanent && safari?.archive == target ? safari?.registration : nil))
            case .failed(let message, let canRetry):
                failures.append(.init(url: url, message: message))
                if canRetry { retryable.insert(url) }
                continue
            }
            do { try persistHistory() }
            catch {
                batch.historyWriteError = "移除记录写入失败。\(error.localizedDescription)"
                break
            }
        }
        let notAttempted = removalPreview.filter { !attempted.contains($0) }
        batch.stopped = removalProgress?.stopRequested == true && (!notAttempted.isEmpty || dockDeferred)
        let pendingMessage = batch.historyWriteError == nil ? "停止时尚未处理。" : "请保存移除记录后继续。"
        failures += notAttempted.map { .init(url: $0, message: pendingMessage) }
        retryable.formUnion(notAttempted)
        if batch.historyWriteError == nil, var safari = batch.legacySafari {
            for extensionRemoval in safari.ready {
                let archive = extensionRemoval.archive.url
                let registry = safari.registry
                removalProgress?.currentPath = registry.target.url.path
                guard extensionRemoval.filesAreAbsent else {
                    failures.append(.init(url: archive, message: "扩展文件已重新出现，未更新 Safari 注册记录。"))
                    continue
                }
                do {
                    let updated = try await Task.detached(priority: .userInitiated) {
                        try extensionRemoval.registration.remove(matching: registry.target, contents: registry.data)
                    }.value
                    safari.registry = LegacySafariRegistry(target: updated.target, data: updated.data)
                    safari.pendingFiles.removeValue(forKey: extensionRemoval)
                } catch {
                    failures.append(.init(url: archive, message: "无法更新 Safari 注册记录。\(error.localizedDescription)"))
                }
            }
            batch.legacySafari = safari
        }
        installationsNeedScan = installationsNeedScan || applications.contains { app in
            let hasAliases = app.dependencies.contains { $0.finderAlias != nil }
            return (!app.copies.isEmpty || hasAliases) &&
                (removed.contains(app.id) || app.copies.contains { removed.contains($0.path.path) })
        }
        let previousFocus = selectedApp
        applications.removeAll { removed.contains($0.id) }
        remains.removeAll { removed.contains($0.id) }
        extensions.removeAll { removed.contains($0.id) }
        selectedAppBundles.subtract(removed)
        selectedDeps.subtract(removed)
        selectedAssociated.subtract(removed)
        selectedExtensionIDs.subtract(removed)
        for index in applications.indices {
            applications[index].copies.removeAll { removed.contains($0.path.path) }
            applications[index].dependencies.removeAll { removed.contains($0.id) }
        }
        refreshInventorySort(previousFocus: previousFocus)
        batch.removedDockIcons += removedDockCount
        if removedDockCount > 0 && !dock.reloadIfRunning() {
            batch.notices.append("Dock 设置已保存，重新登录后可看到更新。")
        }
        removalBatch = batch
        removalFailures = failures
        lastRemoved = batch.summary
        removalPreview = removalPreview.filter { retryable.contains($0) }
        if !dockDeferred {
            dockPreview = []
            dockApplications = [:]
        }
        removalTargets = removalTargets.filter { retryable.contains($0.key) }
        previewItems = previewItems.filter { retryable.contains($0.key) }
        removalProgress = nil
        if !trashTargetsDuringRemoval.isEmpty {
            let targets = trashTargetsDuringRemoval
            trashTargetsDuringRemoval.removeAll()
            offerTrashReview(targets)
        }
        if !batch.stopped && failures.isEmpty && batch.notices.isEmpty && batch.historyWriteError == nil
            && !preferences.showRemovalSummary {
            showRemove = false
        }
    }

    private func confirmRestore() async {
        var batch = restoreBatch ?? RestoreBatch(total: restoreIDs.count)
        batch.stopped = false
        var failures: [FileRemovalFailure] = []
        var restoredDock = false
        let archived = Dictionary(uniqueKeysWithValues: removals.map { ($0.id, $0) })
        let requested = restoreIDs.compactMap { archived[$0] }
        let ordered = requested.filter { $0.dockRemoval == nil } + requested.filter { $0.dockRemoval != nil }
        var restored = Set<UUID>()
        let dock = self.dock
        let history = self.history
        for entry in ordered {
            if removalProgress?.stopRequested == true { break }
            let destination = entry.original?.url ?? entry.dockRemoval?.item.url
            removalProgress?.currentPath = destination?.path
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try history.restore(entry, using: dock)
                }
            }.value
            removalProgress?.processed += 1
            switch result {
            case .failure(let error):
                if let destination {
                    failures.append(.init(url: destination, message: error.localizedDescription))
                }
                continue
            case .success(let target):
                var record = entry
                record.restored = true
                record.restoredTarget = target
                if let index = removals.firstIndex(where: { $0.id == entry.id }) { removals[index] = record }
                unwrittenRestorations.append(record)
            }
            restored.insert(entry.id)
            batch.recovered += 1
            restoredDock = restoredDock || entry.dockRemoval != nil
            selectedHistory.remove(entry.id)
            do { try persistHistory() }
            catch {
                batch.historyWriteError = "恢复记录写入失败。\(error.localizedDescription)"
                break
            }
        }
        let pending = requested.filter { !restored.contains($0.id) }
        if !failures.isEmpty, unwrittenRemovals.isEmpty, unwrittenRestorations.isEmpty,
           let latest = try? history.load() {
            replaceHistory(latest)
        }
        batch.stopped = removalProgress?.stopRequested == true && !pending.isEmpty
        if restoredDock && !dock.reloadIfRunning() { batch.dockNotice = "Dock 设置已保存，重新登录后可看到更新。" }
        restoreBatch = batch
        setRestorePreview(pending)
        removalFailures = failures
        lastRemoved = batch.summary
        removalProgress = nil
        if !restored.isEmpty { installationsNeedScan = true }
    }

    var visibleExtensions: [ExtensionRecord] {
        extensions.filter { !preferences.excludes($0.path, in: .applications) }
    }

    var extensionMatches: [ExtensionRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return visibleExtensions.filter { item in
            (extensionCategory == nil || item.kind == extensionCategory) &&
            (query.isEmpty || item.displayName.localizedCaseInsensitiveContains(query)
                || item.path.path.localizedCaseInsensitiveContains(query)
                || item.browser?.context.localizedCaseInsensitiveContains(query) == true)
        }
    }

    var hasNewestExtensions: Bool {
        !newestExtensionIDs.isEmpty && visibleExtensions.contains {
            (extensionCategory == nil || $0.kind == extensionCategory) && newestExtensionIDs.contains($0.id)
        }
    }

    var extensionSort: ExtensionSort {
        get {
            let order = extensionSorts[extensionCategory] ?? .defaultOrder(for: extensionCategory)
            return order == .newest && !hasNewestExtensions ? .defaultOrder(for: extensionCategory) : order
        }
        set { extensionSorts[extensionCategory] = newValue }
    }

    var extensionSections: [ExtensionSection] {
        ExtensionSection.display(extensionMatches, order: extensionSort, category: extensionCategory,
                                 selected: selectedExtensionIDs, newest: newestExtensionIDs)
    }

    var selectedExtensions: [ExtensionRecord] {
        visibleExtensions.filter { selectedExtensionIDs.contains($0.id) && canRemoveExtension($0) }
    }

    func markExtensionsSeen(_ items: [ExtensionRecord]) {
        newestExtensionIDs.subtract(items.map(\.id))
    }

    func canRemoveExtension(_ item: ExtensionRecord) -> Bool {
        item.removable && item.removalTarget?.url.path == item.path.path && preferences.mayRemove(item.path)
            && item.legacySafariRemoval?.cache.map { preferences.mayRemove($0.url) } != false
            && item.legacySafariRemoval.map { preferences.mayRemove($0.registry.target.url) } != false
    }

    func setExtensionsChecked(_ checked: Bool, items: [ExtensionRecord]) {
        if checked {
            let current = Set(extensions)
            selectedExtensionIDs.formUnion(items.filter { current.contains($0) && canRemoveExtension($0) }.map(\.id))
        } else {
            selectedExtensionIDs.subtract(items.map(\.id))
        }
    }

    private func updateExtensions(_ items: [ExtensionRecord]) {
        let previous = Dictionary(extensions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        extensions = items
        let visible = visibleExtensions
        selectedExtensionIDs.formIntersection(visible.filter {
            canRemoveExtension($0) && previous[$0.id]?.removalTarget == $0.removalTarget
                && previous[$0.id]?.legacySafariRemoval == $0.legacySafariRemoval
        }.map(\.id))
        // Compare with the inventory saved by the previous launch as well as
        // the previous scan in this launch, then replace the saved inventory.
        let addedKeys = extensionTracker.record(items.map(\.trackingKey))
        let added = visible.filter { addedKeys.contains($0.trackingKey) }
        newestExtensionIDs = Set(added.map(\.id))
        extensionSorts = extensionSorts.filter { $0.value != .newest }
        if !added.isEmpty { extensionSorts[nil] = .newest }
        for category in Set(added.map(\.kind)) { extensionSorts[category] = .newest }
    }

    private func previewExtensions(_ items: [ExtensionRecord]) {
        var valid: [RemovalPreviewItem] = []
        var changed: [String] = []
        for item in items {
            let safari = item.legacySafariRemoval
            guard canRemoveExtension(item), let target = item.removalTarget, isCurrentExtensionTarget(target),
                  safari?.registry.isCurrent != false, safari?.cache.map(isCurrentExtensionTarget) != false else {
                changed.append(item.id)
                continue
            }
            valid.append(RemovalPreviewItem(path: item.path, size: item.size - (safari?.cacheSize ?? 0),
                                            scannedTarget: target, legacySafari: safari))
            if let safari, let cache = safari.cache {
                valid.append(RemovalPreviewItem(path: cache.url, size: safari.cacheSize,
                                                scannedTarget: cache, legacySafari: safari))
            }
        }
        if !changed.isEmpty {
            selectedExtensionIDs.subtract(changed)
            reviewMessage = "所选扩展的位置或移除权限已变化，请重新扫描后选择。"
        }
        guard !valid.isEmpty else { return }
        previewRemoval(valid)
    }

    private func isCurrentExtensionTarget(_ target: RemovalTarget) -> Bool {
        guard target.isCurrent, preferences.mayRemove(target.url) else { return false }
        if target.identity.isSymbolicLink {
            return FileManager.default.isWritableFile(atPath: target.url.deletingLastPathComponent().path)
        }
        return FileManager.default.isDeletableFile(atPath: target.url.path)
    }

    private func validateLegacySafariRemovalReview() -> Bool {
        let files = previewItems.values.filter { $0.legacySafari != nil }
        let extensions = Set(files.compactMap(\.legacySafari))
        let registries = Set(extensions.map { removalBatch?.legacySafari?.registry ?? $0.registry }
            + (removalBatch?.legacySafari.map { [$0.registry] } ?? []))
        let hasAllFiles = removalBatch != nil || extensions.allSatisfy { item in
            item.files.allSatisfy { previewItems[$0.url]?.legacySafari == item }
        }
        guard hasAllFiles, registries.count <= 1,
              registries.allSatisfy({ $0.isCurrent && preferences.mayRemove($0.target.url) }),
              files.allSatisfy({ $0.scannedTarget.map(isCurrentExtensionTarget) == true }) else {
            lastRemoved = "旧版 Safari 扩展的注册记录、文件或移除权限已变化。请重新扫描后选择。"
            return false
        }
        return true
    }

    func removeExtension(_ item: ExtensionRecord) {
        guard canOpenAppReview && !scanning, canRemoveExtension(item), extensions.contains(item) else { return }
        previewExtensions([item])
    }

    func changeDefaultApplication(for id: DefaultRecord.ID, to url: URL) {
        guard !scanning, !defaultApplicationChanging,
              let record = defaults.first(where: { $0.id == id }), record.current?.url != url,
              let selected = record.apps.first(where: { $0.url == url }) else { return }
        guard let location = selected.currentLocation(),
              DefaultApplicationInventory.registeredApplications(for: record.type).contains(where: { $0.path == location.path }) else {
            defaultApplicationError = "应用的位置或文件类型注册已变更，请重新扫描后选择。"
            return
        }
        defaultApplicationError = nil
        defaultApplicationChanging = true
        Task {
            defer { defaultApplicationChanging = false; scanAfterSettings() }
            var failure: String?
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: location, toOpen: record.type)
            } catch {
                failure = error.localizedDescription
            }
            var actual = DefaultApplicationInventory.currentApplication(for: record.type)
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(2)
            while failure == nil, actual?.associationID != selected.associationID, clock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { break }
                actual = DefaultApplicationInventory.currentApplication(for: record.type)
            }
            if let index = defaults.firstIndex(where: { $0.id == id }) {
                defaults[index].current = actual
            }
            if let failure {
                defaultApplicationError = failure
            } else if actual?.associationID != selected.associationID {
                defaultApplicationError = "macOS 当前仍使用“\(actual?.name ?? "未设置")”打开此类型。"
            }
        }
    }

    func reveal(_ app: AppRecord) { NSWorkspace.shared.activateFileViewerSelecting([app.path]) }
    func launch(_ app: AppRecord) { NSWorkspace.shared.open(app.path) }
}

// MARK: - SwiftUI views

struct RootView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 218)
            Divider()
            VStack(spacing: 0) {
                Header()
                Divider()
                if store.blockedScanFolderCount > 0 {
                    HStack(spacing: 12) {
                        Label("有 \(store.blockedScanFolderCount) 个位置无法读取，扫描结果可能不完整。",
                              systemImage: "folder.badge.questionmark")
                        Spacer()
                        Button("检查磁盘访问权限", action: store.openDiskAccessSettings)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    Divider()
                }
                if !store.trashOffers.isEmpty {
                    HStack {
                        Label("\(store.trashOffers.count) 个应用已移到废纸篓", systemImage: "trash")
                        Spacer()
                        Button("检查关联文件") { store.reviewTrashOffers() }.disabled(!store.canReviewTrashOffers)
                        Button("忽略") { store.dismissTrashOffers() }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    Divider()
                }
                if let message = store.reviewMessage {
                    HStack {
                        Text(message)
                        Spacer()
                        Button("关闭提示") { store.reviewMessage = nil }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    Divider()
                }
                switch store.tab {
                case .applications: AppsPane()
                case .remains: RemainsPane()
                case .updates: UpdatesPane(center: store.updater)
                case .startup:
                    StartupPane().onAppear { store.refreshStartup() }
                case .network: NetworkPane(monitor: store.networkMonitor)
                case .extensions: ExtensionsPane()
                case .openWith: OpenWithPane()
                case .history: HistoryPane()
                }
                if store.tab != .history && store.tab != .startup && store.tab != .network && store.tab != .updates {
                    Divider()
                    BottomBar()
                }
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if store.draggingApps {
                ZStack {
                    Color(nsColor: .windowBackgroundColor).opacity(0.96)
                    Label("松开以检查应用及其关联文件", systemImage: "shippingbox")
                        .font(.title2.weight(.semibold))
                }
                .overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if store.openingReview {
                ProgressView("正在查找关联文件…")
                    .padding(14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .sheet(isPresented: $store.showRemove, onDismiss: store.endRemovalSheet) {
            RemoveSheet().environmentObject(store)
                .interactiveDismissDisabled(store.removalProgress != nil)
        }
        .sheet(isPresented: $store.showPreferences, onDismiss: store.scanAfterSettings) {
            PreferencesView().environmentObject(store)
        }
        .sheet(isPresented: $store.showAbout) { AboutView().environmentObject(store) }
        .sheet(isPresented: $store.showLicense) { LicenseView().environmentObject(store) }
        .sheet(isPresented: $store.showTrialResults) { TrialResultsView().environmentObject(store) }
        .sheet(item: $store.permissionsApp) { app in ApplicationPermissionsSheet(app: app) }
        .sheet(item: $store.infoApp) { app in AppInfoView(app: app) }
    }
}

struct Sidebar: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("应用整理").font(.system(size: 14, weight: .semibold))
                    Text("Swift 版").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 16)
            ForEach(Tab.allCases) { tab in
                Button { store.tab = tab } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.symbol).frame(width: 20).foregroundStyle(store.tab == tab ? .white : .primary)
                        Text(tab.rawValue).font(.system(size: 13, weight: store.tab == tab ? .semibold : .regular))
                        Spacer()
                    }
                    .padding(.horizontal, 13).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(store.tab == tab ? Color.accentColor : .clear))
                    .foregroundStyle(store.tab == tab ? .white : .primary)
                }.buttonStyle(.plain).padding(.horizontal, 8)
            }
            Spacer()
            VStack(spacing: 8) {
                if store.expertMode, store.queuedAppCount > 0 {
                    Text("已选 \(store.queuedAppCount) 个应用").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button { store.showPreferences = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("设置…")
                    Button { store.showAbout = true } label: { Image(systemName: "info.circle") }
                    Spacer()
                    Text("0.1.0").font(.caption).foregroundStyle(.secondary)
                }.buttonStyle(.plain).padding(.horizontal, 16)
            }.padding(.bottom, 12)
        }.background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
    }
}

struct Header: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.tab.rawValue).font(.system(size: 18, weight: .semibold))
                Text(store.tab.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("搜索", text: $store.search).textFieldStyle(.roundedBorder).frame(width: 180)
            Button {
                switch store.tab {
                case .startup: store.refreshStartup()
                case .updates: store.updater.check()
                default: store.scan(resetApplicationFocus: true)
                }
            } label: { Image(systemName: "arrow.clockwise") }.help("重新扫描")
            if store.tab == .remains {
                remainsSortMenu
                Menu {
                    ForEach(RemainsFilter.allCases) { filter in
                        menuOption(filter.rawValue, selected: store.remainsFilter == filter) {
                            store.remainsFilter = filter
                        }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityLabel("残留文件筛选")
            } else if store.tab == .extensions {
                Menu {
                    if store.hasNewestExtensions {
                        menuOption(ExtensionSort.newest.rawValue, selected: store.extensionSort == .newest) {
                            store.extensionSort = .newest
                        }
                        Divider()
                    }
                    ForEach(ExtensionSort.allCases.filter { $0 != .newest }) { mode in
                        menuOption(mode.rawValue, selected: store.extensionSort == mode) {
                            store.extensionSort = mode
                        }
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                .accessibilityLabel("扩展排序")
                .help(store.extensionSort.rawValue)
            } else {
                applicationSortMenu
                Menu {
                    ForEach(AppsFilter.allCases) { filter in
                        menuOption(filter.rawValue, selected: store.appsFilter == filter) { store.appsFilter = filter }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityLabel("应用程序筛选")
            }
        }.padding(.horizontal, 16).frame(height: 64)
    }

    private var remainsSortMenu: some View {
        let active = store.displayedRemainsOrder
        return Menu {
            if store.hasNewestRemains {
                menuOption(RemainsOrder.newest.title, selected: active == .newest) { store.remainsOrder = .newest }
                Divider()
            }
            ForEach(RemainsGroup.sortModes) { sort in
                menuOption(sort.rawValue, selected: active == .standard(sort)) { store.remainsOrder = .standard(sort) }
            }
            Divider()
            ForEach(RemainsGrouping.allCases) { grouping in
                menuOption(grouping.rawValue, selected: store.remainsGrouping == grouping) {
                    store.remainsGrouping = store.remainsGrouping == grouping ? nil : grouping
                }
            }
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .accessibilityLabel("排序")
        .help(active.title)
    }

    private var applicationSortMenu: some View {
        Menu {
            ForEach(SortMode.allCases) { mode in
                menuOption(mode.rawValue, selected: store.sort == mode) { store.sort = mode }
            }
            if store.tab == .applications {
                Divider()
                ForEach(ApplicationGrouping.allCases) { grouping in
                    menuOption(grouping.rawValue, selected: store.applicationGrouping == grouping) {
                        store.applicationGrouping = store.applicationGrouping == grouping ? nil : grouping
                    }
                }
            }
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .accessibilityLabel("排序")
        .help(store.sort.rawValue)
    }

    private func menuOption(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

struct AppRow: View {
    @EnvironmentObject var store: AppStore
    let app: AppRecord
    @Binding var showsPreview: Bool
    var body: some View {
        let check = store.removalCheck(for: app)
        HStack(spacing: 10) {
            if store.expertMode {
                Button { store.toggle(app) } label: { Image(systemName: check.symbol) }
                    .buttonStyle(.plain).disabled(!store.canRemove(app))
                    .accessibilityLabel("选择以移除")
                    .accessibilityValue(check.title)
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(.system(size: 13, weight: .medium))
                Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(humanSize(app.totalSize)).font(.system(size: 12, design: .rounded))
                if let lastOpened = app.lastOpened {
                    Text(lastOpened.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans"))))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.contentShape(Rectangle()).simultaneousGesture(TapGesture(count: 2).onEnded {
            store.launch(app)
        }).contextMenu {
            Button("打开") { store.launch(app) }
            Button("在访达中显示") { store.reveal(app) }
            Button("显示简介") { store.infoApp = app }
            Button("快速查看") { showsPreview = FileIdentity(app.path) == app.identity }
            if store.expertMode {
                Button(check == .all ? "取消勾选移除项目" : "选择以卸载") { store.toggle(app) }
                    .disabled(!store.canRemove(app))
            } else {
                Button("卸载…") { store.previewAppRemoval(app) }.disabled(!store.canRemove(app))
            }
            Button("重置应用程序…") { store.resetApps([app.path]) }.disabled(!store.canRemove(app) || !store.canStartReset)
            Button("添加到应用排除列表") { store.preferences.addExclusions([app.path], in: .applications) }
            Button("管理应用权限…") { store.managePermissions(for: app) }
        }
        .popover(isPresented: $showsPreview) {
            FileQuickLookView(url: app.path).frame(width: 430, height: 330)
        }
        .padding(.vertical, 5)
    }
}

struct AppsPane: View {
    @EnvironmentObject var store: AppStore
    @FocusState private var isAppListFocused: Bool
    @State private var previewedAppID: String?
    var body: some View {
        let apps = store.visibleApps
        let sections = store.visibleAppSections(from: apps)
        let displayedApps = sections.isEmpty ? apps : sections.flatMap(\.apps)
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("应用程序").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(apps.count) 个应用").font(.caption).foregroundStyle(.secondary)
                    Toggle("专家模式", isOn: $store.expertMode).toggleStyle(.switch).controlSize(.mini)
                }.padding(.horizontal, 14).frame(height: 32)
                Divider()
                if store.scanning {
                    VStack(spacing: 14) { ProgressView().controlSize(.large); Text(store.scanText) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.appsFilter == .incompatible && apps.isEmpty && store.search.isEmpty {
                    VStack(spacing: 12) {
                        Text("没有不兼容的应用程序").foregroundStyle(.secondary)
                        Button("查看所有应用程序") { store.appsFilter = .all }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if store.preferences.remindUnused, store.appsFilter != .unused, !store.inactiveApps.isEmpty {
                        HStack {
                            Text("\(store.inactiveApps.count) 个应用长期未使用").foregroundStyle(.secondary)
                            Spacer()
                            Button("查看") { store.appsFilter = .unused }
                        }.font(.caption).padding(10)
                    }
                    if let loading = store.sortLoadingTitle {
                        ProgressView(loading).controlSize(.small).padding(8)
                    }
                    if let notice = store.sortPermissionNotice {
                        Text(notice).font(.caption).foregroundStyle(.secondary).padding(8)
                    }
                    ScrollViewReader { scroll in
                        List(selection: $store.focusedAppID) {
                            if sections.isEmpty {
                                ForEach(apps) { app in appRow(app) }
                            } else {
                                ForEach(sections) { section in
                                    Section(section.title) {
                                        ForEach(section.apps) { app in appRow(app) }
                                    }
                                }
                            }
                        }
                        .listStyle(.inset)
                        .focusable()
                        .focused($isAppListFocused)
                        .background(FileInspectionKeys(focused: isAppListFocused) { key in
                            performAppKey(key, in: displayedApps, scroll: scroll)
                        })
                    }
                }
            }.frame(minWidth: 360)
            AppDetail().frame(minWidth: 350)
        }
    }

    private func appRow(_ app: AppRecord) -> some View {
        AppRow(app: app, showsPreview: Binding(
            get: { previewedAppID == app.id },
            set: { shown in
                if shown { previewedAppID = app.id }
                else if previewedAppID == app.id { previewedAppID = nil }
            }
        ))
        .simultaneousGesture(TapGesture().onEnded {
            store.focusedAppID = app.id
            isAppListFocused = true
        })
        .tag(app.id)
    }

    private func performAppKey(_ key: FileInspectionKey, in apps: [AppRecord], scroll: ScrollViewProxy) -> Bool {
        switch key {
        case .quickLook:
            guard let app = store.selectedApp, FileIdentity(app.path) == app.identity else { return false }
            previewedAppID = previewedAppID == app.id ? nil : app.id
        case .info:
            guard let app = store.selectedApp else { return false }
            store.infoApp = app
        case .toggleRemoval:
            guard let app = store.selectedApp, store.expertMode, store.canRemove(app) else { return false }
            store.toggle(app)
        case .moveUp, .moveDown:
            guard !apps.isEmpty else { return false }
            let step = key == .moveUp ? -1 : 1
            let current = apps.firstIndex(where: { $0.id == store.focusedAppID }) ?? (step < 0 ? apps.count : -1)
            let next = current + step
            if apps.indices.contains(next) {
                let id = apps[next].id
                store.focusedAppID = id
                scroll.scrollTo(id)
            }
        }
        return true
    }
}

struct AppDetail: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        if let app = store.selectedApp {
            let dependencies = app.dependencies.filter { !store.preferences.excludes($0.path, in: .applications) }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path.path)).resizable().frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.system(size: 20, weight: .semibold))
                            Text("版本 \(app.version)").font(.caption).foregroundStyle(.secondary)
                            Text(app.bundleID).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    HStack(spacing: 8) {
                        Button("在访达中显示") { store.reveal(app) }
                        Button("打开") { store.launch(app) }
                        Button("显示简介") { store.infoApp = app }
                    }
                    if store.expertMode {
                        expertFiles(app, dependencies: dependencies)
                    } else {
                        let count = dependencies.reduce(1) { $0 + $1.counts.total }
                        GroupBox("应用程序文件") {
                            HStack {
                                Text("本体与关联文件")
                                Spacer()
                                Button("\(count.formatted()) 个项目") { store.expertMode = true }
                                    .help("在专家模式中查看文件")
                            }.padding(6)
                        }
                    }
                    GroupBox("基本信息") {
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("位置", value: app.path.deletingLastPathComponent().path)
                            LabeledContent("应用与关联文件", value: humanSize(app.totalSize))
                            LabeledContent("上次打开", value: lastOpenedDescription(app.lastOpened))
                            if app.installationCompatibility.contains(.legacy32Bit) {
                                LabeledContent("兼容性", value: "检测到旧式 32 位架构")
                            }
                            if app.installationCompatibility.contains(.launchServicesFlag) {
                                LabeledContent("系统兼容性", value: "Launch Services 已标记为不兼容")
                            }
                        }.padding(6)
                    }
                    HStack {
                        Button("重置应用程序…") { store.resetApps([app.path]) }
                            .disabled(!store.canRemove(app) || !store.canStartReset)
                        if store.expertMode {
                            Button(role: .destructive) { store.previewAppRemoval(app) } label: {
                                Label("预览移除…", systemImage: "trash")
                            }.buttonStyle(.borderedProminent).disabled(!store.canRemove(app))
                        }
                    }
                }.padding(18)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "app.dashed").font(.system(size: 48)).foregroundStyle(.tertiary)
                Text("选择一个应用程序").font(.headline)
                Text("关联文件与应用详情会显示在这里。").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func expertFiles(_ app: AppRecord, dependencies: [DepRecord]) -> some View {
        let groups = Dictionary(grouping: dependencies, by: \.kind)
        let bundleSelection = Binding(
            get: { store.isBundleChecked(app) },
            set: { store.setBundleChecked($0, for: app) })
        return GroupBox("应用程序文件") {
            VStack(alignment: .leading, spacing: 8) {
                fileControls("应用程序本体", selection: bundleSelection, selectable: store.canRemove(app), size: app.size)
                    .modifier(FileInspectionRow(url: app.path, removal: store.canRemove(app) ? bundleSelection : nil) {
                        Divider()
                        Button("打开") { store.launch(app) }
                    })
                Divider()
                ForEach(groups.keys.sorted(), id: \.self) { kind in
                    if let files = groups[kind] { dependencyGroup(kind, files: files, app: app) }
                }
                if dependencies.isEmpty { Text("未找到关联文件").foregroundStyle(.secondary) }
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dependencyGroup(_ kind: String, files: [DepRecord], app: AppRecord) -> some View {
        let removable = files.filter { store.canRemove($0, from: app) }
        let checked = removable.filter { store.selectedAssociated.contains($0.id) }.count
        let state: AppRemovalCheck = checked == 0 ? .none : checked == removable.count ? .all : .some
        let counts = files.reduce(into: FileCounts()) { $0.add($1.counts) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !removable.isEmpty {
                    Button {
                        store.setDependenciesChecked(state != .all, files: removable, for: app)
                    } label: {
                        Image(systemName: state.symbol)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择\(kind)")
                    .accessibilityValue(state.title)
                }
                Text(kind).font(.caption.weight(.semibold))
                Spacer()
                if !files.contains(where: { $0.dockItem != nil }) {
                    Text(counts.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(files) { file in dependencyRow(file, app: app).padding(.leading, 16) }
            if kind == SystemExtensionInventory.dependencyKind, #available(macOS 15, *) {
                Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
                    .controlSize(.small)
                    .help("在「通用 › 登录项与扩展」中管理系统扩展")
                    .padding(.leading, 16)
            }
        }
    }

    @ViewBuilder private func dependencyRow(_ file: DepRecord, app: AppRecord) -> some View {
        if file.isDirectory, file.dockItem == nil, file.counts.total > 1 {
            DirectoryDisclosure(url: file.path) { dependencyControls(file, app: app) }
        } else {
            dependencyControls(file, app: app)
        }
    }

    private func dependencyControls(_ file: DepRecord, app: AppRecord) -> some View {
        let selection = Binding(
            get: { store.selectedAssociated.contains(file.id) },
            set: { store.setDependenciesChecked($0, files: [file], for: app) })
        let selectable = store.canRemove(file, from: app)
        let copyVersion = app.copies.first { $0.path == file.path }?.bundleRevision.displayVersion
        return fileControls(file.name, selection: selection, selectable: selectable,
                            size: file.dockItem == nil ? file.size : nil, version: copyVersion)
            .help(file.path.path)
            .modifier(FileInspectionRow(url: file.path, removal: selectable ? selection : nil) {
                if file.dockItem == nil {
                    Divider()
                    Button("将 \"\(file.name)\" 添加到排除列表") {
                        store.preferences.addExclusions([file.path], in: .applications)
                    }
                }
            })
    }

    private func fileControls(_ name: String, selection: Binding<Bool>, selectable: Bool, size: Int64?,
                              version: String? = nil) -> some View {
        HStack {
            Toggle(name, isOn: selection)
                .labelsHidden()
                .accessibilityLabel(name)
                .toggleStyle(.checkbox)
                .disabled(!selectable)
            Text(name).lineLimit(1)
            if let version, !version.isEmpty {
                Text("版本 \(version)").foregroundStyle(.secondary).font(.caption)
            }
            Spacer()
            if let size {
                Text(humanSize(size)).foregroundStyle(.secondary).font(.caption)
            }
        }
    }
}

struct HistoryPane: View {
    @EnvironmentObject var store: AppStore
    @State private var day: Date?
    @State private var clearDay: Date?
    @State private var confirmsClear = false
    @State private var actionError: String?
    @State private var showsActionError = false

    private var dates: [Date] {
        Set(store.removals.map { Calendar.current.startOfDay(for: $0.date) }).sorted(by: >)
    }

    private var matching: [RemovalEntry] {
        store.removals.reversed().filter { entry in
            (day == nil || Calendar.current.startOfDay(for: entry.date) == day) &&
                (store.search.isEmpty || entry.searchPath.localizedCaseInsensitiveContains(store.search)
                    || entry.name.localizedCaseInsensitiveContains(store.search))
        }
    }

    private let dateFormat = Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Locale(identifier: "zh-Hans"))
    private let sessionFormat = Date.FormatStyle(date: .abbreviated, time: .standard).locale(Locale(identifier: "zh-Hans"))

    var body: some View {
        let groups = Dictionary(grouping: matching, by: \.session)
        let sessions = groups.values.sorted { $0[0].date > $1[0].date }
        let statuses = Dictionary(uniqueKeysWithValues: matching.map { ($0.id, store.restoreStatus(for: $0)) })
        let available = RestorationPlan(entries: matching, statuses: statuses)
        let selected = RestorationPlan(entries: matching.filter { store.selectedHistory.contains($0.id) }, statuses: statuses)
        VStack(spacing: 0) {
            HStack {
                Picker("日期", selection: $day) {
                    Text("全部日期").tag(nil as Date?)
                    ForEach(dates, id: \.self) { date in
                        Text(date.formatted(dateFormat)).tag(Optional(date))
                    }
                }.fixedSize()
                Spacer()
                Text("\(matching.count) 项").foregroundStyle(.secondary)
            }.padding(.horizontal, 14).frame(height: 38)
            Divider()
            if let error = store.historyError {
                Text("无法读取移除历史。\n\(error)")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matching.isEmpty {
                Text(store.removals.isEmpty ? "暂无移除记录" : "没有符合条件的记录")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $store.selectedHistory) {
                    ForEach(sessions, id: \.[0].session) { session in
                        Section {
                            ForEach(session) { entry in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.name)
                                        Text(entry.displayPath)
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    if entry.dockRemoval == nil { Text(humanSize(entry.size)).font(.caption) }
                                    Text(available.dependencies[entry.id] != nil ? "需先恢复父文件夹"
                                         : (statuses[entry.id] ?? .trashUnavailable).rawValue).font(.caption)
                                        .foregroundStyle(.secondary).frame(minWidth: 96, alignment: .trailing)
                                }
                                .tag(entry.id)
                                .padding(.vertical, 3)
                                .contextMenu {
                                    if statuses[entry.id] == .restored, entry.original != nil {
                                        Button("在访达中显示已恢复的文件") { revealRestored(entry) }
                                    } else if let item = entry.trashed, item.isCurrent {
                                        Button("在访达中显示") { if item.isCurrent { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } }
                                    } else if let held = entry.crossVolumeRestore?.heldFile(for: entry.trashed), held.isCurrent {
                                        Button("在访达中显示保留的废纸篓文件") {
                                            if held.isCurrent { NSWorkspace.shared.activateFileViewerSelecting([held.url]) }
                                        }
                                    } else if let staged = entry.crossVolumeRestore?.stagedFile(for: entry.original), staged.isCurrent {
                                        Button("在访达中显示恢复暂存文件") {
                                            if staged.isCurrent { NSWorkspace.shared.activateFileViewerSelecting([staged.url]) }
                                        }
                                    }
                                }
                            }
                        } header: {
                            Text(session[0].date.formatted(sessionFormat) + (session[0].operation == .reset ? " · 重置应用程序" : ""))
                                .contextMenu { historyMenu(for: session[0].date) }
                        }
                    }
                }.listStyle(.inset)
            }
            Divider()
            HStack {
                Menu("管理历史") { historyMenu(for: day) }
                    .fixedSize()
                    .disabled(!store.canClearHistory)
                Button("选择可恢复项目") {
                    store.selectedHistory = Set(available.ordered.map(\.id))
                }.disabled(available.ordered.isEmpty)
                Spacer()
                Button("恢复到原位置…") {
                    store.selectedHistory.formIntersection(matching.map(\.id))
                    store.previewRestore()
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.ordered.isEmpty)
            }.padding(.horizontal, 16).frame(height: 52)
        }
        .onAppear { store.reloadVisibleHistory() }
        .onChange(of: dates) { newDates in
            if let day, !newDates.contains(day) { self.day = nil }
        }
        .alert(clearDay == nil ? "清除所有历史记录" : "清除此日期的历史记录", isPresented: $confirmsClear) {
            Button("取消", role: .cancel) { }
            Button("清除记录", role: .destructive, action: clearHistory)
        } message: {
            if let clearDay {
                Text("将清除 \(clearDay.formatted(dateFormat)) 的移除记录。废纸篓中的文件会保留。")
            } else {
                Text("将清除所有移除记录。废纸篓中的文件会保留。")
            }
        }
        .alert("无法完成历史操作", isPresented: $showsActionError, presenting: actionError) { _ in
            Button("好", role: .cancel) { }
        } message: { message in
            Text(message)
        }
    }

    @ViewBuilder
    private func historyMenu(for date: Date?) -> some View {
        if let date {
            Button("清除此日期的历史记录…") {
                clearDay = date
                confirmsClear = true
            }.disabled(!store.canClearHistory)
        }
        Button("清除所有历史记录…") {
            clearDay = nil
            confirmsClear = true
        }.disabled(!store.canClearHistory)
    }

    private func clearHistory() {
        let interval: DateInterval?
        if let clearDay {
            guard let date = Calendar.current.dateInterval(of: .day, for: clearDay) else { return }
            interval = date
        } else {
            interval = nil
        }
        do { try store.clearHistory(day: interval) }
        catch { showActionError("无法清除移除历史。\(error.localizedDescription)") }
    }

    private func revealRestored(_ entry: RemovalEntry) {
        guard let url = entry.revealedRestoration else {
            showActionError("\(entry.name) 已移动、已删除，或原位置的文件已变化。")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func showActionError(_ message: String) {
        actionError = message
        showsActionError = true
    }
}

struct BottomBar: View {
    @EnvironmentObject var store: AppStore
    var selectedCount: Int {
        switch store.tab {
        case .applications: return store.queuedAppCount
        case .remains: return store.selectedRemains.count
        case .extensions: return store.selectedExtensions.count
        default: return 0
        }
    }
    var body: some View {
        let basicApps = store.tab == .applications && !store.expertMode
        HStack(spacing: 10) {
            if !basicApps {
                Button("全选") { store.selectAll() }
                    .disabled(store.tab == .extensions && !store.extensionMatches.contains(where: store.canRemoveExtension))
                Button("取消全选") { store.deselectAll() }
                    .disabled(store.tab == .extensions && selectedCount == 0)
            }
            Spacer()
            if basicApps {
                Button {
                    if let app = store.selectedApp { store.previewAppRemoval(app) }
                } label: { Label("卸载", systemImage: "trash") }
                .buttonStyle(.borderedProminent)
                .disabled(store.selectedApp.map(store.canRemove) != true)
            } else if store.tab == .applications || store.tab == .remains || store.tab == .extensions {
                if selectedCount > 0 { Text("已选 \(selectedCount) 项").foregroundStyle(.secondary) }
                Button { store.removeSelected() } label: { Label("移除", systemImage: "trash") }.buttonStyle(.borderedProminent).disabled(selectedCount == 0)
            }
        }.padding(.horizontal, 16).frame(height: 52)
    }
}

struct RemoveSheet: View {
    @EnvironmentObject var store: AppStore
    private var fileCount: Int { store.previewItemCount - store.previewDockCount }
    private var permanent: Bool { !store.restoring && fileCount > 0 && store.previewRemovalMethod == .permanent }
    private var resetting: Bool { store.appRemovalReview?.origin == .reset }

    private var title: String {
        if !store.lastRemoved.isEmpty {
            if store.restoring { return "恢复结果" }
            return resetting ? "重置结果" : "移除结果"
        }
        if store.restoring { return "预览要恢复的项目" }
        if resetting { return "重置应用程序" }
        return permanent ? "永久删除所选项目？" : "预览要移除的项目"
    }

    private var actionTitle: String {
        if store.restoring { return "恢复" }
        if permanent { return "永久删除" }
        if store.previewDockCount > 0 { return "移除" }
        return resetting ? "重置" : "移到废纸篓"
    }

    private var retryTitle: String {
        if store.needsRemovalHistorySave && store.previewItemCount == 0 { return "重试保存移除记录" }
        if store.wasRemovalStopped {
            if permanent { return "继续永久删除" }
            return resetting ? "继续重置" : "继续移除"
        }
        if permanent { return "重试永久删除" }
        return resetting ? "重试重置" : "重试移除"
    }

    var body: some View {
        if let progress = store.removalProgress {
            removalInProgress(progress)
        } else if !store.runningRemovalApps.isEmpty {
            runningApplications
        } else {
            preview
        }
    }

    private func removalInProgress(_ progress: RemovalProgress) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if progress.total == 0 {
                ProgressView(store.restoring ? "正在保存恢复记录…" : "正在保存移除记录…").controlSize(.small)
            } else {
                Text(store.restoring ? "正在恢复项目" : resetting ? "正在重置应用程序" : "正在移除项目").font(.title2.bold())
                ProgressView(value: Double(progress.processed), total: Double(progress.total))
                Text("已处理 \(progress.processed.formatted()) / \(progress.total.formatted()) 项")
                    .foregroundStyle(.secondary)
                if let path = progress.currentPath {
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Divider()
                HStack {
                    if progress.stopRequested { Text("正在停止，等待当前项目处理完成。") }
                    Spacer()
                    Button("停止") { store.stopRemoval() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(progress.stopRequested)
                }
            }
        }.padding(24).frame(width: 560)
    }

    private var runningApplications: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("移除前请退出应用程序").font(.title2.bold())
            Text("退出所列应用后，可以继续移除。")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.runningRemovalApps) { app in
                        HStack(spacing: 8) {
                            Image(nsImage: app.process.icon ?? NSWorkspace.shared.icon(forFile: app.target.url.path))
                                .resizable().frame(width: 24, height: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                Text(app.target.url.path).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
            }.frame(maxHeight: 140)
            if store.quittingRemovalApps {
                ProgressView("正在等待应用退出…").controlSize(.small)
            } else if let message = store.removalQuitError {
                Text(message).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Spacer()
                Button("取消") { store.cancelRunningRemoval() }.keyboardShortcut(.cancelAction)
                Button("强制退出并移除", role: .destructive) { store.forceQuitForRemoval() }
                    .disabled(store.quittingRemovalApps)
                Button("继续移除") { store.confirmPreview() }
                    .disabled(store.quittingRemovalApps)
            }
        }.padding(24).frame(width: 560)
    }

    private var preview: some View {
        let files = fileCount.formatted()
        let icons = store.previewDockCount.formatted()
        return VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.bold())
            if store.lastRemoved.isEmpty {
                if store.appRemovalReview?.origin == .trash {
                    Text("应用已在废纸篓。请选择要移除的关联文件。").foregroundStyle(.secondary)
                }
                if resetting {
                    Text("应用程序及其「应用程序支持」目录会保留。").foregroundStyle(.secondary)
                }
                if fileCount > 0 {
                    Text(store.restoring
                        ? "将从废纸篓恢复 \(files) 个项目到原位置。"
                        : permanent ? "将永久删除 \(files) 个项目，无法恢复。" : "将把 \(files) 个项目移到废纸篓。")
                        .foregroundStyle(.secondary)
                }
                if store.previewDockCount > 0 {
                    Text(store.restoring ? "将恢复 \(icons) 个 Dock 图标。" : "将从 Dock 移除 \(icons) 个图标。")
                        .foregroundStyle(.secondary)
                }
                if store.previewUpdatesSafariRegistration {
                    Text("移除扩展文件后，也会清除对应的 Safari 注册条目。").foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        if let review = store.appRemovalReview, !store.isRemovalRetry {
                            ForEach(review.visibleGroups) { group in
                                Text(group.app.name).font(.headline)
                                ForEach(group.items) { item in reviewRow(item) }
                            }
                        } else {
                            ForEach(store.removalPreview, id: \.path) { url in
                                if let target = store.directoryInRemovalPreview(at: url) {
                                    DirectoryDisclosure(url: url, expectedIdentity: target.identity, showsPaths: true) {
                                        previewPath(url)
                                    }
                                } else {
                                    previewPath(url)
                                }
                            }
                            ForEach(store.dockPreview) { item in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Dock 图标 · " + item.name)
                                    Text(item.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 110, maxHeight: 200)
                if let message = store.resetReviewError {
                    Text(message).foregroundStyle(.red)
                }
            } else {
                Text(store.lastRemoved).textSelection(.enabled)
                if !store.removalFailures.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(store.removalFailures) { failure in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(failure.url.path).font(.callout).textSelection(.enabled)
                                    Text(failure.message).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 195)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button(store.lastRemoved.isEmpty ? "取消" : "完成") { store.showRemove = false }.keyboardShortcut(.cancelAction)
                if store.lastRemoved.isEmpty {
                    Button(actionTitle, role: store.restoring ? nil : .destructive) {
                        store.confirmPreview()
                    }
                    .disabled(store.appRemovalReview != nil && !store.isRemovalRetry && store.reviewSelection.isEmpty)
                } else if store.canRetryRestore {
                    let title = store.needsRestoreHistorySave && fileCount + store.previewDockCount == 0 ? "重试保存恢复记录"
                        : store.wasRestoreStopped ? "继续恢复" : "重试恢复"
                    Button(title) { store.retryRestore() }
                } else if store.canRetryRemoval {
                    Button(retryTitle, role: permanent ? .destructive : nil) { store.retryRemoval() }
                }
            }
        }.padding(24).frame(width: 560)
    }

    @ViewBuilder private func previewPath(_ url: URL) -> some View {
        let label = Text(url.path).font(.callout).textSelection(.enabled)
        if store.restoring {
            label
        } else {
            label.modifier(FileInspectionRow(url: url) { EmptyView() })
        }
    }

    @ViewBuilder private func reviewRow(_ item: AppRemovalReview.Item) -> some View {
        if case .file(let target) = item.target, target.identity.isDirectory, item.itemCount > 1 {
            DirectoryDisclosure(url: target.url, expectedIdentity: target.identity, showsPaths: true) {
                reviewSelection(item)
            }
        } else {
            reviewSelection(item)
        }
    }

    @ViewBuilder private func reviewSelection(_ item: AppRemovalReview.Item) -> some View {
        let selected = Binding(
            get: { store.reviewSelection.contains(item.id) },
            set: { selected in
                if selected { store.reviewSelection.insert(item.id) }
                else { store.reviewSelection.remove(item.id) }
            }
        )
        let row = Toggle(isOn: selected) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.kind + " · " + item.name)
                Text(item.target.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        if case .file(let target) = item.target {
            row.modifier(FileInspectionRow(url: target.url, removal: selected) { EmptyView() })
        } else {
            row
        }
    }
}

struct AboutView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("应用整理").font(.title.bold())
            Text("版本 0.1.0").foregroundStyle(.secondary)
            Text("Swift / AppKit").font(.caption).foregroundStyle(.secondary)
            Button("关闭") { store.showAbout = false }
        }.padding(28).frame(width: 420)
    }
}

struct LicenseView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("许可证信息").font(.title2.bold())
            Text("此复刻版本免费且开源。").foregroundStyle(.secondary)
            Text("原版 App Cleaner & Uninstaller 版权归 Nektony 所有。").font(.caption)
            Spacer(); HStack { Spacer(); Button("关闭") { store.showLicense = false } }
        }.padding(24).frame(width: 460, height: 260)
    }
}

struct TrialResultsView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(spacing: 16) {
            Text("试用结果").font(.system(size: 26, weight: .bold))
            Text("这是 App Cleaner 为你的 Mac 完成的工作。").foregroundStyle(.secondary)
            HStack(spacing: 20) { Stat(title: "\(store.applications.count)", caption: "个已扫描应用"); Stat(title: "\(store.remains.count)", caption: "个残留文件"); Stat(title: humanSize(store.remains.reduce(0) { $0 + $1.size }), caption: "可释放空间") }
            Spacer(); Button("继续") { store.showTrialResults = false }.buttonStyle(.borderedProminent)
        }.padding(28).frame(width: 620, height: 360)
    }
}

struct Stat: View { let title: String; let caption: String; var body: some View { VStack { Text(title).font(.system(size: 28, weight: .bold)); Text(caption).font(.caption).foregroundStyle(.secondary) }.frame(width: 140, height: 90).background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor))) } }

struct AppInfoView: View {
    @Environment(\.dismiss) private var dismiss
    let app: AppRecord
    @State private var inspection: ApplicationInspection?
    @State private var embeddedSystemExtensions: [SystemExtensionInventory.Entry] = []

    private let dateFormat = Date.FormatStyle(date: .numeric, time: .shortened).locale(Locale(identifier: "zh-Hans"))

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path.path))
                    .resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name).font(.title2.bold())
                    Text(app.bundleID).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            TabView {
                generalInformation.tabItem { Text("通用") }
                ApplicationPermissionsPane(app: app).padding(12).tabItem { Text("应用权限") }
            }
            HStack {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([app.path]) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 640, height: 550)
        .task(id: app.id) {
            let url = app.path
            let installations = app.installations.map(\.path)
            let bundleIdentifier = app.bundleID
            let (report, embedded) = await Task.detached(priority: .userInitiated) {
                (ApplicationInspection.inspect(url), installations.flatMap {
                    SystemExtensionInventory.scan(in: $0, bundleIdentifier: bundleIdentifier)
                })
            }.value
            if !Task.isCancelled {
                inspection = report
                embeddedSystemExtensions = embedded
            }
        }
    }

    private var generalInformation: some View {
        let dates = try? app.path.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return Form {
            Section("通用") {
                LabeledContent("版本", value: app.version.isEmpty ? "—" : app.version)
                if let build = Bundle(url: app.path)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                   !build.isEmpty, build != app.version {
                    LabeledContent("构建版本", value: build)
                }
                LabeledContent("应用本体", value: humanSize(app.size))
                LabeledContent("应用与关联文件", value: humanSize(app.totalSize))
                LabeledContent("创建日期", value: dates?.creationDate?.formatted(dateFormat) ?? "—")
                LabeledContent("修改日期", value: dates?.contentModificationDate?.formatted(dateFormat) ?? "—")
                LabeledContent("上次打开日期", value: app.lastOpened?.formatted(dateFormat) ?? "—")
            }
            Section("应用验证") {
                LabeledContent("状态", value: inspection?.verification.title ?? "正在验证…")
                if let inspection {
                    if let developer = inspection.developer { LabeledContent("开发人员", value: developer) }
                    if let team = inspection.team { LabeledContent("团队 ID", value: team) }
                    if let id = inspection.signingIdentifier, id != app.bundleID {
                        LabeledContent("签名标识符", value: id)
                    }
                    if let error = inspection.error, !error.isEmpty {
                        Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            Section("安装位置") {
                Text(app.path.path).textSelection(.enabled)
            }
            if !embeddedSystemExtensions.isEmpty {
                Section("内置系统扩展") {
                    ForEach(embeddedSystemExtensions, id: \.path) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).fontWeight(.medium)
                            Text(entry.bundleIdentifier).foregroundStyle(.secondary)
                            Text(entry.path.path).font(.caption).foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                    }
                }
            }
        }.formStyle(.grouped)
    }
}

// MARK: - AppKit host

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    var window: NSWindow!
    let store = AppStore()
    private var statusItem: NSStatusItem?
    private var helperPreference: AnyCancellable?
    private var trashNoticePreference: AnyCancellable?
    private var trashNotice: TrashNoticePanel?
    private var removalTermination: AnyCancellable?
    private var assistantTickets = Set<URL>()
    private var assistantReviewTask: Task<Void, Never>?
    private var extensionReport: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        store.preferences.appearance.apply()
        NSApp.applicationIconImage = NSImage(contentsOfFile: Bundle.main.path(forResource: "AppIcon", ofType: "png") ?? "")
        installMainMenu()
        let root = RootView().environmentObject(store)
        let host = NSHostingView(rootView: root)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1152, height: 712),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "应用整理 · Swift"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.registerForDraggedTypes([.fileURL])
        window.titlebarAppearsTransparent = true
        window.center()
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let reportURL = ExtensionDiagnostics.reportURL {
            extensionReport = store.$scanning.removeDuplicates().dropFirst().filter { !$0 }.prefix(1)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    ExtensionDiagnostics.writeReport(store: self.store, to: reportURL)
                    NSApp.terminate(nil)
                }
        }
        store.scan()
        if CommandLine.arguments.contains("--screenshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.window.orderFrontRegardless() }
        }
        if let tabArg = CommandLine.arguments.first(where: { $0.hasPrefix("--tab=") }), let t = Tab(rawValue: String(tabArg.dropFirst(6))) { store.tab = t }
        store.networkMonitor.restorePreference()
        helperPreference = store.$preferences.map(\.showMenuBar).removeDuplicates().sink { [weak self] enabled in
            self?.configureMenuBar(enabled)
        }
        trashNoticePreference = store.$trashOffers.map(\.isEmpty).removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTrashNotice() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        assistantReviewTask?.cancel()
        store.cancelStartupBackground()
        if BackgroundAssistantService.status == .enabled {
            try? store.deferTrashReviews(for: Bundle.main.bundleURL)
        }
        store.networkMonitor.stop()
        store.stopTrashWatcher()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        assistantTickets.formUnion(urls.filter(TrashAssistantHandoff.isPending))
        guard !assistantTickets.isEmpty, assistantReviewTask == nil else { return }
        assistantReviewTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.window != nil, self.store.canReviewTrashAssistantItems {
                    let requests = self.assistantTickets.compactMap { TrashAssistantHandoff.consume($0) }.flatMap { $0 }
                    self.assistantTickets.removeAll()
                    self.assistantReviewTask = nil
                    if !requests.isEmpty, self.store.reviewTrashAssistantItems(requests) { self.displayWindow() }
                    return
                }
                self.assistantTickets = self.assistantTickets.filter(TrashAssistantHandoff.isPending)
                if self.assistantTickets.isEmpty {
                    self.assistantReviewTask = nil
                    return
                }
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store.removalProgress != nil else { return .terminateNow }
        store.stopRemoval()
        if removalTermination == nil {
            removalTermination = store.$removalProgress.filter { $0 == nil }.prefix(1)
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak sender] _ in
                    guard let self else { return }
                    self.removalTermination = nil
                    sender?.reply(toApplicationShouldTerminate: !self.store.needsRemovalHistorySave && !self.store.needsRestoreHistorySave)
                }
        }
        return .terminateLater
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store.refreshPermissionsSort()
        store.reloadVisibleHistory()
        updateTrashNotice()
    }

    func applicationDidResignActive(_ notification: Notification) { updateTrashNotice() }

    func windowDidBecomeKey(_ notification: Notification) {
        trashNotice?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidMiniaturize(_ notification: Notification) { updateTrashNotice() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !store.preferences.showMenuBar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { displayWindow() }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard store.removalProgress != nil else { return true }
        store.stopRemoval()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if store.preferences.showMenuBar { NSApp.setActivationPolicy(.accessory) }
        DispatchQueue.main.async { [weak self] in self?.updateTrashNotice() }
    }

    private func displayWindow() {
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateTrashNotice() {
        guard let window, !store.trashOffers.isEmpty,
              !NSApp.isActive || !window.isVisible || window.isMiniaturized else {
            trashNotice?.orderOut(nil)
            return
        }
        if trashNotice == nil {
            trashNotice = TrashNoticePanel(store: store) { [weak self] in self?.openTrashOffer() }
        }
        trashNotice?.present()
    }

    @objc private func openTrashOffer() {
        guard store.canReviewTrashOffers else { return }
        displayWindow()
        store.reviewTrashOffers()
    }

    private func installMainMenu() {
        let mainMenu = NSApp.mainMenu ?? NSMenu()
        let appMenu: NSMenu
        if let existing = mainMenu.items.first?.submenu {
            appMenu = existing
        } else {
            let appItem = NSMenuItem()
            appMenu = NSMenu(title: "应用整理")
            appItem.submenu = appMenu
            mainMenu.insertItem(appItem, at: 0)
        }
        if !appMenu.items.contains(where: { $0.action == #selector(NSApplication.terminate(_:)) }) {
            appMenu.addItem(withTitle: "退出应用整理", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        }
        appMenu.insertItem(withTitle: "关于应用整理", action: #selector(openAbout), keyEquivalent: "", at: 0).target = self
        appMenu.insertItem(.separator(), at: 1)
        appMenu.insertItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",", at: 2).target = self
        appMenu.insertItem(.separator(), at: 3)

        let fileMenu = NSMenu(title: "文件")
        let fileItem = NSMenuItem()
        fileItem.submenu = fileMenu
        let reset = fileMenu.addItem(withTitle: "重置应用程序…", action: #selector(chooseAppsToReset), keyEquivalent: "")
        reset.target = self
        let permissions = fileMenu.addItem(withTitle: "管理应用权限…", action: #selector(showSelectedPermissions), keyEquivalent: "")
        permissions.target = self
        mainMenu.addItem(fileItem)
        let selectionMenu = NSMenu(title: "选择")
        let selectionItem = NSMenuItem()
        selectionItem.submenu = selectionMenu
        selectionMenu.addItem(withTitle: "选择应用程序", action: #selector(selectApplication), keyEquivalent: "").target = self
        selectionMenu.addItem(withTitle: "选择所有服务文件", action: #selector(selectServiceFiles), keyEquivalent: "").target = self
        selectionMenu.addItem(.separator())
        selectionMenu.addItem(withTitle: "取消全选", action: #selector(deselectAll), keyEquivalent: "").target = self
        mainMenu.addItem(selectionItem)

        let helpMenu = NSMenu(title: "帮助")
        let helpItem = NSMenuItem(title: helpMenu.title, action: nil, keyEquivalent: "")
        helpItem.submenu = helpMenu
        helpMenu.addItem(withTitle: "磁盘访问权限…", action: #selector(openDiskAccessSettings), keyEquivalent: "").target = self
        mainMenu.addItem(helpItem)
        NSApp.mainMenu = mainMenu
        NSApp.helpMenu = helpMenu
    }

    private var canOpenMenuSheet: Bool {
        guard let window, window.attachedSheet == nil else { return false }
        // Store requests can precede SwiftUI attaching the sheet to the window.
        return !store.openingReview && !store.showRemove && !store.showPreferences && !store.showAbout &&
            !store.showLicense && !store.showTrialResults && store.permissionsApp == nil && store.infoApp == nil &&
            store.startupRequest == nil
    }

    @objc private func openAbout() {
        guard canOpenMenuSheet else { return }
        displayWindow()
        store.showAbout = true
    }

    @objc private func openSettings() {
        guard canOpenMenuSheet else { return }
        displayWindow()
        store.showPreferences = true
    }

    @objc private func openDiskAccessSettings() {
        guard canOpenMenuSheet else { return }
        displayWindow()
        store.openDiskAccessSettings()
    }

    @objc private func selectApplication() { store.selectFocusedApp(includeBundle: true) }
    @objc private func selectServiceFiles() { store.selectFocusedApp(includeBundle: false) }
    @objc private func deselectAll() { store.deselectAll() }

    @objc private func showSelectedPermissions() {
        guard store.tab == .applications, let app = store.selectedApp else { return }
        store.managePermissions(for: app)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(openAbout) || menuItem.action == #selector(openSettings) ||
            menuItem.action == #selector(openDiskAccessSettings) { return canOpenMenuSheet }
        if menuItem.action == #selector(showSelectedPermissions) { return store.tab == .applications && store.selectedApp != nil }
        if menuItem.action == #selector(chooseAppsToReset) { return store.canStartReset }
        if menuItem.action == #selector(openTrashOffer) { return store.canReviewTrashOffers }
        if menuItem.action == #selector(selectApplication) { return store.canSelectFocusedApp(includeBundle: true) }
        if menuItem.action == #selector(selectServiceFiles) { return store.canSelectFocusedApp(includeBundle: false) }
        if menuItem.action == #selector(deselectAll) {
            if store.tab == .applications { return store.queuedAppCount > 0 }
            if store.tab == .remains { return !store.selectedDeps.isEmpty }
            if store.tab == .extensions { return !store.selectedExtensionIDs.isEmpty }
            return false
        }
        return true
    }

    @objc private func chooseAppsToReset() {
        guard store.canStartReset, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要重置的应用程序"
        panel.prompt = "检查关联文件"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.store.resetApps(panel.urls) }
        }
    }

    private func configureMenuBar(_ enabled: Bool) {
        if !enabled {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "应用整理")
        item.button?.toolTip = "应用整理"
        let menu = NSMenu()
        for tab in [Tab.applications, .startup, .updates] {
            let option = NSMenuItem(title: tab.rawValue, action: #selector(openStatusTab(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = tab.rawValue
            menu.addItem(option)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "检查废纸篓中的应用", action: #selector(openTrashOffer), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: "退出应用整理", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    @objc private func openStatusTab(_ item: NSMenuItem) {
        if let name = item.representedObject as? String, let tab = Tab(rawValue: name) { store.tab = tab }
        displayWindow()
    }
}

@main
struct AppCleanerReplicaMain {
    static func main() {
        let app = NSApplication.shared
        let assistant = TrashAssistantDelegate.isAssistantBundle
        let delegate: NSApplicationDelegate = assistant ? TrashAssistantDelegate() : AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(assistant ? .accessory : .regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
