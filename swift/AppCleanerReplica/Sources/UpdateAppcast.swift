import Foundation

struct UpdateVersion: Comparable {
    private let components: [String]
    private let suffix: String

    init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") { value.removeFirst() }
        if let metadata = value.firstIndex(of: "+") { value = String(value[..<metadata]) }
        let core = value.prefix { character in
            character == "." || character.asciiValue.map { (48...57).contains($0) } == true
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !core.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var normalized = parts.map { String($0.drop(while: { $0 == "0" })) }
        while normalized.last == "" { normalized.removeLast() }
        components = normalized
        suffix = value.dropFirst(core.count).trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
    }

    static func < (left: Self, right: Self) -> Bool {
        for index in 0..<max(left.components.count, right.components.count) {
            let a = index < left.components.count ? left.components[index] : ""
            let b = index < right.components.count ? right.components[index] : ""
            if a.count != b.count { return a.count < b.count }
            if a != b { return a < b }
        }
        if left.suffix.isEmpty != right.suffix.isEmpty { return !left.suffix.isEmpty }
        let phases = ["dev", "alpha", "a", "beta", "b", "pre", "preview", "rc"]
        func order(_ suffix: String) -> Int? {
            phases.firstIndex(of: String(suffix.prefix { $0.isLetter }))
        }
        if let a = order(left.suffix), let b = order(right.suffix), a != b { return a < b }
        return left.suffix.compare(right.suffix, options: .numeric, locale: Locale(identifier: "en_US_POSIX")) == .orderedAscending
    }
}

struct UpdateHost {
    let system: OperatingSystemVersion
    let appleSilicon: Bool

    var version: UpdateVersion {
        // OperatingSystemVersion is made up of three integral components.
        UpdateVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")!
    }
}

struct UpdateRelease: Hashable {
    let version: String
    var build: String? = nil
    var published: Date? = nil
}

enum UpdateFinding: Hashable {
    case available(UpdateRelease)
    case current
    case application(String)
    case failed(String)

    var release: UpdateRelease? {
        if case let .available(release) = self { return release }
        return nil
    }
}

struct UpdateFailure: LocalizedError {
    let errorDescription: String?
    let requiresInventoryRefresh: Bool

    init(_ title: String, requiresInventoryRefresh: Bool = false) {
        errorDescription = title
        self.requiresInventoryRefresh = requiresInventoryRefresh
    }
}

final class UpdateAppcast: NSObject, XMLParserDelegate {
    private static let namespaces = [
        "http://www.andymatuschak.org/xml-namespaces/sparkle",
        "https://www.andymatuschak.org/xml-namespaces/sparkle",
    ]

    private enum InformationalCondition {
        case all
        case version(String)
        case belowVersion(UpdateVersion)
    }

    private struct Item {
        var fields: [String: String] = [:]
        var enclosures: [[String: String]] = []
        var date: Date?
        var informationalConditions: [InformationalCondition]?

        func isInformational(for build: String, version: UpdateVersion) -> Bool {
            guard let informationalConditions else { return false }
            return informationalConditions.isEmpty || informationalConditions.contains { condition in
                switch condition {
                case .all: return true
                case let .version(target): return build == target
                case let .belowVersion(limit): return version < limit
                }
            }
        }
    }

    private struct Element {
        let name: String
        let namespace: String
        var text = ""
        var hasChildElements = false
    }

    private var stack: [Element] = []
    private var prefixes: [String: [String]] = [:]
    private var identifier: String?
    private var channelSeen = false
    private var item: Item?
    private var available: [Item] = []

    static func finding(in data: Data, bundleID: String, requiresIdentifier: Bool,
                        installedBuild: String, host: UpdateHost) throws -> UpdateFinding {
        guard let installed = UpdateVersion(installedBuild) else {
            return .application("此应用的构建版本由其自带更新器比较。")
        }
        let reader = UpdateAppcast()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), reader.channelSeen else { throw UpdateFailure("更新订阅不是有效的 RSS 文件。") }
        if let identifier = reader.identifier, identifier != bundleID {
            throw UpdateFailure("更新订阅的应用标识符与安装包不符。")
        }
        if requiresIdentifier && reader.identifier == nil {
            throw UpdateFailure("更新订阅缺少此应用要求的标识符。")
        }

