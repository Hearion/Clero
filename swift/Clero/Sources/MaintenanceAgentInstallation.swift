import AppKit
import Darwin
import Foundation
import Security

struct MaintenanceAgentInstallation {
    struct Cancelled: Error {}

    private static let name = MaintenanceAgentService.name
    private static let launchDaemonDirectory = "/Library/LaunchDaemons"
    private static let helperDirectory = "/Library/PrivilegedHelperTools"
    private static let installedHelper = "\(helperDirectory)/\(name)"
    private static let config = "\(launchDaemonDirectory)/\(name).plist"

    let agentRequirement: String
    private let appRequirement: String
    private let userID: uid_t

    init(userID: uid_t) throws {
        guard userID != 0, Bundle.main.bundleIdentifier == "local.clero" else {
            throw CommandFailure("请从 Clero.app 打开维护功能。")
        }
        self.userID = userID
        #if CLERO_PACKAGED_AGENT
        var selfCode: SecCode?
        var selfStaticCode: SecStaticCode?
        var signingInfo: CFDictionary?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode,
              SecCodeCheckValidity(selfCode, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(selfCode, [], &selfStaticCode) == errSecSuccess, let selfStaticCode,
              SecCodeCopySigningInformation(selfStaticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo) == errSecSuccess,
              let info = signingInfo as? [String: Any],
              let digest = info[kSecCodeInfoUnique as String] as? Data, digest.count == 20 else {
            throw CommandFailure("无法验证 Clero 的代码签名。")
        }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
           team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) {
            let identity = """
            anchor apple generic and certificate leaf[subject.OU] = "\(team)" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
            """
            let requirement = "identifier \"local.clero\" and \(identity)"
            var parsed: SecRequirement?
            if SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
               let parsed, SecCodeCheckValidity(selfCode, [], parsed) == errSecSuccess {
                self.appRequirement = requirement
                self.agentRequirement = "identifier \"\(Self.name)\" and \(identity)"
                return
            }
        }
        // An identifier on an ad-hoc signature is not an identity. Pin the running app's code directory.
        let requirement = Self.pinnedRequirement("local.clero", hashes: [digest.map { String(format: "%02x", $0) }.joined()])
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
              let parsed, SecCodeCheckValidity(selfCode, [], parsed) == errSecSuccess else {
            throw CommandFailure("无法绑定当前运行的 Clero 构建。")
        }
        self.appRequirement = requirement
        self.agentRequirement = Self.pinnedRequirement(Self.name, hashes: MaintenanceAgentBuildSeal.cdhashes)
        #else
        throw CommandFailure("此调试构建没有打包维护代理。请从 Clero.app 运行。")
        #endif
    }

    private static func pinnedRequirement(_ identifier: String, hashes: [String]) -> String {
        let alternatives = hashes.map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
        return "identifier \"\(identifier)\" and (\(alternatives))"
    }

