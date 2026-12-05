import Foundation
import Security

struct ApplicationInspection: Sendable {
    enum Verification: Sendable {
        case system, appStore, notarized, signed, adHoc, unsigned, invalid, unavailable

        var title: String {
            switch self {
            case .system: return "Apple 系统签名"
            case .appStore: return "App Store 签名"
            case .notarized: return "已公证"
            case .signed: return "签名有效，公证未确认"
            case .adHoc: return "临时签名"
            case .unsigned: return "未签名"
            case .invalid: return "签名验证失败"
            case .unavailable: return "无法验证"
            }
        }
    }

    let verification: Verification
    var developer: String? = nil
    var team: String? = nil
    var signingIdentifier: String? = nil
    var error: String? = nil

    static func declaredAppGroups(at url: URL) -> [String] {
        var code: SecStaticCode?
        var result: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, flags, &result) == errSecSuccess,
              let info = result as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    static func inspect(_ url: URL) -> Self {
        guard let identity = FileIdentity(url) else {
            return Self(verification: .unavailable, error: "无法读取应用位置。")
        }
        let unsigned = OSStatus(errSecCSUnsigned)
        // CSCommon.h declares these constants inside C enums that Swift does not import.
        let noNetworkAccess: UInt32 = 1 << 29
        let adHocFlag: UInt32 = 0x0002
        let options = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | noNetworkAccess)
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            return Self(verification: created == unsigned ? .unsigned : .unavailable, error: message(created))
        }
        var validationError: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, options, nil, &validationError)
        let details = validationError?.takeRetainedValue()
        let bundleValid = status == errSecSuccess
        var validationFailure: String?
        if !bundleValid {
            let verification: Verification
            switch status {
            case unsigned: verification = .unsigned
            case OSStatus(errSecCSNoMainExecutable), OSStatus(errSecCSBadBundleFormat):
                verification = .unavailable
            default: verification = .invalid
            }
            validationFailure = details.flatMap { CFErrorCopyDescription($0) as String? } ?? message(status)
            let executableFlags = SecCSFlags(rawValue: options.rawValue | UInt32(kSecCSDoNotValidateResources))
            guard verification == .invalid,
                  SecStaticCodeCheckValidity(code, executableFlags, nil) == errSecSuccess else {
                return Self(verification: verification, error: validationFailure)
            }
        }

        var result: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        let copied = SecCodeCopySigningInformation(code, flags, &result)
        let info = result as? [String: Any] ?? [:]
        guard copied == errSecSuccess else {
            return Self(verification: bundleValid ? .unavailable : .invalid,
                        error: validationFailure ?? message(copied))
        }

        let isAdHoc = ((info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0)
            & adHocFlag != 0
        let requirementFlags = SecCSFlags(rawValue: options.rawValue | UInt32(kSecCSBasicValidateOnly))
        let verification: Verification
        if !bundleValid {
            verification = .invalid
        } else if isAdHoc {
            verification = .adHoc
        } else if satisfies("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists", code, requirementFlags) {
            verification = .appStore
        } else if satisfies("anchor apple", code, requirementFlags) {
            verification = .system
        } else if satisfies("anchor apple generic and notarized", code, requirementFlags) {
            verification = .notarized
        } else {
            verification = .signed
        }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        let cert = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        let developer = cert.flatMap { SecCertificateCopySubjectSummary($0) as String? }
            .map { displayName($0, team: team) }
        guard FileIdentity(url) == identity else {
            return Self(verification: .unavailable, error: "应用在验证期间已更改。")
        }
        return Self(verification: verification, developer: developer, team: team,
                    signingIdentifier: info[kSecCodeInfoIdentifier as String] as? String, error: validationFailure)
    }

    static func matchesSigningRequirement(_ expression: String, at url: URL) -> Bool {
        guard let identity = FileIdentity(url) else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let options = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | (1 << 29))
        return satisfies(expression, code, options) && FileIdentity(url) == identity
    }

    private static func satisfies(_ expression: String, _ code: SecStaticCode, _ flags: SecCSFlags) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func displayName(_ certificate: String, team: String?) -> String {
        let prefixes = ["Developer ID Application: ", "Apple Development: ", "Apple Distribution: ",
                        "3rd Party Mac Developer Application: ", "Mac Developer: "]
        var name = certificate
        if let prefix = prefixes.first(where: { name.hasPrefix($0) }) {
            name = String(name.dropFirst(prefix.count))
        }
        if let team, name.hasSuffix(" (\(team))") {
            name = String(name.dropLast(team.count + 3))
        }
        return name
    }

    private static func message(_ status: OSStatus) -> String? {
        SecCopyErrorMessageString(status, nil) as String? ?? "Security \(status)"
    }
}
