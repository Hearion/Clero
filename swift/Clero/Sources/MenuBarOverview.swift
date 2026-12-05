import SwiftUI

struct MenuBarOverview: View {
    @ObservedObject var store: AppStore
    @ObservedObject var maintenance: MaintenanceSession
    let openTab: (Tab) -> Void
    let openWindow: () -> Void
    let openSettings: () -> Void
    let reviewTrash: () -> Void
    let quit: () -> Void
    @State private var usage: SystemUsage?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(nsImage: cleroBrandIcon).resizable().interpolation(.high)
                    .frame(width: 26, height: 26).accessibilityHidden(true)
                Text("Mac 概览").font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button("启动程序") { openTab(.startup) }
                    Button("检查废纸篓中的应用", action: reviewTrash)
                        .disabled(!store.canReviewTrashOffers)
                    Divider()
                    Button("退出 Clero", action: quit)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("更多操作").help("更多操作")
                WorkspaceIconButton(title: "设置", symbol: "gearshape", action: openSettings)
            }

            applications

            VStack(spacing: 9) {
                metric("CPU 负载", symbol: "cpu", detail: usage?.cpu.map(percent) ?? "—",
                       fraction: usage?.cpu, caption: usage?.cpu == nil ? "等待 CPU 读数…" : "全系统 · 每秒更新")
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    metric("内存", symbol: "memorychip", capacity: usage?.memory, style: .memory)
                    HStack(spacing: 8) {
                        ramStatus
                        Spacer(minLength: 0)
                        Button("释放 RAM") { maintenance.run([.ram]) }
                            .disabled(maintenance.isRunning)
                            .help("让 macOS 回收可释放的内存缓存")
                    }
                    .padding(.leading, 26)
                }
                Divider()
                metric("磁盘", symbol: "internaldrive", capacity: usage?.storage?.capacity, name: usage?.storage?.name)
            }
            .padding(12)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardEdge).allowsHitTesting(false))

            HStack {
                Button("维护") { openTab(.maintenance) }
                Spacer()
                Button("打开 Clero", action: openWindow)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
            }
        }
        .padding(14)
        .frame(width: 340)
        .foregroundStyle(Theme.inkPrimary)
        .background(Theme.chrome)
        .tint(Theme.accent)
        .buttonStyle(WorkspaceButtonStyle())
        .task {
            let sampler = SystemUsageSampler()
            while !Task.isCancelled {
                let snapshot = await sampler.sample()
                guard !Task.isCancelled else { return }
                usage = snapshot
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    @ViewBuilder private var ramStatus: some View {
        if maintenance.current == .ram || maintenance.pending.contains(.ram) {
            Text("正在释放…").font(.system(size: 11)).foregroundStyle(Theme.accentText)
        } else if let result = maintenance.results[.ram] {
            switch result {
            case .completed:
                Text(result.message).font(.system(size: 11)).foregroundStyle(Theme.success)
            case .skipped, .failed:
                Text(result.message).font(.system(size: 11)).foregroundStyle(Theme.cautionText)
                    .lineLimit(2).help(result.message)
            }
        }
    }

    private var applications: some View {
        let inventory = store.menuBarApplicationUsage
        return Button { openTab(.applications) } label: {
            HStack(spacing: 10) {
                Image(systemName: Tab.applications.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 33, height: 33)
                    .foregroundStyle(Theme.accentText)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("应用程序占用").font(.system(size: 12, weight: .semibold))
                    Text(inventory.map { "\($0.count) 个应用 · 本体与副本" } ?? "正在建立应用清单…")
                        .font(.system(size: 11)).foregroundStyle(Theme.inkSecondary)
                }
                Spacer(minLength: 6)
                Text(inventory.map { storageBytes($0.bytes) } ?? "—")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary).accessibilityHidden(true)
            }
            .padding(10)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardEdge).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开应用程序清单")
    }

    private func metric(_ title: String, symbol: String, capacity: SystemCapacity?, name: String? = nil,
                        style: ByteCountFormatter.CountStyle = .decimal) -> some View {
        let detail = capacity.map { "\(storageBytes($0.used, style: style)) / \(storageBytes($0.total, style: style))" } ?? "—"
        let caption = capacity.map { capacity in
            [name, "可用 \(storageBytes(capacity.available, style: style))"].compactMap { $0 }.joined(separator: " · ")
        } ?? (usage == nil ? "正在读取…" : "暂时无法读取")
        return metric(title, symbol: symbol, detail: detail, fraction: capacity?.fraction, caption: caption)
    }

    private func metric(_ title: String, symbol: String, detail: String, fraction: Double?, caption: String?) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.inkSecondary)
                .frame(width: 17, height: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 8)
                    Text(detail).font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                }
                // Keep the meter tint independent of the popover window's key state.
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.inset)
                        if let fraction {
                            Capsule().fill(Theme.accent).frame(width: geometry.size.width * fraction)
                        }
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
                if let caption {
                    Text(caption).font(.system(size: 10.5)).foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func storageBytes(_ bytes: Int64, style: ByteCountFormatter.CountStyle = .decimal) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: style)
    }
}
