import Darwin
import Foundation
import Security

enum SystemExtensionInventory {
    static let dependencyKind = "系统扩展"

    /// A bundle embedded in one specific app installation. Its presence does not report registration or approval.
    struct Entry: Equatable, Sendable {
        let path: URL
        let title: String
        let bundleIdentifier: String
    }

    struct Deployment {
        let entry: Entry
        let team: String
    }

    static func scan(in application: URL, bundleIdentifier: String) -> [Entry] {
        guard application.pathExtension.lowercased() == "app", isBundleIdentifier(bundleIdentifier) else { return [] }

        let contents = application.appendingPathComponent("Contents", isDirectory: true)
        let directory = contents.appendingPathComponent("Library/SystemExtensions", isDirectory: true)
        guard let directoryIdentity = FileIdentity(directory), directoryIdentity.isDirectory,
              let hostInfo = readInfo(contents.appendingPathComponent("Info.plist")),
              hostInfo["CFBundleIdentifier"] as? String == bundleIdentifier,
              let candidates = try? FileManager.default.contentsOfDirectory(
                  at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }

        let entries = candidates.compactMap { path -> Entry? in
            guard FileIdentity(path.deletingLastPathComponent()) == directoryIdentity,
                  let entry = extensionBundle(at: path), entry.bundleIdentifier != bundleIdentifier else { return nil }
            return entry
        }
        guard FileIdentity(directory) == directoryIdentity else { return [] }
        return entries.sorted { $0.path.path < $1.path.path }
    }

    static func deployments(in root: URL = URL(fileURLWithPath: "/Library/SystemExtensions", isDirectory: true)) -> [String: [Deployment]] {
        let fm = FileManager.default
        guard let rootIdentity = FileIdentity(root), rootIdentity.isDirectory,
              let directories = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { return [:] }
        let results = directories.flatMap { directory -> [Deployment] in
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  FileIdentity(directory.deletingLastPathComponent()) == rootIdentity,
                  let identity = FileIdentity(directory), identity.isDirectory,
                  let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { return [] }
            return children.compactMap { path in
                guard FileIdentity(path.deletingLastPathComponent()) == identity,
                      let entry = extensionBundle(at: path),
                      let signing = verifiedSigning(of: path, identifier: entry.bundleIdentifier) else { return nil }
                return Deployment(entry: entry, team: signing.team)
            }
        }
        guard FileIdentity(root) == rootIdentity else { return [:] }
        return Dictionary(grouping: results, by: \.entry.bundleIdentifier)
    }

    static func deployments(for applications: [URL], bundleIdentifier: String,
                            from deployments: [String: [Deployment]]) -> [Entry] {
        guard !deployments.isEmpty else { return [] }
        var recorded = Set<URL>()
        return applications.flatMap { application -> [Entry] in
            let candidates = scan(in: application, bundleIdentifier: bundleIdentifier).filter {
                deployments[$0.bundleIdentifier] != nil
            }
            guard !candidates.isEmpty, let host = verifiedSigning(of: application, identifier: bundleIdentifier) else { return [] }
            return candidates.flatMap { embedded -> [Entry] in
                guard let signing = verifiedSigning(of: embedded.path, identifier: embedded.bundleIdentifier),
                      host.team == signing.team || signing.redistributable else { return [] }
                return (deployments[embedded.bundleIdentifier] ?? []).compactMap { deployment in
                    guard deployment.team == signing.team, recorded.insert(deployment.entry.path).inserted else { return nil }
                    return deployment.entry
                }
            }
        }.sorted { $0.path.path < $1.path.path }
    }

    private static func extensionBundle(at path: URL) -> Entry? {
        let suffix = path.pathExtension.lowercased()
        guard suffix == "systemextension" || suffix == "dext", let identity = FileIdentity(path),
              identity.isDirectory else { return nil }

        // DriverKit bundles can use a flat layout with Info.plist at the bundle root.
        let nestedInfo = path.appendingPathComponent("Contents/Info.plist")
        let info = suffix == "dext" ? readInfo(path.appendingPathComponent("Info.plist")) ?? readInfo(nestedInfo)
            : readInfo(nestedInfo)
        let packageType = suffix == "dext" ? "DEXT" : "SYSX"
        guard let info, info["CFBundlePackageType"] as? String == packageType,
              let identifier = info["CFBundleIdentifier"] as? String, isBundleIdentifier(identifier),
              FileIdentity(path) == identity else { return nil }

        let title = ["CFBundleDisplayName", "CFBundleName"].compactMap { key in
            (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first(where: { !$0.isEmpty }) ?? path.deletingPathExtension().lastPathComponent
        return Entry(path: path, title: title, bundleIdentifier: identifier)
    }

    private static func verifiedSigning(of url: URL, identifier: String) -> (team: String, redistributable: Bool)? {
        let noNetworkAccess: UInt32 = 1 << 29
        // Only the signer matters here; validating every resource would read the whole host app on each scan.
        let validationFlags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures)
                                             | UInt32(kSecCSDoNotValidateResources) | noNetworkAccess)
        let informationFlags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var result: CFDictionary?
        guard let identity = FileIdentity(url),
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(code, validationFlags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, informationFlags, &result) == errSecSuccess,
              let info = result as? [String: Any], info[kSecCodeInfoIdentifier as String] as? String == identifier,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              FileIdentity(url) == identity else { return nil }
        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return (team, entitlements?["com.apple.developer.system-extension.redistributable"] as? Bool == true)
    }

    private static func isBundleIdentifier(_ value: String) -> Bool {
        let characters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-.")
        return !value.isEmpty && value.rangeOfCharacter(from: characters.inverted) == nil
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }

    private static func readInfo(_ url: URL) -> [String: Any]? {
        guard let identity = FileIdentity(url), !identity.isDirectory else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let limit = 4 * 1024 * 1024
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              UInt64(truncatingIfNeeded: opened.st_dev) == identity.device,
              UInt64(truncatingIfNeeded: opened.st_ino) == identity.inode,
              opened.st_size > 0, opened.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count <= limit,
              FileIdentity(url) == identity else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }
}
