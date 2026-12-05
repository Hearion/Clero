import AppKit
import UniformTypeIdentifiers

struct DefaultApplication: Identifiable, Hashable {
    var id: URL { url }
    let associationID: String
    let url: URL
    let name: String
    private let target: RemovalTarget

    init?(url: URL, localizedInfo: BundleInfoLocalization? = nil) {
        let path = url.resolvingSymlinksInPath()
        guard path.pathExtension.lowercased() == "app", let target = RemovalTarget(path), target.identity.isDirectory,
              let identifier = Self.bundleIdentifier(at: path) else { return nil }
        self.url = path
        self.target = target
        associationID = identifier
        let displayName = FileManager.default.displayName(atPath: self.url.path)
        name = (localizedInfo ?? BundleInfoLocalization(app: path)).string(for: ["CFBundleDisplayName", "CFBundleName"])
            ?? (displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName)
    }

    func currentLocation() -> URL? {
        guard target.isCurrent, Self.bundleIdentifier(at: url) == associationID, target.isCurrent else { return nil }
        return url
    }

    private static func bundleIdentifier(at url: URL) -> String? {
        let path = url.appendingPathComponent("Contents/Info.plist")
        guard let identity = FileIdentity(path), !identity.isDirectory,
              let identifier = NSDictionary(contentsOf: path)?["CFBundleIdentifier"] as? String,
              !identifier.isEmpty, FileIdentity(path) == identity else { return nil }
        return identifier.lowercased()
    }
}

struct DefaultApplicationClaim: Hashable {
    let app: DefaultApplication
    let name: String?
    let extensions: [String]
}

struct DefaultRecord: Identifiable, Hashable {
    var id: String { type.identifier }
    var extensionLabel: String { extensions.joined(separator: ", ") }
    var apps: [DefaultApplication] {
        guard let current else { return candidates }
        return [current] + candidates.filter { $0.associationID != current.associationID }
    }
    var name: String { currentClaim?.name ?? fallbackName }
    var extensions: [String] {
        if let tags = currentClaim?.extensions { return tags.isEmpty ? registeredExtensions : tags }
        return fallbackExtensions
    }
    let type: UTType
    let candidates: [DefaultApplication]
    let claims: [DefaultApplicationClaim]
    let fallbackName: String
    let fallbackExtensions: [String]
    let registeredExtensions: [String]
    var current: DefaultApplication?

    private var currentClaim: DefaultApplicationClaim? {
        guard let current else { return nil }
        return claims.first { $0.app.url.path == current.url.path }
            ?? claims.first { $0.app.associationID == current.associationID }
    }
}

enum DefaultApplicationInventory {
    private struct Group {
        let extensions: [String]
        var firstClaim: DefaultApplicationClaim?
        var claims: [String: DefaultApplicationClaim] = [:]
    }

    static func scan(apps: [AppRecord]) -> [DefaultRecord] {
        let additional = ["com.apple.finder", "com.apple.Safari"].compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
        let installed = apps.flatMap(\.installations).filter { FileIdentity($0.path) == $0.identity }
        return scan(applications: installed.map(\.path) + additional)
    }

