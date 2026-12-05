import SwiftUI

/// The popover under the menu bar icon: a one-glance reading of the Mac, with the one fix it offers inline.
struct MenuBarOverview: View {
    @ObservedObject var store: AppStore
    @ObservedObject var maintenance: MaintenanceSession
    let openTab: (Tab) -> Void
    let openWindow: () -> Void
    let openSettings: () -> Void
    let reviewTrash: () -> Void
    let quit: () -> Void
    @ObservedObject private var monitor = SystemUsageMonitor.shared

    private var usage: SystemUsage? { monitor.usage }
    private var cpuHistory: [Double] { monitor.cpuHistory }
    private static let historyLength = SystemUsageMonitor.historyLength
    private let cpuTint = Color(red: 0.16, green: 0.55, blue: 0.93)
    private let memoryTint = Color(red: 0.36, green: 0.42, blue: 0.95)
    private let diskTint = Color(red: 0.10, green: 0.62, blue: 0.58)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            cpuCard
            HStack(spacing: 10) {
                memoryCard
                diskCard
            }
            .fixedSize(horizontal: false, vertical: true)
            applications
            footer
        }
        .padding(14)
        .frame(width: 344)
        .foregroundStyle(Theme.inkPrimary)
        .background(Theme.chrome)
        .tint(Theme.accent)
        .buttonStyle(WorkspaceButtonStyle())
        .onAppear {
            monitor.start()
            monitor.isVisible = true
        }
        .onDisappear { monitor.isVisible = false }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: cleroBrandIcon).resizable().interpolation(.high)
                .frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Clero").font(.system(size: 14, weight: .semibold))
                Text("Mac 概览").font(.system(size: 11))
                    .foregroundStyle(Theme.inkTertiary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer()
            WorkspaceIconButton(title: "设置", symbol: "gearshape", action: openSettings)
            Menu {
                Button("检查废纸篓中的应用", action: reviewTrash)
                    .disabled(!store.canReviewTrashOffers)
                Divider()
                Button("退出 Clero", action: quit)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .frame(width: 31, height: 30)
            .accessibilityLabel("更多操作").help("更多操作")
        }
    }

    // MARK: Cards

    /// CPU is the reading that changes by the second, so it gets the trace; the rest are capacities.
    private var cpuCard: some View {
        card {
            HStack(alignment: .firstTextBaseline) {
                label("CPU 负载", symbol: "cpu", tint: cpuTint)
                Spacer()
                Text(usage?.cpu.map(percent) ?? "—")
                    .font(.system(size: 22, weight: .semibold).monospacedDigit()).tracking(-0.4)
                    .animation(.easeOut(duration: 0.25), value: usage?.cpu)
            }
            Sparkline(values: cpuHistory, capacity: Self.historyLength, tint: cpuTint)
                .frame(height: 38)
                .overlay {
                    if cpuHistory.count < 2 {
                        Text("正在读取…").font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                    }
                }
            Text("最近 \(Self.historyLength) 秒 · 全部核心")
                .font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU 负载 \(usage?.cpu.map(percent) ?? "读取中")")
    }

    private var memoryCard: some View {
        let memory = usage?.memory
        return card {
            label("内存", symbol: "memorychip", tint: memoryTint)
            capacityFigure(memory)
            UsageBar(fraction: memory?.fraction, tint: memoryTint, height: 5)
            Text(memory.map { "可用 " + bytes($0.available, style: .memory) } ?? "—")
                .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.inkTertiary)
            Spacer(minLength: 0)
            ramAction
        }
    }

    private var diskCard: some View {
        let storage = usage?.storage
        return card {
            label("磁盘", symbol: "internaldrive", tint: diskTint)
            capacityFigure(storage?.capacity)
            UsageBar(fraction: storage?.capacity.fraction, tint: diskTint, height: 5)
            Text(storage.map { "可用 " + bytes($0.capacity.available) } ?? "—")
                .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.inkTertiary)
            Spacer(minLength: 0)
            Text(storage?.name ?? " ").font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
                .lineLimit(1).frame(minHeight: 24, alignment: .bottomLeading)
        }
    }

    @ViewBuilder private var ramAction: some View {
        if maintenance.current == .ram || maintenance.pending.contains(.ram) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("正在释放…").font(.system(size: 11)).foregroundStyle(Theme.accentText)
            }
            .frame(minHeight: 24)
        } else if let result = maintenance.results[.ram], !maintenance.isRunning {
            Button { maintenance.run([.ram]) } label: {
                Label(shortResult(result), systemImage: resultSymbol(result))
            }
            .buttonStyle(ChipButtonStyle())
            .foregroundStyle(resultTint(result))
            .help(result.message + " 点按再次释放。")
        } else {
            Button("释放 RAM") { maintenance.run([.ram]) }
                .buttonStyle(ChipButtonStyle())
                .disabled(maintenance.isRunning)
                .help(maintenance.isRunning ? "维护任务正在运行" : "让 macOS 回收可释放的内存缓存")
        }
    }

    private var applications: some View {
        let inventory = store.menuBarApplicationUsage
        return Button { openTab(.applications) } label: {
            HStack(spacing: 10) {
                TintTile(symbol: Tab.applications.symbol, tint: Tab.applications.tint, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("应用程序").font(.system(size: 12.5, weight: .semibold))
                    Text(inventory.map { "\($0.count) 个应用，含副本" } ?? "正在建立应用清单…")
                        .font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                }
                Spacer(minLength: 6)
                Text(inventory.map { bytes($0.bytes) } ?? "—")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit()).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardEdge).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverLiftStyle())
        .help("打开应用程序清单")
    }

    /// Three equal columns on the cards' own grid and corner radius: two shortcuts, then the main action.
    private var footer: some View {
        HStack(spacing: 8) {
            shortcut(.maintenance)
            shortcut(.startup)
            Button(action: openWindow) {
                footerLabel {
                    Text("打开 Clero").font(.system(size: 12, weight: .semibold))
                    Image(systemName: "arrow.up.forward").font(.system(size: 9.5, weight: .bold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Theme.onAccent)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(HoverLiftStyle())
            .keyboardShortcut(.defaultAction)
            .help("打开 Clero 主窗口")
        }
    }

    private func shortcut(_ tab: Tab) -> some View {
        Button { openTab(tab) } label: {
            footerLabel {
                TintTile(symbol: tab.symbol, tint: tab.tint, size: 18)
                Text(tab.rawValue).font(.system(size: 12, weight: .medium))
            }
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardEdge).allowsHitTesting(false))
        }
        .buttonStyle(HoverLiftStyle())
        .help("打开\(tab.rawValue)")
    }

    private func footerLabel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .lineLimit(1)
            .frame(maxWidth: .infinity).frame(height: 34)
            .contentShape(Rectangle())
    }

    // MARK: Building blocks

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) { content() }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardEdge).allowsHitTesting(false))
    }

    private func label(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            TintTile(symbol: symbol, tint: tint, size: 18)
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.inkSecondary)
        }
    }

    private func capacityFigure(_ capacity: SystemCapacity?) -> some View {
        Text(capacity.map { percent($0.fraction) } ?? "—")
            .font(.system(size: 22, weight: .semibold).monospacedDigit()).tracking(-0.4)
            .animation(.easeOut(duration: 0.25), value: capacity?.fraction)
    }

    private func shortResult(_ result: MaintenanceSession.Result) -> String {
        switch result {
        case .completed: return "已释放"
        case .skipped: return "已跳过"
        case .failed: return "未完成"
        }
    }

    private func resultSymbol(_ result: MaintenanceSession.Result) -> String {
        switch result {
        case .completed: return "checkmark"
        case .skipped: return "minus"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private func resultTint(_ result: MaintenanceSession.Result) -> Color {
        switch result {
        case .completed: return Theme.success
        case .skipped: return Theme.inkSecondary
        case .failed: return Theme.cautionText
        }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func bytes(_ value: Int64, style: ByteCountFormatter.CountStyle = .decimal) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: style)
    }
}

