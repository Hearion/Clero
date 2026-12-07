import Darwin
import Foundation
import Security

enum EmbeddedHelperIdentifiers {
    static func scan(in application: URL, bundleIdentifier: String) -> Set<String> {
        let fileManager = FileManager.default
        let contents = application.appendingPathComponent("Contents", isDirectory: true)
        let parent = bundleIdentifier.lowercased()
        let prefix = parent + "."
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]

        let candidates = ["Helpers", "MacOS"].flatMap { folder -> [URL] in
            let directory = contents.appendingPathComponent(folder, isDirectory: true)
            guard FileIdentity(directory)?.isDirectory == true else { return [] }
            return (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles])) ?? []
        }
        let possibleHelpers: [SigningIdentity] = candidates.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink == false, fileManager.isExecutableFile(atPath: url.path),
                  let signer = SigningIdentity(at: url), signer.identifier.lowercased().hasPrefix(prefix) else { return nil }
            return signer
        }
        guard !possibleHelpers.isEmpty, let owner = SigningIdentity(at: application),
              owner.identifier.lowercased() == parent,
              possibleHelpers.contains(where: { $0.team == owner.team }),
              owner.verifies() else { return [] }

        return Set(possibleHelpers.compactMap { signer in
            guard signer.team == owner.team, signer.verifies() else { return nil }
            return signer.identifier.lowercased()
        })
    }
}

/// Returns verified inventory paths. Callers display both kinds as read-only.
enum PrivilegedHelperInventory {
    static let helperDirectory = URL(fileURLWithPath: "/Library/PrivilegedHelperTools", isDirectory: true)
    static let daemonDirectory = URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)

    static func scan(in application: URL, bundleIdentifier: String) -> [URL] {
        guard let owner = SigningIdentity(at: application), owner.identifier.utf8.elementsEqual(bundleIdentifier.utf8),
              !owner.privilegedExecutables.isEmpty,
              trustedEntry(helperDirectory.deletingLastPathComponent(), type: S_IFDIR) != nil,
              trustedEntry(helperDirectory, type: S_IFDIR) != nil,
              let candidates = try? FileManager.default.contentsOfDirectory(at: helperDirectory, includingPropertiesForKeys: nil)
        else { return [] }

        let declared = candidates.compactMap { url -> (String, URL, String)? in
            let name = url.lastPathComponent
            guard let requirement = owner.privilegedExecutables[name],
                  SigningIdentity.isIdentifier(name), name.first != ".", name.last != ".", !name.contains(".."),
                  let entry = trustedEntry(url, type: S_IFREG), entry.st_mode & mode_t(S_IXUSR) != 0
            else { return nil }
            return (name, url, requirement)
        }
        guard !declared.isEmpty, owner.verifies() else { return [] }

        var helpers: [String: URL] = [:]
        for (name, url, requirement) in declared {
            if verifiesHelper(at: url, named: name, team: owner.team, requirement: requirement) {
                helpers[name] = url
            }
        }
        guard !helpers.isEmpty else { return [] }

        let daemonPaths = daemons(for: helpers)
        return helpers.values.sorted { $0.path < $1.path } + daemonPaths.sorted { $0.path < $1.path }
    }

    private static func verifiesHelper(at url: URL, named name: String, team: String, requirement: String) -> Bool {
        guard let signer = SigningIdentity(at: url), signer.identifier == name, signer.team == team else { return false }
        return signer.verifies(declaredRequirement: requirement)
    }

    private static func daemons(for helpers: [String: URL]) -> [URL] {
        guard trustedEntry(daemonDirectory, type: S_IFDIR) != nil,
              let candidates = try? FileManager.default.contentsOfDirectory(at: daemonDirectory, includingPropertiesForKeys: nil)
        else { return [] }
        return candidates.filter { url in
            guard url.pathExtension == "plist", let plist = readDaemon(at: url) else { return false }
            return matchesDaemon(plist, helpers: helpers)
        }
    }

    private static func matchesDaemon(_ plist: [String: Any], helpers: [String: URL]) -> Bool {
        guard let label = plist["Label"] as? String, SigningIdentity.isIdentifier(label),
              let helper = helpers[label] else { return false }
        let helperPath = helper.path
        if let program = plist["Program"] {
            guard let path = program as? String, path.utf8.elementsEqual(helperPath.utf8) else { return false }
        }
        if let arguments = plist["ProgramArguments"] {
            guard let first = (arguments as? [String])?.first,
                  first.utf8.elementsEqual(helperPath.utf8) else { return false }
            return true
        }
        return plist["Program"] != nil
    }

    private static func readDaemon(at url: URL) -> [String: Any]? {
        guard let entry = trustedEntry(url, type: S_IFREG) else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, isTrusted(opened, type: S_IFREG),
              opened.st_dev == entry.st_dev, opened.st_ino == entry.st_ino,
              let data = try? file.readToEnd() else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func trustedEntry(_ url: URL, type: mode_t) -> stat? {
        var entry = stat()
        guard lstat(url.path, &entry) == 0, isTrusted(entry, type: type), !grantsWriteAccess(url) else { return nil }
        return entry
    }

    private static func isTrusted(_ entry: stat, type: mode_t) -> Bool {
        entry.st_uid == 0 && entry.st_mode & S_IFMT == type
            && entry.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    private static func grantsWriteAccess(_ url: URL) -> Bool {
        guard let acl = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) else { return errno != ENOENT && errno != ENOTSUP }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let writePermissions = [ACL_WRITE_DATA, ACL_APPEND_DATA, ACL_DELETE, ACL_DELETE_CHILD,
                                ACL_WRITE_ATTRIBUTES, ACL_WRITE_EXTATTRIBUTES, ACL_WRITE_SECURITY, ACL_CHANGE_OWNER]
        var entry: acl_entry_t?
        var index = Int32(ACL_FIRST_ENTRY.rawValue)
        while acl_get_entry(acl, index, &entry) == 0, let entry {
            index = Int32(ACL_NEXT_ENTRY.rawValue)
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(entry, &tag) == 0 else { return true }
            guard tag == ACL_EXTENDED_ALLOW else { continue }
            var permissions: acl_permset_t?
            guard acl_get_permset(entry, &permissions) == 0, let permissions else { return true }
            if writePermissions.contains(where: { acl_get_perm_np(permissions, $0) != 0 }) { return true }
        }
        return false
    }
}

