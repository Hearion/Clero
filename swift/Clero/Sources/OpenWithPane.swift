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

    private var selected: DefaultRecord? { records.first { $0.id == typeSelection } }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("\(records.count) 种文件类型").foregroundStyle(.secondary)
                    Spacer()
                    Picker("排序", selection: $order) {
                        ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                }
                .font(.caption)
                .padding(.horizontal, 14)
                .controlSize(.small).frame(height: 36)
                Divider()
                List(selection: Binding(
                    get: { typeSelection },
                    set: { id in
                        typeSelection = id
                        applicationSelection = selected?.current?.url
                    }
                )) {
                    ForEach(records) { record in
                        typeRow(record)
                            .tag(record.id)
                            .pillRow(selected: typeSelection == record.id)
                    }
                }.listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
                if records.isEmpty {
                    Text(store.scanning ? "正在读取文件类型…" : "未找到匹配的文件类型")
                        .foregroundStyle(.secondary).padding(12)
                }
            }.frame(minWidth: 300)
            Group {
                if let record = selected {
                    applicationList(record)
                        .id(record.id)
                } else {
                    EmptyState(symbol: "doc.badge.gearshape", title: "选择一种文件类型",
                               message: "可以打开它的应用程序会显示在这里。")
                }
            }.frame(minWidth: 300)
        }
        .onChange(of: selected?.current?.id) { applicationSelection = $0 }
        .alert("无法更改默认应用程序", isPresented: Binding(
            get: { store.defaultApplicationError != nil },
            set: { if !$0 { store.defaultApplicationError = nil } }
        )) {
            Button("好", role: .cancel) { }
        } message: {
            Text(store.defaultApplicationError ?? "")
        }
    }

    private func typeRow(_ record: DefaultRecord) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: record.type))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.extensionLabel).lineLimit(1).help(record.extensionLabel)
                Text(record.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(record.current?.name ?? "未设置").lineLimit(1)
                Text("\(record.apps.count) 个应用").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .contextMenu {
            Button("在访达中查找此类型的文件") { showFiles(record) }
        }
    }

    private func applicationList(_ record: DefaultRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(record.name).font(.title3.weight(.semibold))
                Text(record.extensionLabel).foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            List(selection: $applicationSelection) {
                ForEach(record.apps) { app in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                            .resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                            Text(app.url.deletingLastPathComponent().path)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if app.id == record.current?.id {
                            Text("当前默认").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(app.id)
                    .pillRow(selected: applicationSelection == app.id)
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
                        store.changeDefaultApplication(for: record.id, to: app.url)
                    })
                }
            }.listStyle(.inset).scrollContentBackground(.hidden).background(Theme.surface)
            Divider()
            HStack {
                if store.defaultApplicationChanging {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("设为默认值") {
                    if let url = applicationSelection {
                        store.changeDefaultApplication(for: record.id, to: url)
                    }
                }
                .disabled(store.scanning || store.defaultApplicationChanging
                          || applicationSelection == record.current?.url
                          || !record.apps.contains { $0.id == applicationSelection })
            }.padding(12)
        }
    }

    private func showFiles(_ record: DefaultRecord) {
        let query = NSPredicate(format: "kMDItemContentType == %@", record.type.identifier)
        NSWorkspace.shared.showSearchResults(forQueryString: query.predicateFormat)
    }
}
