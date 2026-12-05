import Foundation

enum SharedApplicationData {
    /// An inventory observation of machine-wide data, which can serve multiple users.
    struct Match: Equatable {
        let path: URL
        let kind: String
    }

    static func scan(in application: URL, bundleIdentifier: String,
                     usersShared: URL = URL(fileURLWithPath: "/Users/Shared", isDirectory: true),
                     systemCaches: URL = URL(fileURLWithPath: "/Library/Caches", isDirectory: true)) -> [Match] {
        let identifier = bundleIdentifier.lowercased()
        let signingID: String
        let team: String
        let folders: [(URL, String, String)]
        switch identifier {
        case "com.netease.uuremote":
            signingID = identifier
            team = "PU9BNSBJW7"
            folders = [(usersShared, "UURemote", "共享"), (systemCaches, "UURemote", "缓存")]
        case "com.macpaw.zh.cleanmymac4":
            signingID = "com.macpaw.zh.CleanMyMac4"
            team = "S8EX82NJP6"
            folders = ["CleanMyMac-X", "CleanMyMac X", "CleanMyMac-X Menu", "CleanMyMac X 菜单"]
                .map { (usersShared, $0, "共享") }
        default: return []
        }
        let requirement = "anchor apple generic and identifier \"\(signingID)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard ApplicationInspection.matchesSigningRequirement(requirement, at: application) else { return [] }

        return folders.compactMap { root, name, kind in
            let path = root.appendingPathComponent(name, isDirectory: true)
            guard FileIdentity(path)?.isDirectory == true else { return nil }
            return Match(path: path, kind: kind)
        }
    }
}
