import Foundation
import CoreFoundation
import Darwin

struct LegacySafariRegistry: Hashable, Sendable {
    let target: RemovalTarget
    let data: Data

    var isCurrent: Bool {
        (try? LegacySafariRegistration.readContents(of: target)) == data
    }
}

struct LegacySafariRemoval: Hashable, Sendable {
    let registry: LegacySafariRegistry
    let registration: LegacySafariRegistration
    let archive: RemovalTarget
    let cache: RemovalTarget?
    let cacheSize: Int64

    var files: [RemovalTarget] { [archive] + (cache.map { [$0] } ?? []) }

    var filesAreAbsent: Bool {
        files.allSatisfy { target in
            guard target.hasSameParent else { return false }
            var info = stat()
            return lstat(target.url.path, &info) != 0 && errno == ENOENT
        }
    }
}

extension Scanner {
    func chromeExtensions(in home: URL, onScanError: ((URL, Error) -> Void)? = nil) -> [ExtensionRecord] {
        let root = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        guard FileIdentity.hasDirectPath(root),
              let profiles = scanDirectoryContents(at: root, options: .skipsHiddenFiles, onScanError: onScanError),
              FileIdentity(root)?.isDirectory == true else { return [] }
        var items: [ExtensionRecord] = []
        for profile in profiles {
            guard let profileTarget = RemovalTarget(profile), profileTarget.identity.isDirectory else { continue }
            let extensions = profile.appendingPathComponent("Extensions")
            guard FileIdentity(extensions)?.isDirectory == true else { continue }
            let folders = scanDirectoryContents(at: extensions, keys: [.isDirectoryKey], options: .skipsHiddenFiles,
                                                onScanError: onScanError) ?? []
            if folders.isEmpty { continue }
            let preferences = ["Secure Preferences", "Preferences"].compactMap { name in
                (chromiumJSON(at: profile.appendingPathComponent(name))["extensions"] as? [String: Any])?["settings"] as? [String: [String: Any]]
            }
            for folder in folders {
                let id = folder.lastPathComponent
                guard isChromiumExtensionID(id), let record = preferences.lazy.compactMap({ $0[id] }).first,
                      let path = record["path"] as? String else { continue }
                let relative = path.hasPrefix(extensions.path + "/")
                    ? String(path.dropFirst(extensions.path.count + 1)) : path
                let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, parts[0] == id, ![".", "..", ""].contains(parts[1]) else { continue }
                let version = folder.appendingPathComponent(String(parts[1]))
                guard FileIdentity(version)?.isDirectory == true,
                      let name = chromiumExtensionName(in: version, fallback: id) else { continue }
                let location = record["location"] as? Int
                let pagePath = location == 5 || location == 10 ? "chrome://extensions/" : "chrome://extensions/?id=\(id)"
                guard let page = URL(string: pagePath) else { continue }
                let browser = ExtensionRecord.Browser(product: .chrome, context: profile.lastPathComponent,
                                                      page: page, enabled: chromiumPreferenceEnabled(record),
                                                      profile: profileTarget)
                items.append(ExtensionRecord(name: name, path: folder, kind: .browser,
                                             size: chromiumExtensionSize(folder, profile: profile), browser: browser))
            }
        }
        return items
    }

