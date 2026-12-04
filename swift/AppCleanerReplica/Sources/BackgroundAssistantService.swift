import Foundation
import ServiceManagement

enum BackgroundAssistantService {
    private static let bundleIdentifier = "local.appcleaner.replica.trashassistant"
    private static let infoKey = "OrganizerTrashAssistant"

    static var isHelperProcess: Bool {
        Bundle.main.bundleIdentifier == bundleIdentifier &&
            Bundle.main.object(forInfoDictionaryKey: infoKey) as? Bool == true
    }

    static var status: SMAppService.Status? {
        loginItem?.status
    }

    static func matchesApplicationURL(_ observed: URL?, expected: URL) -> Bool {
        guard let observed, observed.isFileURL else { return false }
        return observed.standardizedFileURL.resolvingSymlinksInPath().path ==
            expected.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func setEnabled(_ enabled: Bool) throws {
        guard let loginItem else { throw ServiceError.unavailable }
        switch (enabled, loginItem.status) {
        case (true, .notRegistered), (true, .notFound):
            try loginItem.register()
        case (false, .enabled), (false, .requiresApproval):
            try loginItem.unregister()
        default:
            break
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static var bundleURL: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent(
            "Contents/Library/LoginItems/AppCleanerTrashAssistant.app", isDirectory: true
        )
        // SwiftPM's standalone executable has no embedded LoginItems bundle.
        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleIdentifier,
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return url
    }

    private static var loginItem: SMAppService? {
        guard bundleURL != nil else { return nil }
        return SMAppService.loginItem(identifier: bundleIdentifier)
    }

    private enum ServiceError: Error {
        case unavailable
    }
}
