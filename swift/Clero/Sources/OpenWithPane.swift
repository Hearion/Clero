import AppKit
import SwiftUI

struct OpenWithPane: View {
    private enum Order: String, CaseIterable, Identifiable {
        case count = "支持应用程序的数量"
        case kind = "种类"
        case extensions = "扩展名"
        case application = "默认应用程序"

        var id: Self { self }
    }

    @EnvironmentObject private var store: AppStore
    @State private var order: Order = .count
    @State private var typeSelection: DefaultRecord.ID?
    @State private var applicationSelection: DefaultApplication.ID?
    /// A double-click asks before the system default changes: it is easy to hit while browsing the list.
    @State private var pendingDefault: (record: DefaultRecord, app: DefaultApplication)?

    private var records: [DefaultRecord] {
        let search = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.defaults.filter { record in
            search.isEmpty || record.name.localizedCaseInsensitiveContains(search)
                || record.extensions.contains { suffix in
                    suffix.localizedCaseInsensitiveContains(search.hasPrefix(".") ? String(search.dropFirst()) : search)
                }
                || record.apps.contains { $0.name.localizedCaseInsensitiveContains(search) }
        }.sorted { left, right in
            let comparison: ComparisonResult
            switch order {
            case .count:
                if left.apps.count != right.apps.count { return left.apps.count > right.apps.count }
                comparison = left.extensionLabel.localizedStandardCompare(right.extensionLabel)
            case .kind:
                comparison = left.name.localizedStandardCompare(right.name)
            case .extensions:
                comparison = left.extensionLabel.localizedStandardCompare(right.extensionLabel)
            case .application:
                comparison = (left.current?.name ?? "").localizedStandardCompare(right.current?.name ?? "")
            }
            return comparison == .orderedSame ? left.id < right.id : comparison == .orderedAscending
        }
    }

