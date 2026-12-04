import CryptoKit
import Darwin
import Foundation

struct FinderAlias: Hashable, Sendable {
    enum Resolution {
        case file(URL)
        case missing
        case unavailable

        var resolvedURL: URL? {
            if case .file(let url) = self { return url }
            return nil
        }
    }

    private struct MissingLocation: Hashable, Sendable {
        let url: URL
        let volume: URL
        let uuid: String

        init?(bookmark: Data) {
            let keys: Set<URLResourceKey> = [.pathKey, .volumeURLKey, .volumeUUIDStringKey]
            guard let values = URL.resourceValues(forKeys: keys, fromBookmarkData: bookmark),
                  let path = values.path, path.hasPrefix("/"),
                  let volume = values.volume, volume.isFileURL,
                  let uuid = values.volumeUUIDString, !uuid.isEmpty else { return nil }
            url = URL(fileURLWithPath: path).standardizedFileURL
            self.volume = volume.standardizedFileURL
            self.uuid = uuid
        }

        init?(symbolicLink file: RemovalTarget) {
            guard let bytes = file.identity.symbolicLinkDestination,
                  let name = String(data: bytes, encoding: .utf8) else { return nil }
            let parentPath = file.url.deletingLastPathComponent().path
            let path = name.hasPrefix("/") ? name : parentPath + "/" + name
            let destination = URL(fileURLWithPath: path).standardizedFileURL
            var ancestor = (path as NSString).deletingLastPathComponent
            var info = stat()
            while lstat(ancestor, &info) != 0 {
                guard errno == ENOENT, ancestor != "/", !ancestor.isEmpty else { return nil }
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
            let parent = URL(fileURLWithPath: ancestor, isDirectory: true).standardizedFileURL
            guard let identity = FileIdentity(parent), identity.isDirectory, RemovalEntry.matches(info, identity),
                  let values = try? parent.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey, .volumeIsLocalKey]),
                  let volume = values.volume, let uuid = values.volumeUUIDString,
                  values.volumeIsLocal == true else { return nil }
            let components = destination.pathComponents
            if components.count > 2, components[1] == "Volumes",
               volume.path != "/Volumes/" + components[2] { return nil }
            url = destination
            self.volume = volume.standardizedFileURL
            self.uuid = uuid
        }

        var isMissingOnMountedVolume: Bool {
            let mount = URL(fileURLWithPath: volume.path, isDirectory: true)
            guard let values = try? mount.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey]),
                  values.volumeUUIDString == uuid, values.volumeIsLocal == true else { return false }
            let prefix = volume.path == "/" ? "/" : volume.path + "/"
            guard url.path.hasPrefix(prefix), url.path != volume.path else { return false }
            var info = stat()
            return lstat(url.path, &info) == -1 && errno == ENOENT
        }
    }

    let file: RemovalTarget
    let application: AppInstallation?
    private let missingLocation: MissingLocation?
    private let bookmarkHash: Data?

    init?(at url: URL, resolution: Resolution) {
        let file: RemovalTarget
        let bookmark: Data?
        if let link = RemovalTarget(symbolicLinkAt: url) {
            file = link
            bookmark = nil
        } else {
            guard FileIdentity.hasDirectPath(url),
                  let alias = RemovalTarget(url.resolvingSymlinksInPath()), !alias.identity.isDirectory,
                  let data = Self.readBookmark(alias) else { return nil }
            file = alias
            bookmark = data
        }
        switch resolution {
        case .file(let path):
            guard path.pathExtension.lowercased() == "app", let app = AppInstallation(at: path) else { return nil }
            application = app
            missingLocation = nil
        case .missing:
            let location = bookmark.flatMap(MissingLocation.init(bookmark:)) ?? MissingLocation(symbolicLink: file)
            guard let location, location.isMissingOnMountedVolume else { return nil }
            application = nil
            missingLocation = location
        case .unavailable:
            return nil
        }
        self.file = file
        bookmarkHash = bookmark.map { Data(SHA256.hash(data: $0)) }
    }

    static func resolve(_ alias: URL) -> Resolution {
        var info = stat()
        if lstat(alias.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            if stat(alias.path, &info) == 0 { return .file(alias.resolvingSymlinksInPath()) }
            return errno == ENOENT ? .missing : .unavailable
        }
        do {
            let url = try URL(resolvingAliasFileAt: alias, options: [.withoutMounting, .withoutUI])
            guard url.isFileURL else { return .unavailable }
            return .file(url.resolvingSymlinksInPath())
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain,
               [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(error.code) {
                return .missing
            }
            return .unavailable
        }
    }

    func matches(afterRemoving removed: Set<FileIdentity> = []) -> Bool {
        guard file.isCurrent else { return false }
        if let bookmarkHash {
            guard let bookmark = Self.readBookmark(file), Data(SHA256.hash(data: bookmark)) == bookmarkHash else { return false }
        }
        let resolution = Self.resolve(file.url)
        if let application {
            let didRemove = removed.contains(application.target.identity)
            switch resolution {
            case .file(let url):
                guard FileIdentity(url) == application.target.identity else { return false }
                return didRemove || (url.path == application.url.path && application.isCurrent)
            case .missing:
                // An app moved across volumes or permanently deleted may no longer resolve through Finder.
                return didRemove
            case .unavailable:
                return false
            }
        }
        guard case .missing = resolution else { return false }
        return missingLocation?.isMissingOnMountedVolume == true
    }

    private static func readBookmark(_ file: RemovalTarget) -> Data? {
        guard file.isCurrent, (try? file.url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true,
              let bookmark = try? URL.bookmarkData(withContentsOf: file.url), file.isCurrent else { return nil }
        return bookmark
    }
}