/// A filled trace of recent values between 0 and 1, newest on the right.
private struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    let tint: Color

    var body: some View {
        Canvas { context, size in
            // Faint guides at 50 and 100 percent give the trace a scale without labels.
            for level in [0.5, 1.0] {
                let y = size.height * (1 - level) + 0.5
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                               with: .color(Theme.hairline), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            guard values.count >= 2 else { return }
            let step = size.width / CGFloat(max(1, capacity - 1))
            let start = size.width - step * CGFloat(values.count - 1)
            let points = values.enumerated().map { index, value in
                CGPoint(x: start + step * CGFloat(index), y: size.height * (1 - CGFloat(min(1, max(0, value)))))
            }
            var line = Path()
            line.move(to: points[0])
            for point in points.dropFirst() { line.addLine(to: point) }
            var area = line
            area.addLine(to: CGPoint(x: points.last!.x, y: size.height))
            area.addLine(to: CGPoint(x: points[0].x, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            if let last = points.last {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)), with: .color(tint))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Plain buttons in the popover brighten slightly under the pointer and dip when pressed.
private struct HoverLiftStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverLift(configuration: configuration)
    }

    private struct HoverLift: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .brightness(hovering ? 0.02 : 0)
                .shadow(color: Theme.cardShadow.opacity(hovering ? 1 : 0), radius: 6, y: 2)
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .animation(.easeOut(duration: 0.15), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}
