import Foundation
import SwiftUI

struct DirectoryEntry: Identifiable, Sendable {
    let url: URL
    let isDirectory: Bool
    let isLink: Bool
    let isPackage: Bool
    let isRegularFile: Bool

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var canQuickLook: Bool { !isLink && (isRegularFile || isDirectory) }

    /// The most entries a listing shows. A large folder would otherwise be walked to its last descendant.
    static let listingLimit = 500

    /// Returns one entry more than `limit` when the folder holds more, so the caller can say so.
    static func readContents(of directory: URL, expectedIdentity: FileIdentity? = nil,
                             limit: Int = listingLimit) throws -> [Self] {
        guard let identity = FileIdentity(directory), identity.isDirectory,
              expectedIdentity == nil || expectedIdentity == identity,
              try directory.resourceValues(forKeys: [.isPackageKey]).isPackage != true else {
            throw CocoaError(.fileReadUnknown)
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey]
        var rootError: Error?
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                                              errorHandler: { url, error in
            guard url.path == directory.path else { return true }
            rootError = error
            return false
        }) else { throw CocoaError(.fileReadUnknown) }
        var contents: [Self] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            let entry = Self(url: url, isDirectory: values.isDirectory == true,
                             isLink: values.isSymbolicLink == true, isPackage: values.isPackage == true,
                             isRegularFile: values.isRegularFile == true)
            if entry.isPackage || entry.isLink { enumerator.skipDescendants() }
            contents.append(entry)
            if contents.count > limit { break }
        }
        if let rootError { throw rootError }
        guard FileIdentity(directory) == identity else { throw CocoaError(.fileReadUnknown) }
        return contents
    }
}

struct DirectoryDisclosure<Label: View>: View {
    let url: URL
    var expectedIdentity: FileIdentity? = nil
    var showsPaths = false
    @ViewBuilder let label: () -> Label
    @State private var expanded = false
    @State private var listing: Result<[DirectoryEntry], Error>?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                contents.task(id: expectedIdentity) {
                    listing = nil
                    let worker = Task.detached(priority: .userInitiated) { [url, expectedIdentity] in
                        try DirectoryEntry.readContents(of: url, expectedIdentity: expectedIdentity)
                    }
                    let result = await withTaskCancellationHandler {
                        await worker.result
                    } onCancel: {
                        worker.cancel()
                    }
                    if !Task.isCancelled { listing = result }
                }
            }
        } label: {
            label()
        }
    }

    @ViewBuilder private var contents: some View {
        switch listing {
        case .none:
            ProgressView().controlSize(.mini).accessibilityLabel("正在读取文件夹")
        case .failure:
            Text("无法读取此文件夹。").font(.caption).foregroundStyle(Theme.inkTertiary).padding(.top, 4)
        case .success(let entries):
            if entries.isEmpty {
                Text("空文件夹").font(.caption).foregroundStyle(Theme.inkTertiary).padding(.top, 4)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries.prefix(DirectoryEntry.listingLimit)) { entry in
                        DirectoryEntryRow(entry: entry, showsPath: showsPaths)
                    }
                    if entries.count > DirectoryEntry.listingLimit {
                        Text("仅显示前 \(DirectoryEntry.listingLimit) 项，其余项目可在访达中查看。")
                            .font(.caption).foregroundStyle(Theme.inkTertiary)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.inset))
                .padding(.top, 6)
            }
        }
    }
}

private struct DirectoryEntryRow: View {
    let entry: DirectoryEntry
    let showsPath: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isLink ? "link" : entry.isPackage ? "shippingbox" : entry.isDirectory ? "folder.fill" : "doc")
                .font(.system(size: 11)).foregroundStyle(entry.isDirectory && !entry.isPackage ? Theme.accentText : Theme.inkTertiary)
                .frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).font(.system(size: 12)).foregroundStyle(Theme.inkPrimary)
                if showsPath {
                    Text((entry.url.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .help(entry.url.path)
        .modifier(FileInspectionRow(url: entry.url, allowsPreview: entry.canQuickLook) { EmptyView() })
    }
}