private struct SigningIdentity {
    let identifier: String
    let team: String
    let privilegedExecutables: [String: String]
    private let url: URL
    private let identity: FileIdentity
    private let code: SecStaticCode

    static func isIdentifier(_ value: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return !value.isEmpty && value.rangeOfCharacter(from: allowed.inverted) == nil
    }

    init?(at url: URL) {
        var code: SecStaticCode?
        var result: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        let teamCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard let identity = FileIdentity(url),
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, flags, &result) == errSecSuccess,
              let info = result as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String, Self.isIdentifier(identifier),
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              team.count == 10, team.rangeOfCharacter(from: teamCharacters.inverted) == nil else { return nil }
        self.identifier = identifier
        self.team = team
        self.url = url
        self.identity = identity
        self.code = code
        let signedPlist = info[kSecCodeInfoPList as String] as? NSDictionary
        let declarations = signedPlist?["SMPrivilegedExecutables"] as? NSDictionary
        var exactRequirements: [String: String] = [:]
        for (key, value) in declarations ?? [:] {
            guard let name = key as? String, Self.isIdentifier(name), let requirement = value as? String else { continue }
            exactRequirements[name] = requirement
        }
        privilegedExecutables = exactRequirements
    }

    func verifies(declaredRequirement: String? = nil) -> Bool {
        let requirement = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard FileIdentity(url) == identity, satisfies(requirement) else { return false }
        if let declaredRequirement, !satisfies(declaredRequirement) { return false }
        return FileIdentity(url) == identity
    }

    private func satisfies(_ expression: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        // Who signed it is the question, so the executable's signature is enough: hashing every resource read
        // whole app bundles (Docker, Chrome: gigabytes) on each scan.
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSDoNotValidateResources)
                                   | (1 << 29)) // kSecCSNoNetworkAccess
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
