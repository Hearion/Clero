import Foundation

/// A downloaded installer: a disk image, package or archive in Downloads or on the Desktop, and the installed
/// app it put in place, when one is found by name.
struct DiskInstaller: Identifiable, Sendable, Equatable {
    let file: DiskLargeFile
    let installedApp: InstalledApp?

    var id: String { file.id }

    struct InstalledApp: Sendable, Equatable {
        let name: String
        let url: URL
    }
}

/// Finds installers the user downloaded and matches them to installed apps. A `Visual Studio Code 1.96.dmg`
/// whose app is in /Applications has done its job; that is the whole test, so nothing is mounted or opened.
struct InstallerScanner: Sendable {
    let home: URL
    var applicationFolders: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
    ]
    /// Where downloads land, and how deep to look: a download is often unpacked into a folder of its own.
    var places: [(folder: String, depth: Int)] = [("Downloads", 2), ("Desktop", 1)]

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip"]
    /// An archive is listed only when it matches an installed app: most archives are not installers.
    static let archiveExtensions: Set<String> = ["zip"]

    func scan(rootID: (URL) -> String) -> [DiskInstaller] {
        let apps = installedApps()
        var found: [DiskInstaller] = []
        for place in places {
            let folder = home.appendingPathComponent(place.folder, isDirectory: true)
            for url in candidates(in: folder, depth: place.depth) {
                let ext = url.pathExtension.lowercased()
                // Most archives are not installers: "WhatsApp Chat - Ann.zip" or "Desktop backup.zip" only
                // begin with an app's name, so an archive must be named exactly for one.
                let isArchive = Self.archiveExtensions.contains(ext)
                let app = Self.match(url.lastPathComponent, among: apps, wholeName: isArchive)
                if isArchive && app == nil { continue }
                guard let file = Self.file(url, rootID: rootID(url)) else { continue }
                found.append(DiskInstaller(file: file, installedApp: app))
            }
        }
        return found.sorted { $0.file.size > $1.file.size }
    }

    private func candidates(in folder: URL, depth: Int) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        let keySet = Set(keys)
        guard depth > 0, let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for item in items {
            guard let values = try? item.resourceValues(forKeys: keySet), values.isSymbolicLink != true else { continue }
            let ext = item.pathExtension.lowercased()
            if Self.installerExtensions.contains(ext) || Self.archiveExtensions.contains(ext) {
                // A flat .pkg is a file; a bundle .pkg or .mpkg is a folder the Finder shows as one.
                out.append(item)
            } else if values.isDirectory == true, values.isPackage != true,
                      !DiskSpaceScanner.bundleExtensions.contains(ext) {
                out += candidates(in: item, depth: depth - 1)
            }
        }
        return out
    }

    private static func file(_ url: URL, rootID: String) -> DiskLargeFile? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .contentModificationDateKey,
                                         .contentAccessDateKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        var size = Int64(values.totalFileAllocatedSize ?? 0)
        var items = 1
        if values.isDirectory == true {
            size = 0
            items = 0
            let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
                                                        options: [], errorHandler: { _, _ in true })
            while let item = walker?.nextObject() as? URL {
                guard let bytes = (try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize
                else { continue }
                size += Int64(bytes)
                items += 1
            }
        }
        let kind: DiskFileKind = url.pathExtension.lowercased() == "dmg" ? .diskImage
            : url.pathExtension.lowercased() == "zip" ? .archive : .installer
        return DiskLargeFile(id: url.path, url: url, name: url.lastPathComponent, size: size, items: max(1, items),
                             modified: values.contentModificationDate, opened: values.contentAccessDate, kind: kind,
                             isPackage: values.isDirectory == true, rootID: rootID, inCloud: false)
    }

    // MARK: Matching

    struct App: Sendable {
        let name: String
        let url: URL
        let keys: Set<String>
    }

    func installedApps() -> [App] {
        let folders = applicationFolders + [home.appendingPathComponent("Applications", isDirectory: true)]
        var apps: [App] = []
        for folder in folders {
            guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                             options: [.skipsHiddenFiles]) else { continue }
            for url in items where url.pathExtension.lowercased() == "app" {
                let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
                let name = url.deletingPathExtension().lastPathComponent
                var names = [name]
                for key in ["CFBundleName", "CFBundleDisplayName"] {
                    if let value = info?[key] as? String { names.append(value) }
                }
                if let identifier = info?["CFBundleIdentifier"] as? String,
                   let last = identifier.split(separator: ".").last {
                    names.append(String(last))
                }
                let keys = Set(names.map(Self.key).filter { $0.count >= 3 })
                if !keys.isEmpty { apps.append(App(name: name, url: url, keys: keys)) }
            }
        }
        return apps
    }

    /// The installed app an installer's file name stands for. Versions, architectures and words such as
    /// "installer" are dropped from the name; what is left must be the app's name, or begin with it at a word
    /// boundary (`Docker-arm64` is Docker, `Codex` is not `Code`).
    static func match(_ fileName: String, among apps: [App], wholeName: Bool = false) -> DiskInstaller.InstalledApp? {
        let words = significantWords(of: fileName)
        guard !words.isEmpty else { return nil }
        var prefixes: [String] = []
        for count in stride(from: words.count, through: wholeName ? words.count : 1, by: -1) {
            prefixes.append(key(words.prefix(count).joined()))
        }
        for prefix in prefixes where prefix.count >= 3 {
            if let app = apps.first(where: { $0.keys.contains(prefix) }) {
                return .init(name: app.name, url: app.url)
            }
        }
        return nil
    }

    private static let noise: Set<String> = [
        "arm", "arm64", "aarch64", "x64", "x86", "x8664", "amd64", "intel", "universal", "apple", "silicon", "mac",
        "macos", "osx", "darwin", "installer", "install", "setup", "latest", "release", "stable", "beta", "dmg",
        "pkg", "zip", "signed", "notarized", "full", "offline", "online", "en", "us", "zh", "cn", "x", "for",
    ]

    static func significantWords(of fileName: String) -> [String] {
        var stem = fileName
        while let dot = stem.lastIndex(of: "."), installerExtensions.union(archiveExtensions)
            .contains(String(stem[stem.index(after: dot)...]).lowercased()) {
            stem = String(stem[..<dot])
        }
        // A browser's duplicate suffix, such as "Docker (1)".
        if let range = stem.range(of: #"\s*\(\d+\)$"#, options: .regularExpression) { stem.removeSubrange(range) }
        var words: [String] = []
        for raw in stem.split(whereSeparator: { " -_+().,[]".contains($0) }) {
            let word = raw.lowercased()
            // A version, a build number or a date: once one appears, the name has ended.
            if word.first?.isNumber == true || (word.hasPrefix("v") && word.dropFirst().first?.isNumber == true) { break }
            if noise.contains(word) { continue }
            words.append(word)
        }
        if let last = words.last, last.hasSuffix("installer"), last.count > "installer".count {
            words[words.count - 1] = String(last.dropLast("installer".count))
        }
        return words
    }

    static func key(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}