    /// Whether the daemon or its files are on this Mac, whichever Clero build put them there.
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: config) || FileManager.default.fileExists(atPath: installedHelper)
    }

    /// Where the root helper lives once installed; macOS lists it under this path in privacy settings.
    static let helperURL = URL(fileURLWithPath: installedHelper)

    /// Whether the helper this build ships is installed and ready, so privileged work needs no further
    /// password. Nil in builds that carry no helper.
    static func isReady(userID: uid_t) -> Bool? {
        #if CLERO_PACKAGED_AGENT
        guard let installation = try? MaintenanceAgentInstallation(userID: userID) else { return false }
        return installation.hasCurrentConfiguration && installation.installedHelperMatchesBuild
        #else
        return nil
        #endif
    }

    /// Stops the daemon and removes everything the installer wrote. Needs an administrator, like installing.
    static func uninstall() async throws {
        let script = """
        launchctl bootout system/\(name) >/dev/null 2>&1 || :
        rm -f \(config) \(installedHelper) \(helperDirectory)/.\(name).lock
        """
        let literal = script.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let result = try await ProcessCommand.run(URL(fileURLWithPath: "/usr/bin/osascript"),
                                                  arguments: ["-e", "do shell script \"\(literal)\" with administrator privileges"])
        guard result.status == 0 else {
            if result.error.hasSuffix("(-128)") { throw Cancelled() }
            throw CommandFailure("无法移除 Clero 维护代理。\(result.error)")
        }
    }

    private var arguments: [String] {
        [Self.installedHelper, String(userID), appRequirement]
    }

    /// When macOS disabled an otherwise current daemon, don't undo that choice by reinstalling it.
    var hasCurrentConfiguration: Bool {
        guard let manifest = FileManager.default.contents(atPath: Self.config),
              let plist = try? PropertyListSerialization.propertyList(from: manifest, format: nil) as? [String: Any],
              plist["ProgramArguments"] as? [String] == arguments else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: Self.installedHelper) as CFURL, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(agentRequirement as CFString, [], &requirement) == errSecSuccess,
              let code, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }

    /// Whether the root helper on disk is byte for byte the one sealed into this build.
    var installedHelperMatchesBuild: Bool {
        #if CLERO_PACKAGED_AGENT
        return (try? SoftwareUpdater.sha256(of: URL(fileURLWithPath: Self.installedHelper))) == MaintenanceAgentBuildSeal.sha256
        #else
        return false
        #endif
    }

    func install() async throws {
        #if CLERO_PACKAGED_AGENT
        let manifest: [String: Any] = [
            "Label": Self.name,
            "ProgramArguments": arguments,
            "MachServices": [Self.name: true],
            "AssociatedBundleIdentifiers": ["local.clero"]
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/\(Self.name)")
        // Keep the privileged copy outside user folders governed by Desktop and Documents privacy grants.
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("clero-agent-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(Self.name)
        try files.copyItem(at: helper, to: copy)
        // A bare executable shows up in the privacy lists with a blank document icon. A custom icon lives in
        // extended attributes, outside the signed bytes, and the installer's copy carries it along.
        if let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:)) {
            NSWorkspace.shared.setIcon(icon, forFile: copy.path)
        }
        let script = Self.installationScript(helper: copy, manifest: plist.base64EncodedString(),
                                             expectedHash: MaintenanceAgentBuildSeal.sha256)
        let literal = script.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let result = try await ProcessCommand.run(URL(fileURLWithPath: "/usr/bin/osascript"),
                                                  arguments: ["-e", "do shell script \"\(literal)\" with administrator privileges"])
        guard result.status == 0 else {
            if result.error.hasSuffix("(-128)") { throw Cancelled() }
            throw CommandFailure("无法安装 Clero 维护代理。\(result.error)")
        }
        #endif
    }

    private static func installationScript(helper: URL, manifest: String, expectedHash: String) -> String {
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        // Only launch files staged and verified inside a root-owned directory. An unsuccessful upgrade
        // restores the previous executable and manifest before attempting to restart the old daemon.
        let body = """
        set -eu
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
        umask 077
        stage=$(mktemp -d \(helperDirectory)/.clero-maintenance.XXXXXX)
        installed=\(quote(installedHelper))
        config=\(quote(config))
        service=\(quote("system/" + name))
        replacing=0
        was_loaded=0
        cleanup() {
            if [ "$replacing" -eq 1 ]; then
                launchctl bootout "$service" >/dev/null 2>&1 || :
                if [ -e "$stage/previous-agent" ]; then mv -f "$stage/previous-agent" "$installed"; else rm -f "$installed"; fi
                if [ -e "$stage/previous-plist" ]; then mv -f "$stage/previous-plist" "$config"; else rm -f "$config"; fi
                if [ "$was_loaded" -eq 1 ]; then launchctl bootstrap system "$config" >/dev/null 2>&1 || :; fi
            fi
            rm -rf "$stage"
        }
        trap cleanup EXIT
        source=\(quote(helper.path))
        [ -f "$source" ] && [ ! -L "$source" ]
        cp -P "$source" "$stage/agent"
        [ -f "$stage/agent" ] && [ ! -L "$stage/agent" ]
        hash=$(shasum -a 256 "$stage/agent")
        [ "${hash%% *}" = \(quote(expectedHash)) ]
        printf '%s' \(quote(manifest)) | base64 -D > "$stage/daemon.plist"
        plutil -lint "$stage/daemon.plist" >/dev/null
        chown root:wheel "$stage/agent" "$stage/daemon.plist"
        chmod 0755 "$stage/agent"
        chmod 0644 "$stage/daemon.plist"
        [ ! -e "$installed" ] || cp -p "$installed" "$stage/previous-agent"
        [ ! -e "$config" ] || cp -p "$config" "$stage/previous-plist"
        if launchctl print "$service" >/dev/null 2>&1; then
            launchctl bootout "$service"
            was_loaded=1
        fi
        replacing=1
        mv -f "$stage/agent" "$installed"
        mv -f "$stage/daemon.plist" "$config"
        launchctl bootstrap system "$config"
        replacing=0
        """
        return """
        set -eu
        umask 077
        for parent in /Library \(helperDirectory) \(launchDaemonDirectory); do
            [ -d "$parent" ] && [ ! -L "$parent" ] && [ "$(/usr/bin/stat -f '%u:%Lp' "$parent")" = 0:755 ] || exit 1
        done
        exec /usr/bin/lockf -k -t 10 \(helperDirectory)/.\(name).lock /bin/sh -c \(quote(body))
        """
    }
}
