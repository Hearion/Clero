import Darwin
import Foundation

struct ScanAccessReport: Sendable, Equatable {
    enum Scope: CaseIterable, Hashable, Sendable {
        case applications
        case remains
        case extensions
    }

    private var blockedPaths: [Scope: Set<String>] = [:]

    // A report accumulates permission failures for one scan.
    mutating func inspect(_ folders: [URL], for scope: Scope) {
        for folder in folders where folder.isFileURL {
            guard let code = Self.directoryReadError(at: folder) else { continue }
            record(NSError(domain: NSPOSIXErrorDomain, code: Int(code)), at: folder, for: scope)
        }
    }

    mutating func record(_ error: Error, at folder: URL, for scope: Scope) {
        guard folder.isFileURL, Self.isPermissionError(error) else { return }
        // Keep the path the scanner tried, including paths through symbolic links.
        blockedPaths[scope, default: []].insert(folder.path)
    }

    func blocked(in scope: Scope) -> [URL] {
        Self.sortedFolderURLs(for: blockedPaths[scope] ?? [])
    }

    var blockedFolders: [URL] {
        let allPaths = blockedPaths.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        return Self.sortedFolderURLs(for: allPaths)
    }

    private static func directoryReadError(at folder: URL) -> Int32? {
        // Preserve permission errors from an ancestor that the scanner cannot traverse.
        guard let directory = opendir(folder.path) else { return errno }
        defer { closedir(directory) }
        errno = 0
        if readdir(directory) == nil && errno != 0 { return errno }
        return nil
    }

    private static func sortedFolderURLs(for paths: Set<String>) -> [URL] {
        paths.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        var underlying: NSError? = error as NSError
        while let current = underlying {
            if current.domain == NSCocoaErrorDomain && current.code == NSFileReadNoPermissionError {
                return true
            }
            if current.domain == NSPOSIXErrorDomain &&
                (current.code == Int(POSIXErrorCode.EACCES.rawValue) || current.code == Int(POSIXErrorCode.EPERM.rawValue)) {
                return true
            }
            underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
