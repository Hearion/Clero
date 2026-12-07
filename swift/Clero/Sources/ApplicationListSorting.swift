import Foundation

enum ApplicationSortMetric: Hashable, Sendable {
    case permissions, verification

    var loadingTitle: String {
        switch self {
        case .permissions: return "正在读取权限…"
        case .verification: return "正在验证应用…"
        }
    }

    func section(for value: Int?) -> String {
        switch self {
        case .permissions:
            guard let value else { return "权限未知" }
            return value == 0 ? "无权限" : "有权限"
        case .verification:
            guard let value else { return "待验证" }
            switch ApplicationVerificationRank(rawValue: value) {
            case .verified: return "已验证"
            case .signed: return "已签名"
            case .unverified, nil: return "未验证"
            }
        }
    }
}

enum ApplicationVerificationRank: Int {
    case verified
    case signed
    case unverified
}

struct ApplicationSortResults: Sendable {
    var ranks: [String: Int] = [:]
    var permissionNotice: String?

    static func readPermissions(_ apps: [AppRecord]) -> Self {
        var result = Self()
        var readAnyPermissionStore = false
        var missedPermissionStore = false
        let subjects = apps.map { AppPermissionSubject(bundleID: $0.bundleID, bundles: $0.installations.map(\.path)) }
        let snapshots = ApplicationPermissions.readAll(subjects, isCancelled: { Task.isCancelled })
        for (app, snapshot) in zip(apps, snapshots) {
            if snapshot.readStores > 0 {
                result.ranks[app.id] = snapshot.rows.count
                readAnyPermissionStore = true
            }
            missedPermissionStore = missedPermissionStore || snapshot.readStores < snapshot.storeCount
        }
        if missedPermissionStore {
            result.permissionNotice = readAnyPermissionStore ? "部分权限记录无法读取。" : "无法读取应用的权限记录。"
        }
        return result
    }

    static func verificationRank(at url: URL) -> Int {
        let inspection = ApplicationInspection.inspect(url)
        switch inspection.verification {
        case .system, .appStore, .notarized: return ApplicationVerificationRank.verified.rawValue
        case .signed: return ApplicationVerificationRank.signed.rawValue
        case .invalid where inspection.developer != nil:
            // Inspection recovers the signer only when the executable signature is valid.
            return ApplicationVerificationRank.signed.rawValue
        case .adHoc, .unsigned, .invalid, .unavailable: return ApplicationVerificationRank.unverified.rawValue
        }
    }
}

enum ApplicationGrouping: String, CaseIterable, Identifiable {
    case unused = "未使用"
    case selected = "所选"

    var id: Self { self }
}

struct ApplicationSortSection: Identifiable {
    let title: String
    var apps: [AppRecord]

    var id: String { title }

    static func partition(_ apps: [AppRecord], first: String, second: String,
                          by matches: (AppRecord) -> Bool) -> [Self] {
        var firstSection = Self(title: first, apps: [])
        var secondSection = Self(title: second, apps: [])
        for app in apps {
            if matches(app) { firstSection.apps.append(app) }
            else { secondSection.apps.append(app) }
        }
        return [firstSection, secondSection].filter { !$0.apps.isEmpty }
    }

    static func consecutive(_ apps: [AppRecord], title: (AppRecord) -> String) -> [Self] {
        var sections: [Self] = []
        for app in apps {
            let heading = title(app)
            if let last = sections.indices.last, sections[last].title == heading {
                sections[last].apps.append(app)
            } else {
                sections.append(Self(title: heading, apps: [app]))
            }
        }
        return sections
    }
}
