import Foundation

struct BundleInfoLocalization {
    private static let preferredLanguages = [
        "zh-Hans", "zh_Hans", "zh-Hans-CN", "zh_Hans_CN", "zh_CN", "zh-CN", "zh", "Base",
    ]

    private let tables: [[String: Any]]

    init(app: URL) {
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        let catalog = Self.dictionary(at: resources.appendingPathComponent("InfoPlist.loctable"))
        tables = Self.preferredLanguages.flatMap { language in
            let strings = resources.appendingPathComponent("\(language).lproj/InfoPlist.strings")
            return [Self.dictionary(at: strings), catalog?[language] as? [String: Any]].compactMap { $0 }
        }
    }

    func string(for keys: [String]) -> String? {
        for table in tables {
            for key in keys {
                if let value = table[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    private static func dictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }
}