    var body: some View {
        let records = self.records
        let selected = records.first { $0.id == typeSelection }
        WorkspaceSplit {
            VStack(spacing: 0) {
                PaneBar(title: "文件类型", count: records.count.formatted()) {
                    Menu {
                        Picker("排序", selection: $order) {
                            ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                    .menuStyle(.borderlessButton).controlSize(.small)
                    .accessibilityLabel("文件类型排序").help(order.rawValue)
                }
                WorkspaceRule()
                InventoryScroll(selection: typeSelection) {
                    List(selection: Binding(
                        get: { typeSelection },
                        set: { id in
                            typeSelection = id
                            applicationSelection = records.first { $0.id == id }?.current?.url
                        }
                    )) {
                        ForEach(records) { record in
                            typeRow(record)
                                .tag(record.id)
                                .inventoryRow(selected: typeSelection == record.id)
                        }
                    }.listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
                }
                if records.isEmpty {
                    Text(store.scanning ? "正在读取文件类型…" : "未找到匹配的文件类型")
                        .foregroundStyle(Theme.inkTertiary).padding(12)
                }
            }
        } inspector: {
            VStack(spacing: 0) {
                PaneBar(title: "默认应用程序") {}
                WorkspaceRule()
                if let record = selected {
                    applicationList(record)
                        .id(record.id).selectionReveal(record.id)
                } else {
                    EmptyState(symbol: "doc.badge.gearshape", title: "选择一种文件类型",
                               message: "可以打开它的应用程序会显示在这里。")
                }
            }
        }
        .onAppear { updateSelection(records) }
        .onChange(of: records.map(\.id)) { _ in updateSelection(records) }
        .onChange(of: selected?.current?.id) { applicationSelection = $0 }
        .confirmationDialog(pendingDefault.map { "用“\($0.app.name)”打开\($0.record.extensionLabel)文件？" } ?? "",
                            isPresented: Binding(get: { pendingDefault != nil },
                                                 set: { if !$0 { pendingDefault = nil } })) {
            Button("设为默认值") {
                if let pending = pendingDefault { store.changeDefaultApplication(for: pending.record.id, to: pending.app.url) }
                pendingDefault = nil
            }
            Button("取消", role: .cancel) { pendingDefault = nil }
        } message: {
            if let pending = pendingDefault {
                Text("当前默认：\(pending.record.current?.name ?? "未设置")。之后可以随时改回来。")
            }
        }
        .alert("无法更改默认应用程序", isPresented: Binding(
            get: { store.defaultApplicationError != nil },
            set: { if !$0 { store.defaultApplicationError = nil } }
        )) {
            Button("好", role: .cancel) { }
        } message: {
            Text(store.defaultApplicationError ?? "")
        }
    }

    private func updateSelection(_ records: [DefaultRecord]) {
        if !records.contains(where: { $0.id == typeSelection }) {
            typeSelection = records.first?.id
            applicationSelection = records.first?.current?.id
        }
    }

    private func typeRow(_ record: DefaultRecord) -> some View {
        HStack(spacing: 10) {
            InspectorGlyph(symbol: typeSymbol(record), size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.extensionLabel).lineLimit(1).help(record.extensionLabel)
                Text(record.name).font(Theme.meta).foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(record.current?.name ?? "未设置").lineLimit(1)
                Text("\(record.apps.count) 个应用").font(Theme.meta).foregroundStyle(Theme.inkTertiary)
            }
        }
        .padding(.vertical, 5)
        .contextMenu {
            Button("在访达中查找此类型的文件") { showFiles(record) }
        }
    }

    private func applicationList(_ record: DefaultRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            InspectorHeading(title: record.name, subtitle: record.extensionLabel) {
                InspectorGlyph(symbol: typeSymbol(record), size: 48)
            }
            .padding(.horizontal, Theme.inspectorPadding).padding(.vertical, 18)
            WorkspaceRule()
            List(selection: $applicationSelection) {
                ForEach(record.apps) { app in
                    HStack(spacing: 10) {
                        Image(nsImage: WorkspaceIcons.thumbnail(app.url, side: 28))
                            .frame(width: 28, height: 28).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                            Text(app.url.deletingLastPathComponent().path)
                                .font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if app.id == record.current?.id {
                            Text("当前默认").font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                        }
                    }
                    .tag(app.id)
                    .inventoryRow(selected: applicationSelection == app.id)
                    .padding(.vertical, 5)
                    .contextMenu {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([app.url]) }
                        if let installed = store.applications.first(where: { record in
                            record.installations.contains { $0.path.path == app.url.path }
                        }) {
                            if installed.path.path == app.url.path {
                                Button("显示简介") { store.infoApp = installed }
                            }
                            Button("在应用程序列表中显示") {
                                store.search = ""
                                store.appsFilter = .all
                                store.focusedAppID = installed.id
                                store.tab = .applications
                            }
                        }
                    }
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        if record.current?.url != app.url { pendingDefault = (record, app) }
                    })
                }
            }.listStyle(.inset).scrollContentBackground(.hidden)
            WorkspaceFooter {
                if store.defaultApplicationChanging {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("设为默认值") {
                    if let url = applicationSelection {
                        store.changeDefaultApplication(for: record.id, to: url)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(store.scanning || store.defaultApplicationChanging
                          || applicationSelection == record.current?.url
                          || !record.apps.contains { $0.id == applicationSelection })
            }
        }
    }

    private func typeSymbol(_ record: DefaultRecord) -> String {
        switch record.extensions.first?.lowercased() {
        case "jpg", "jpeg", "png", "gif", "tif", "tiff", "heic", "avif", "webp", "svg": return "photo"
        case "aac", "aiff", "aif", "flac", "m4a", "mp3", "wav": return "waveform"
        case "avi", "m4v", "mov", "mp4", "mpeg", "webm": return "film"
        case "bmp", "ico", "icns": return "photo.on.rectangle"
        case "pdf", "rtf", "txt", "md", "doc", "docx": return "doc.text"
        case "css", "htm", "html", "js", "json", "xml": return "chevron.left.forwardslash.chevron.right"
        case "gz", "rar", "tar", "zip", "7z": return "archivebox"
        default: return "doc"
        }
    }

    private func showFiles(_ record: DefaultRecord) {
        let query = NSPredicate(format: "kMDItemContentType == %@", record.type.identifier)
        NSWorkspace.shared.showSearchResults(forQueryString: query.predicateFormat)
    }
}