        var best: (version: UpdateVersion, release: UpdateRelease)?
        var bestWithinAutoupdate: (version: UpdateVersion, release: UpdateRelease)?
        let installedBuild = installedBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        for item in reader.available {
            guard !item.isInformational(for: installedBuild, version: installed),
                  item.fields["channel", default: ""].isEmpty,
                  allowed(host.version, minimum: item.fields["minimumSystemVersion"], maximum: item.fields["maximumSystemVersion"]),
                  allowed(installed, minimum: item.fields["minimumUpdateVersion"], maximum: nil) else { continue }
            let hardware = item.fields["hardwareRequirements", default: ""]
            guard hardware.isEmpty || (hardware == "arm64" && host.appleSilicon) else { continue }
            let meetsAutoupdateVersion = allowed(installed, minimum: item.fields["minimumAutoupdateVersion"], maximum: nil)
            for enclosure in item.enclosures {
                let os = enclosure["os", default: ""].lowercased()
                guard enclosure["deltaFrom"] == nil, ["", "macos", "osx"].contains(os),
                      let build = enclosure["version"] ?? item.fields["version"],
                      let version = UpdateVersion(build) else { continue }
                let name = enclosure["shortVersionString"] ?? item.fields["shortVersionString"] ?? build
                let release = UpdateRelease(version: name, build: build, published: item.date)
                if best.map({ $0.version < version }) ?? true {
                    best = (version, release)
                }
                if meetsAutoupdateVersion, version > installed, bestWithinAutoupdate.map({ $0.version < version }) ?? true {
                    bestWithinAutoupdate = (version, release)
                }
            }
        }
        // Sparkle prefers a newer release within the autoupdate threshold, then considers major upgrades.
        if let bestWithinAutoupdate { return .available(bestWithinAutoupdate.release) }
        guard let best else { return .application("更新订阅未列出适用于这台 Mac 的正式版本。") }
        return best.version > installed ? .available(best.release) : .current
    }

    private static func allowed(_ version: UpdateVersion, minimum: String?, maximum: String?) -> Bool {
        if let minimum {
            guard let limit = UpdateVersion(minimum), version >= limit else { return false }
        }
        if let maximum {
            guard let limit = UpdateVersion(maximum), version <= limit else { return false }
        }
        return true
    }

    private static func isPackageReference(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              let reference = URLComponents(string: value.replacingOccurrences(of: " ", with: "%20")),
              reference.user == nil, reference.password == nil, reference.url != nil else { return false }
        if let scheme = reference.scheme?.lowercased() {
            return (scheme == "https" || scheme == "http") && reference.host?.isEmpty == false
        }
        if let host = reference.host { return !host.isEmpty }
        // The caller has an HTTPS feed. Check relative references without resolving or opening them.
        return !reference.path.isEmpty || reference.percentEncodedQuery?.isEmpty == false
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        if prefixes[prefix]?.isEmpty == false { prefixes[prefix]?.removeLast() }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        let namespace = namespaceURI ?? ""
        if stack.count == 5 { stack[4].hasChildElements = true }
        stack.append(Element(name: name, namespace: namespace))
        if stack.count == 2, namespace.isEmpty, stack[0].name == "rss",
           stack[0].namespace.isEmpty, name == "channel" {
            channelSeen = true
        }
        guard stack.count >= 3, stack[0].name == "rss", stack[0].namespace.isEmpty,
              stack[1].name == "channel", stack[1].namespace.isEmpty else { return }
        if stack.count == 3, namespace.isEmpty, name == "item" {
            item = Item()
        }
        if stack.count == 4, Self.namespaces.contains(namespace), name == "informationalUpdate" {
            // A repeated rule makes the item's eligibility ambiguous.
            let hasRule = item?.informationalConditions != nil
            item?.informationalConditions = hasRule ? [.all] : []
        }
        if stack.count == 4, namespace.isEmpty, name == "enclosure", item != nil,
           Self.isPackageReference(attributes["url"]) {
            var values: [String: String] = [:]
            for (key, value) in attributes {
                let names = key.split(separator: ":", maxSplits: 1)
                guard names.count == 2, let namespace = prefixes[String(names[0])]?.last,
                      Self.namespaces.contains(namespace) else { continue }
                values[String(names[1])] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            item?.enclosures.append(values)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
        guard (3...5).contains(stack.count), let element = stack.last,
              Self.namespaces.contains(element.namespace) || element.name == "pubDate" else { return }
        stack[stack.count - 1].text += text
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let value = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: value) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let element = stack.popLast() else { return }
        let value = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if stack.count == 4, item != nil, Self.namespaces.contains(element.namespace),
           let parent = stack.last, parent.name == "informationalUpdate", Self.namespaces.contains(parent.namespace) {
            switch name {
            case "version":
                item?.informationalConditions?.append(value.isEmpty || element.hasChildElements ? .all : .version(value))
            case "belowVersion":
                if !element.hasChildElements, let limit = UpdateVersion(value) {
                    item?.informationalConditions?.append(.belowVersion(limit))
                } else {
                    item?.informationalConditions?.append(.all)
                }
            default: break
            }
        } else if stack.count == 3, item != nil {
            if Self.namespaces.contains(element.namespace) {
                if !value.isEmpty { item?.fields[name] = value }
            } else if name == "pubDate", element.namespace.isEmpty {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
                item?.date = formatter.date(from: value)
            }
        } else if stack.count == 2, stack.last?.name == "channel", stack.last?.namespace.isEmpty == true {
            if Self.namespaces.contains(element.namespace), name == "bundleIdentifier", !value.isEmpty {
                if let identifier, identifier != value { parser.abortParsing() }
                identifier = value
            } else if let item, name == "item", element.namespace.isEmpty {
                available.append(item)
                self.item = nil
            }
        }
    }
}