    func operaExtensions(in home: URL, onScanError: ((URL, Error) -> Void)? = nil) -> [ExtensionRecord] {
        let product = ExtensionRecord.Browser.Product.opera
        let profile = home.appendingPathComponent("Library/Application Support/\(product.bundleID)")
        let root = profile.appendingPathComponent("Extensions")
        let directoryKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        func isDirectory(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: directoryKeys) else { return false }
            return values.isDirectory == true && values.isSymbolicLink == false
        }
        guard FileIdentity.hasDirectPath(root),
              let folders = scanDirectoryContents(at: root, keys: Array(directoryKeys), options: .skipsHiddenFiles,
                                                  onScanError: onScanError),
              isDirectory(profile), isDirectory(root) else { return [] }
        return folders.compactMap { folder in
            let id = folder.lastPathComponent
            guard isChromiumExtensionID(id), isDirectory(folder),
                  let versions = scanDirectoryContents(at: folder, keys: Array(directoryKeys), options: .skipsHiddenFiles,
                                                       onScanError: onScanError) else { return nil }
            let newestFirst = versions.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            for version in newestFirst where isDirectory(version) {
                let manifest = version.appendingPathComponent("manifest.json")
                guard let values = try? manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink == false,
                      let name = chromiumExtensionName(in: version, fallback: id), !name.isEmpty else { continue }
                let browser = ExtensionRecord.Browser(product: product, context: "", page: URL(string: "opera:extensions"))
                return ExtensionRecord(name: name, path: folder, kind: .browser,
                                       size: chromiumExtensionSize(folder, profile: profile), browser: browser)
            }
            return nil
        }
    }

    func firefoxExtensions(in home: URL, onScanError: ((URL, Error) -> Void)? = nil) -> [ExtensionRecord] {
        let root = home.appendingPathComponent("Library/Application Support/Firefox")
        guard let page = URL(string: "about:addons") else { return [] }

        return firefoxProfiles(in: root, onScanError: onScanError).flatMap { profile in
            let path = profile.target.url
            // extensions.json is the list of what is installed. addons.json only caches the store's
            // descriptions, so it misses add-ons installed from a file and can name ones that are gone.
            let installed = firefoxAddons(path.appendingPathComponent("extensions.json"))
            let storeNames = firefoxAddons(path.appendingPathComponent("addons.json"))
                .reduce(into: [String: String]()) { names, addon in
                    if let id = addon["id"] as? String, names[id] == nil { names[id] = extensionName(addon["name"]) }
                }
            let directory = path.appendingPathComponent("extensions")
            var seen = Set<URL>()
            return installed.compactMap { addon -> ExtensionRecord? in
                guard addon["location"] as? String == "app-profile", addon["type"] as? String == "extension",
                      let id = addon["id"] as? String, !id.isEmpty, id != ".", id != "..",
                      !id.contains("/"), !id.contains("\0") else { return nil }
                let name = extensionName((addon["defaultLocale"] as? [String: Any])?["name"]) ?? storeNames[id] ?? id
                let candidate = directory.appendingPathComponent("\(id).xpi", isDirectory: false)
                guard candidate.resolvingSymlinksInPath().path == candidate.path,
                      (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      seen.insert(candidate).inserted else { return nil }
                let enabled = addon["visible"] as? Bool != false ? addon["active"] as? Bool : nil
                let browser = ExtensionRecord.Browser(product: .firefox, context: profile.name, page: page,
                                                      enabled: enabled, profile: profile.target)
                return ExtensionRecord(name: name, path: candidate, kind: .browser,
                                       size: allocatedSize(candidate), browser: browser)
            }
        }
    }

    func safariExtensions(in apps: [AppRecord], onScanError: ((URL, Error) -> Void)? = nil) -> [ExtensionRecord] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let bundled = apps.flatMap { app in
            app.installations.flatMap { installation -> [ExtensionRecord] in
                let appPath = installation.path
                let folder = appPath.appendingPathComponent("Contents/PlugIns")
                guard folder.resolvingSymlinksInPath().path == folder.path,
                      let entries = scanDirectoryContents(at: folder, keys: Array(keys), options: .skipsHiddenFiles,
                                                          onScanError: onScanError) else { return [] }
                let appName = appPath == app.path ? app.name
                    : localizedAppName(appPath) ?? appPath.deletingPathExtension().lastPathComponent
                let browser = ExtensionRecord.Browser(product: .safari, context: appName, containingApp: appPath)
                return entries.compactMap { path in
                    guard path.pathExtension == "appex", let values = try? path.resourceValues(forKeys: keys),
                          values.isDirectory == true, values.isSymbolicLink == false,
                          let bundle = BundleInfo.read(at: path),
                          let info = bundle["NSExtension"] as? [String: Any],
                          let point = info["NSExtensionPointIdentifier"] as? String, point.hasPrefix("com.apple.Safari."),
                          let name = localizedAppName(path, keys: ["CFBundleDisplayName"])
                            ?? extensionName(bundle["CFBundleDisplayName"]) else { return nil }
                    return ExtensionRecord(name: name, path: path, kind: .browser, size: 0, browser: browser)
                }
            }
        }
        return bundled + legacySafariExtensions(in: fm.homeDirectoryForCurrentUser, onScanError: onScanError)
    }

    private func legacySafariExtensions(in home: URL, onScanError: ((URL, Error) -> Void)?) -> [ExtensionRecord] {
        let root = home.appendingPathComponent("Library/Safari/Extensions")
        guard let registry = RemovalTarget(root.appendingPathComponent("Extensions.plist")) else {
            if onScanError != nil && FileIdentity.hasDirectPath(root) {
                _ = scanDirectoryContents(at: root, onScanError: onScanError)
            }
            return []
        }
        let data: Data
        do { data = try LegacySafariRegistration.readContents(of: registry) }
        catch {
            onScanError?(root, error)
            return []
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let installed = plist["Installed Extensions"] as? [Any],
              let archives = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                              errorHandler: scanErrorHandler(onScanError)) else { return [] }
        let entries = installed.compactMap { $0 as? [String: Any] }
        let registered = Set(entries.compactMap { entry -> String? in
            guard extensionName(entry["Bundle Identifier"]) != nil else { return nil }
            return entry["Archive File Name"] as? String
        })
        guard !registered.isEmpty else { return [] }

        let candidates = archives.compactMap { value -> RemovalTarget? in
            guard let archive = value as? URL, archive.pathExtension == "safariextz",
                  registered.contains(archive.lastPathComponent),
                  let target = RemovalTarget(symbolicLinkAt: archive) ?? RemovalTarget(archive),
                  !target.identity.isDirectory else { return nil }
            return target
        }
        let caches = home.appendingPathComponent("Library/Caches/com.apple.Safari/Extensions")
        // The cache name comes from the archive filename, even for nested archives.
        let cacheClaims = Dictionary(grouping: entries.compactMap { $0["Archive File Name"] as? String }) {
            legacySafariCacheName($0).lowercased()
        }
        let archivesByName = Dictionary(grouping: candidates) { $0.url.lastPathComponent.lowercased() }
        let bundleClaims = Dictionary(grouping: entries.compactMap {
            extensionName($0["Bundle Identifier"])?.lowercased()
        }, by: { $0 })
        let registrations = installed.enumerated().reduce(into: [String: LegacySafariRegistration]()) { registrations, pair in
            let (index, value) = pair
            guard let entry = value as? [String: Any], let filename = entry["Archive File Name"] as? String,
                  let identifier = extensionName(entry["Bundle Identifier"]),
                  bundleClaims[identifier.lowercased()]?.count == 1,
                  cacheClaims[legacySafariCacheName(filename).lowercased()]?.count == 1,
                  let registration = LegacySafariRegistration(registry: registry, entry: entry, index: index)
            else { return }
            registrations[filename] = registration
        }
        let snapshot = LegacySafariRegistry(target: registry, data: data)
        let browser = ExtensionRecord.Browser(product: .safari, context: "")
        return candidates.map { archive in
            let filename = archive.url.lastPathComponent
            let cacheName = legacySafariCacheName(filename)
            let cacheURL = caches.appendingPathComponent(cacheName)
            let cache = RemovalTarget(symbolicLinkAt: cacheURL) ?? RemovalTarget(cacheURL)
            let cacheSize = cache.map { $0.identity.isSymbolicLink ? 0 : allocatedSize($0.url) } ?? 0
            let archiveSize = archive.identity.isSymbolicLink ? 0 : allocatedSize(archive.url)
            let canRemove = archivesByName[filename.lowercased()]?.count == 1
                && (cache != nil || legacySafariCacheIsAbsent(cacheURL))
            let removal = canRemove ? registrations[filename].map { registration in
                LegacySafariRemoval(registry: snapshot, registration: registration, archive: archive,
                                    cache: cache, cacheSize: cacheSize)
            } : nil
            return ExtensionRecord(name: archive.url.deletingPathExtension().lastPathComponent,
                                   path: archive.url, kind: .browser, size: archiveSize + cacheSize, browser: browser,
                                   removable: removal != nil, removalTarget: removal?.archive, legacySafariRemoval: removal)
        }
    }

    private func legacySafariCacheName(_ filename: String) -> String {
        filename.replacingOccurrences(of: ".safariextz", with: ".safariextension")
    }

    private func legacySafariCacheIsAbsent(_ url: URL) -> Bool {
        guard FileIdentity.hasDirectPath(url.deletingLastPathComponent()) else { return false }
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
    }

    private func firefoxProfiles(in root: URL, onScanError: ((URL, Error) -> Void)?) -> [(name: String, target: RemovalTarget)] {
        let file = root.appendingPathComponent("profiles.ini")
        let contents: String
        do { contents = try String(contentsOf: file, encoding: .utf8) }
        catch {
            onScanError?(root, error)
            return []
        }
        var profiles: [[String: String]] = []
        var isProfile = false
        for line in contents.components(separatedBy: .newlines) {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("[") {
                isProfile = field.hasPrefix("[Profile") && field.hasSuffix("]")
                    && Int(field.dropFirst("[Profile".count).dropLast()) != nil
                if isProfile { profiles.append([:]) }
            } else if isProfile, let separator = field.firstIndex(of: "=") {
                let key = field[..<separator].trimmingCharacters(in: .whitespaces)
                let value = field[field.index(after: separator)...].trimmingCharacters(in: .whitespaces)
                profiles[profiles.count - 1][key] = value
            }
        }
        let root = root.resolvingSymlinksInPath()
        var seen = Set<URL>()
        return profiles.compactMap { profile in
            guard let relative = profile["Path"], !relative.isEmpty, !relative.hasPrefix("/"),
                  profile["IsRelative"] != "0" else { return nil }
            let path = root.appendingPathComponent(relative).resolvingSymlinksInPath()
            guard path.path.hasPrefix(root.path + "/"),
                  let target = RemovalTarget(path), target.identity.isDirectory,
                  seen.insert(path).inserted else { return nil }
            return (extensionName(profile["Name"]) ?? path.lastPathComponent, target)
        }
    }

    private func firefoxAddons(_ url: URL) -> [[String: Any]] {
        guard let addons = extensionJSON(at: url)["addons"] as? [Any] else { return [] }
        return addons.compactMap { $0 as? [String: Any] }
    }

    private func extensionJSON(at url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func isChromiumExtensionID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (97...112).contains($0) }
    }

    private func chromiumExtensionName(in version: URL, fallback id: String) -> String? {
        let manifest = chromiumJSON(at: version.appendingPathComponent("manifest.json"))
        guard let name = manifest["name"] as? String else { return nil }
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__"), name.count > 8 else { return name }
        let key = String(name.dropFirst(6).dropLast(2))
        let locales = [manifest["default_locale"] as? String, "en", "en_US", "zh_CN"].compactMap { $0 }
        for locale in locales where !locale.isEmpty && locale.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }) {
            let messages = chromiumJSON(at: version.appendingPathComponent("_locales/\(locale)/messages.json"))
            let message = messages.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }
            if let localized = (message?.value as? [String: Any])?["message"] as? String { return localized }
        }
        return id
    }

    private func chromiumExtensionSize(_ folder: URL, profile: URL) -> Int64 {
        let id = folder.lastPathComponent
        let storage = [
            "Local Extension Settings/\(id)",
            "Sync Extension Settings/\(id)",
            "Managed Extension Settings/\(id)",
            "IndexedDB/chrome-extension_\(id)_0.indexeddb.leveldb",
            "IndexedDB/chrome-extension_\(id)_0.indexeddb.blob",
        ]
        return storage.reduce(allocatedSize(folder)) { total, relative in
            let path = profile.appendingPathComponent(relative)
            return total + (FileIdentity(path) == nil ? 0 : allocatedSize(path))
        }
    }

    private func chromiumJSON(at url: URL) -> [String: Any] {
        guard FileIdentity(url)?.isDirectory == false else { return [:] }
        return extensionJSON(at: url)
    }

    private func chromiumPreferenceEnabled(_ record: [String: Any]) -> Bool? {
        func integer(_ value: Any?) -> Int? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number == NSNumber(value: number.intValue) else { return nil }
            return number.intValue
        }
        if let reasons = record["disable_reasons"] as? [Any] {
            guard reasons.allSatisfy({ integer($0).map { $0 > 0 } == true }) else { return nil }
            return reasons.isEmpty
        }
        let mask = integer(record["disable_reasons"])
        if record["disable_reasons"] != nil, mask.map({ $0 >= 0 }) != true { return nil }
        if let mask, mask > 0 { return false }
        if let state = record["state"] {
            switch integer(state) {
            case 0: return false
            case 1: return true
            default: return nil
            }
        }
        return mask == 0 ? true : nil
    }

    private func extensionName(_ value: Any?) -> String? {
        guard let name = value as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }
}