    static func scan(applications: [URL]) -> [DefaultRecord] {
        var types: [UTType: Group] = [:]
        var seen = Set<String>()
        var readTypes: [UTTagClass: [String: UTType]] = [:]
        var fileTypes: [UTType: [String: UTType]] = [:]
        let osType = UTTagClass(rawValue: "com.apple.ostype")
        func filenameType(_ alias: String, conformingTo supertype: UTType) -> UTType? {
            if let known = fileTypes[supertype]?[alias] { return known }
            guard let type = UTType(filenameExtension: alias, conformingTo: supertype) else { return nil }
            fileTypes[supertype, default: [:]][alias] = type
            return type
        }
        for url in applications {
            let appURL = url.resolvingSymlinksInPath()
            guard seen.insert(appURL.path).inserted,
                  let bundle = Bundle(url: appURL),
                  let documents = bundle.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] else { continue }
            let localizedInfo = BundleInfoLocalization(app: appURL)
            guard let app = DefaultApplication(url: appURL, localizedInfo: localizedInfo) else { continue }
            let declarationNames = ["UTExportedTypeDeclarations", "UTImportedTypeDeclarations"].reduce(into: [String: String]()) { names, key in
                for declaration in bundle.infoDictionary?[key] as? [[String: Any]] ?? [] {
                    if let id = declaration["UTTypeIdentifier"] as? String,
                       let name = declaration["UTTypeDescription"] as? String, !name.isEmpty, names[id] == nil {
                        names[id] = name
                    }
                }
            }
            for document in documents {
                if let role = document["CFBundleTypeRole"] as? String,
                   !["editor", "viewer", "shell"].contains(role.lowercased()) { continue }
                if (document["LSHandlerRank"] as? String)?.lowercased() == "none" { continue }
                let aliases = extensions(document["CFBundleTypeExtensions"])
                var supported = (document["LSItemContentTypes"] as? [String] ?? []).compactMap { UTType($0) }
                let legacyTags: [(UTTagClass, [String])] = [
                    (.mimeType, document["CFBundleTypeMIMETypes"] as? [String] ?? []),
                    (osType, document["CFBundleTypeOSTypes"] as? [String] ?? []),
                ]
                for (tagClass, values) in legacyTags where supported.isEmpty {
                    supported = values.compactMap { tag in
                        guard !tag.isEmpty, tag != "????" else { return nil }
                        if let known = readTypes[tagClass]?[tag] { return known }
                        guard let type = UTType(tag: tag, tagClass: tagClass, conformingTo: nil) else { return nil }
                        readTypes[tagClass, default: [:]][tag] = type
                        return type
                    }
                    // A legacy OSType can narrow a type whose filename extensions identify the broader type.
                    // File-based choices belong to that broader type when every alias resolves to it.
                    if tagClass == osType, supported.count == 1, let legacyType = supported.first,
                       (legacyType.tags[.filenameExtension] ?? []).isEmpty,
                       let suffix = aliases.first, let extensionType = filenameType(suffix, conformingTo: .data),
                       extensionType.isDeclared, extensionType != legacyType, legacyType.conforms(to: extensionType),
                       aliases.allSatisfy({ filenameType($0, conformingTo: .data) == extensionType }) {
                        supported = [extensionType]
                    }
                }

                var filenameAliases: [UTType: [String]] = [:]
                if supported.isEmpty {
                    let allowsPackage = (document["LSTypeIsPackage"] as? Bool) == true
                    for alias in aliases where alias != "????" {
                        var resolved = filenameType(alias, conformingTo: .data)
                        // Older declarations can mark ordinary files as packages as well.
                        if allowsPackage, resolved?.isDeclared != true,
                           let package = filenameType(alias, conformingTo: .package), package.isDeclared || resolved == nil {
                            resolved = package
                        }
                        guard let type = resolved else { continue }
                        if filenameAliases[type] == nil { supported.append(type) }
                        filenameAliases[type, default: []].append(alias)
                    }
                }

                for type in supported {
                    guard !type.conforms(to: .application) else { continue }
                    let declaredAliases = filenameAliases[type] ?? aliases
                    let standardExtensions = extensions(type.tags[.filenameExtension])
                    let tags = standardExtensions.isEmpty ? declaredAliases : standardExtensions
                    guard !tags.isEmpty else { continue }
                    let names = [declarationNames[type.identifier], document["CFBundleTypeName"] as? String]
                        .compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    let name = localizedInfo.string(for: names) ?? names.first
                    var group = types[type, default: Group(extensions: tags)]
                    let claim = DefaultApplicationClaim(app: app, name: name, extensions: declaredAliases)
                    if group.firstClaim == nil { group.firstClaim = claim }
                    if filenameAliases[type] != nil, let previous = group.claims[app.url.path] {
                        let updated = DefaultApplicationClaim(app: app, name: previous.name ?? claim.name,
                                                              extensions: extensions(previous.extensions + declaredAliases))
                        group.claims[app.url.path] = updated
                        if group.firstClaim?.app == app { group.firstClaim = updated }
                    } else if group.claims[app.url.path] == nil || (group.claims[app.url.path]?.name == nil && claim.name != nil) {
                        group.claims[app.url.path] = claim
                    }
                    types[type] = group
                }
            }
        }

        return types.compactMap { type, group in
            let current = currentApplication(for: type)
            var represented = Set<String>()
            let choices = registeredApplications(for: type).compactMap { group.claims[$0.path] }
            let candidates = choices.map(\.app).filter { represented.insert($0.associationID).inserted }.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
            }
            guard current != nil || !candidates.isEmpty else { return nil }
            let description = type.localizedDescription ?? choices.compactMap(\.name).sorted().first
                ?? group.extensions[0].uppercased()
            let preferredTags = group.firstClaim?.extensions ?? []
            return DefaultRecord(type: type, candidates: candidates,
                                 claims: group.claims.values.sorted { $0.app.url.path < $1.app.url.path },
                                 fallbackName: description,
                                 fallbackExtensions: preferredTags.isEmpty ? group.extensions : preferredTags,
                                 registeredExtensions: group.extensions, current: current)
        }
    }

    static func currentApplication(for type: UTType) -> DefaultApplication? {
        NSWorkspace.shared.urlForApplication(toOpen: type).flatMap { DefaultApplication(url: $0) }
    }

    static func registeredApplications(for type: UTType) -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: type).map { $0.resolvingSymlinksInPath() }
    }

    private static func extensions(_ value: Any?) -> [String] {
        let values = value as? [String] ?? (value as? String).map { [$0] } ?? []
        var seen = Set<String>()
        return values.compactMap { entry in
            let name = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != "*", !name.contains("/"),
                  seen.insert(name).inserted else { return nil }
            return name
        }
    }
}
