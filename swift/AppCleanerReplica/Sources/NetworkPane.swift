import AppKit
import SwiftUI

struct NetworkPane: View {
    private enum Order: String, CaseIterable, Identifiable {
        case traffic = "流量"
        case name = "名称"
        case activity = "最近活动"

        var id: Self { self }
    }

    @EnvironmentObject private var store: AppStore
    @ObservedObject var monitor: NetworkMonitor
    @State private var order: Order = .traffic
    @State private var activeOnly = false
    @State private var selection: NetworkRow.ID?

    private var visibleRows: [NetworkRow] {
        let query = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return monitor.rows.filter { row in
            (!activeOnly || row.bytes.total > 0) &&
                (query.isEmpty || row.app.name.localizedCaseInsensitiveContains(query)
                    || row.app.bundleIdentifier?.localizedCaseInsensitiveContains(query) == true
                    || row.paths.contains { $0.localizedCaseInsensitiveContains(query) })
        }.sorted { left, right in
            if order == .traffic, left.bytes.total != right.bytes.total {
                return left.bytes.total > right.bytes.total
            }
            if order == .activity, left.lastActivity != right.lastActivity {
                return (left.lastActivity ?? .distantPast) > (right.lastActivity ?? .distantPast)
            }
            let nameOrder = left.app.name.localizedStandardCompare(right.app.name)
            return nameOrder == .orderedSame ? left.id < right.id : nameOrder == .orderedAscending
        }
    }

    private var selected: NetworkRow? { visibleRows.first { $0.id == selection } }

    private var totals: NetworkBytes {
        monitor.rows.reduce(into: NetworkBytes()) { $0 += $1.bytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let error = monitor.error ?? monitor.archiveError {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                Divider()
            }
            HSplitView {
                applicationList
                    .frame(minWidth: 325)
                detail
                    .frame(minWidth: 285, idealWidth: 300, maxWidth: 430)
            }
            Divider()
            summary
        }
        .onAppear { monitor.prepare() }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            monitor.refreshPausedHistory()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("周期", selection: $monitor.period) {
                ForEach(NetworkPeriod.allCases) { Text($0.rawValue).tag($0) }
            }.fixedSize()
            Menu("显示") {
                Picker("排序", selection: $order) {
                    ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("仅显示有流量的项目", isOn: $activeOnly)
            }
            Spacer()
            if monitor.awaitingSample { ProgressView().controlSize(.small) }
            Button(monitor.recording ? "暂停监测" : "开始监测") {
                if monitor.recording { monitor.pause() }
                else { monitor.start() }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var applicationList: some View {
        List(selection: $selection) {
            ForEach(visibleRows) { row in
                HStack(spacing: 10) {
                    if let path = row.iconPath {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 28, height: 28)
                    } else {
                        Image(systemName: row.paths.isEmpty ? "gearshape.2" : "app")
                            .foregroundStyle(.secondary).frame(width: 28, height: 28)
                    }
                    Text(row.app.name).lineLimit(1)
                    Spacer()
                    if row.bytes.total > 0 {
                        Text(amount(row.bytes.total)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 5)
                .tag(row.id)
                .contextMenu {
                    if !row.paths.isEmpty {
                        Button("从流量监测中排除") {
                            store.preferences.addExclusions(monitor.installedLocations(for: row), in: .network)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if visibleRows.isEmpty {
                Text(emptyMessage).foregroundStyle(.secondary).padding()
            }
        }
    }

    private var emptyMessage: String {
        if monitor.awaitingSample { return "正在等待流量采样…" }
        if !store.search.isEmpty || activeOnly { return "没有符合条件的项目" }
        return monitor.recording ? "暂无可显示的流量" : "开始监测以查看应用流量"
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let row = selected {
                Text(row.app.name).font(.title3.weight(.semibold))
                LabeledContent("接收", value: amount(row.bytes.received))
                LabeledContent("发送", value: amount(row.bytes.sent))
                if let date = row.lastActivity {
                    LabeledContent("最近活动", value: date.formatted(
                        Date.FormatStyle(date: .abbreviated, time: .standard).locale(Locale(identifier: "zh-Hans"))
                    ))
                }
                if !row.paths.isEmpty {
                    Divider()
                    if row.paths.count == 1, let path = row.paths.first {
                        Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(row.paths, id: \.self) { path in
                                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 110)
                    }
                    let installed = monitor.installedLocations(for: row)
                    if !installed.isEmpty {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(installed) }
                    }
                } else {
                    Text("此处汇总可归类的 macOS 后台服务流量。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("选择一个项目查看流量详情").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var summary: some View {
        HStack(spacing: 15) {
            Label("接收 \(amount(totals.received))", systemImage: "arrow.down").monospacedDigit()
            Label("发送 \(amount(totals.sent))", systemImage: "arrow.up").monospacedDigit()
            Spacer()
            if monitor.recording && !monitor.awaitingSample, let lastSample = monitor.lastSample {
                Text("最近采样 \(lastSample.formatted(.dateTime.hour().minute().second().locale(Locale(identifier: "zh-Hans"))))")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .frame(height: 38)
    }

    private func amount(_ bytes: Int64) -> String {
        humanSize(bytes) + (monitor.period == .live ? "/秒" : "")
    }
}
