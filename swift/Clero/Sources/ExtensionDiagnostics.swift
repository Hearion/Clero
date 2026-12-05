import Foundation

/// Diagnostic entry used by the extension regression harness.
///
/// `--extension-report=<path>` writes the state behind the Extensions pane
/// after the first scan and quits. `--extension-clear-newest` also presses
/// the category-level clear action before writing, so the report can show
/// the badges before and after that action. Neither flag changes a normal
/// launch.
enum ExtensionDiagnostics {
    static var reportURL: URL? {
        guard let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--extension-report=") }) else { return nil }
        let path = String(argument.dropFirst("--extension-report=".count))
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    static var clearsNewest: Bool {
        CommandLine.arguments.contains("--extension-clear-newest")
    }

    @MainActor
    static func writeReport(store: AppStore, to url: URL) {
        let visible = store.visibleExtensions
        let newestBeforeClear = visible.filter { store.newestExtensionIDs.contains($0.id) }
        let sortBeforeClear = store.extensionSort.rawValue
        let sectionsBeforeClear: [[String: Any]] = store.extensionSections.map { section in
            ["title": section.title ?? "", "items": section.items.map(\.name)]
        }
        if clearsNewest {
            store.markExtensionsSeen(store.visibleExtensions)
        }
        let items: [[String: Any]] = visible.map { item in
            var entry: [String: Any] = [
                "id": item.id,
                "name": item.name,
                "displayName": item.displayName,
                "kind": item.kind.rawValue,
                "group": item.trackingGroup,
                "newest": store.newestExtensionIDs.contains(item.id),
            ]
            if let browser = item.browser {
                entry["browser"] = browser.product.rawValue
                entry["profile"] = browser.context
            }
            return entry
        }
        let sections: [[String: Any]] = store.extensionSections.map { section in
            ["title": section.title ?? "", "items": section.items.map(\.name)]
        }
        let newest = visible.filter { store.newestExtensionIDs.contains($0.id) }
        let report: [String: Any] = [
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "sort": store.extensionSort.rawValue,
            "hasNewestExtensions": store.hasNewestExtensions,
            "clearNewestRequested": clearsNewest,
            "sortBeforeClear": sortBeforeClear,
            "sectionsBeforeClear": sectionsBeforeClear,
            "newestBeforeClearIDs": newestBeforeClear.map(\.id).sorted(),
            "newestBeforeClearNames": newestBeforeClear.map(\.displayName).sorted(),
            "newestBeforeClearByCategory": Dictionary(grouping: newestBeforeClear, by: { $0.kind.rawValue })
                .mapValues(\.count),
            "newestIDs": Array(store.newestExtensionIDs).sorted(),
            "newestByCategory": Dictionary(grouping: newest, by: { $0.kind.rawValue })
                .mapValues(\.count),
            "items": items,
            "sections": sections,
        ]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: report,
                                                  options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("扩展报告写入失败：%@", error.localizedDescription)
        }
    }
}
