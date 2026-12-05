import AppKit
import SwiftUI

/// Shared surfaces, spacing and small building blocks, so every pane reads as one window.
enum Theme {
    /// Glacier teal: the one brand colour, shared by the icon, selection and primary controls.
    static let accent = Color(nsColor: dynamic(light: 0x0A7A84, dark: 0x2AC4C2))
    static let accentText = Color(nsColor: dynamic(light: 0x096E77, dark: 0x3CD4D0))
    static let accentSoft = Color(nsColor: dynamic(light: 0xE3F3F4, dark: 0x1A363B))
    static let accentSoftText = Color(nsColor: dynamic(light: 0x065C64, dark: 0x5DE5E1))
    static let onAccent = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x072125))
    /// Red is kept for actions that really remove something.
    static let destructive = Color(nsColor: dynamic(light: 0xCC2D30, dark: 0xC83236))
    static let destructiveText = Color(nsColor: dynamic(light: 0xC8282B, dark: 0xFF7577))
    static let destructiveSoft = Color(nsColor: dynamic(light: 0xFCECEC, dark: 0x381D20))
    static let caution = Color(nsColor: dynamic(light: 0xB45309, dark: 0xF5BA58))
    static let cautionText = Color(nsColor: dynamic(light: 0x8A4304, dark: 0xF5BA58))
    static let cautionSoft = Color(nsColor: dynamic(light: 0xFEF4E6, dark: 0x2F261A))
    static let success = Color(nsColor: dynamic(light: 0x166E3E, dark: 0x4ADE80))

    static let inkPrimary = Color(nsColor: dynamic(light: 0x14191F, dark: 0xF2F5F9))
    static let inkSecondary = Color(nsColor: dynamic(light: 0x4E5968, dark: 0xA6B1C0))
    /// Bundle identifiers, paths and dates: readable where the system tertiary colour is not.
    static let inkTertiary = Color(nsColor: dynamic(light: 0x5E6A78, dark: 0x8E9BAA))

    /// The inspector half of the window, behind cards.
    static let canvas = Color(nsColor: dynamic(light: 0xF5F7FA, dark: 0x16191E))
    /// Lists and other large reading areas.
    static let surface = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x1D2127))
    /// Raised groups on the canvas.
    static let card = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x232830))
    static let toolbar = Color(nsColor: dynamic(light: 0xF8FAFC, dark: 0x1A1E24))
    /// Search fields, group headers and skeleton bars.
    static let inset = Color(nsColor: dynamic(light: 0xEEF2F6, dark: 0x171A20))
    static let hairline = Color(nsColor: dynamic(light: 0x14191F, dark: 0xFFFFFF, alpha: 0.09))
    static let controlBorder = Color(nsColor: dynamic(light: 0x14191F, dark: 0xFFFFFF, alpha: 0.18))

    /// What an app's space is made of, in the order the bar draws it.
    enum Storage: CaseIterable {
        case bundle, copies, support, caches, other

        var title: String {
            switch self {
            case .bundle: return "应用程序本体"
            case .copies: return "应用程序副本"
            case .support: return "应用程序支持"
            case .caches: return "缓存与日志"
            case .other: return "其他"
            }
        }

        var color: Color {
            switch self {
            case .bundle: return Theme.accent
            case .copies: return Color(nsColor: Theme.dynamic(light: 0x3B82F6, dark: 0x60A5FA))
            case .support: return Color(nsColor: Theme.dynamic(light: 0x6366F1, dark: 0x818CF8))
            case .caches: return Color(nsColor: Theme.dynamic(light: 0xD97706, dark: 0xFBBF24))
            case .other: return Color(nsColor: Theme.dynamic(light: 0x64748B, dark: 0x94A3B8))
            }
        }

        static func of(kind: String) -> Storage {
            if kind == "应用程序副本" { return .copies }
            if kind.contains("支持") || kind.contains("容器") { return .support }
            if kind.contains("缓存") || kind.contains("日志") { return .caches }
            return .other
        }
    }

    static let radius: CGFloat = 10
    static let gutter: CGFloat = 16

    fileprivate static func dynamic(light: Int, dark: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
        }
    }
}

extension View {
    /// A raised group with a hairline edge.
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.card)
                .shadow(color: .black.opacity(0.05), radius: 1, y: 1))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// A titled card.
struct SectionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) { content }.card()
        }
    }
}

/// A label with its value at the trailing edge.
struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 13))
        .accessibilityElement(children: .combine)
    }
}

/// A figure with a caption, for the summary strip of a detail view.
struct StatTile: View {
    let value: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        .card(padding: 12)
        .accessibilityElement(children: .combine)
    }
}

/// A slim strip under the toolbar, with its actions at the trailing edge.
struct NoticeBanner<Actions: View>: View {
    let symbol: String
    let text: String
    var tint: Color = Theme.accent
    @ViewBuilder var actions: Actions

    var body: some View {
        let caution = tint == Theme.caution
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(caution ? Theme.caution : Theme.accentText).accessibilityHidden(true)
            Text(text).font(.system(size: 12)).foregroundStyle(caution ? Theme.cautionText : Theme.accentSoftText)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            actions.controlSize(.small)
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 5).frame(minHeight: 34)
        .background(caution ? Theme.cautionSoft : Theme.accentSoft)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 0.5) }
    }
}

/// What a pane shows when it has nothing to list.
struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    var message: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundStyle(Theme.inkTertiary.opacity(0.7))
                .accessibilityHidden(true)
            Text(title).font(.headline)
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            actions
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyState where Actions == EmptyView {
    init(symbol: String, title: String, message: String? = nil) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

/// The strip above a list: what it shows on the left, its controls on the right.
struct PaneBar<Trailing: View>: View {
    let title: String
    var count: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let count {
                Text(count).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Theme.accentSoftText)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accentSoft))
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 14).frame(height: 38)
    }
}

/// A search field with a leading glyph and a clear button.
struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("搜索", text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("清除搜索").help("清除搜索")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.inset))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// The translucent backing macOS gives a source list.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// One destination in a sidebar.
struct SidebarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    var badge: Int = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 20)
                    .foregroundStyle(selected ? Theme.accentSoftText : Theme.inkSecondary)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accentSoftText : Theme.inkPrimary)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text(badge.formatted()).font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(selected ? Theme.accentSoftText : Theme.inkSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Theme.accentSoft : Color.primary.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A setting with an explanation and a switch at the trailing edge.
struct SettingToggle: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// The one checkbox every list uses, so a group and its files never look like different controls.
struct CheckBox: View {
    let state: AppRemovalCheck
    let label: String
    var enabled = true
    let action: () -> Void

    init(state: AppRemovalCheck, label: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.state = state; self.label = label; self.enabled = enabled; self.action = action
    }

    init(isOn: Binding<Bool>, label: String, enabled: Bool = true) {
        self.init(state: isOn.wrappedValue ? .all : .none, label: label, enabled: enabled) {
            isOn.wrappedValue.toggle()
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(state == .none ? Theme.card : Theme.accent)
                if state == .none {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(Theme.controlBorder, lineWidth: 1)
                } else {
                    Image(systemName: state == .all ? "checkmark" : "minus")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.onAccent)
                }
            }
            .frame(width: 16, height: 16)
            .padding(3).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled).opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label).accessibilityValue(state.title)
    }
}

/// A label above a run of sidebar destinations.
struct SidebarGroupLabel: View {
    let title: String

    var body: some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.inkTertiary)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The red button for moving things to the Trash.
struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.destructive.opacity(configuration.isPressed ? 0.8 : 1)))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

/// A soft bar standing in for a figure that is still being worked out.
struct Skeleton: View {
    var width: CGFloat = 44
    var height: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Capsule().fill(Color.primary.opacity(0.12)).frame(width: width, height: height)
            .opacity(dim ? 0.45 : 0.9)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityLabel("正在计算")
    }
}

/// A small label in a tinted capsule.
struct Pill: View {
    let text: String
    var tint: Color = Theme.accentSoftText
    var fill: Color = Theme.accentSoft

    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium)).foregroundStyle(tint).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Capsule().fill(fill))
    }
}

/// Two letters on a tinted tile, so sources without an icon can still be told apart at a glance.
struct SourceBadge: View {
    let name: String
    var side: CGFloat = 30

    private static let tints: [(Int, Int)] = [(0x0A7A84, 0x2AC4C2), (0x3B82F6, 0x60A5FA), (0x6366F1, 0x818CF8),
                                              (0xD97706, 0xFBBF24), (0x64748B, 0x94A3B8), (0x166E3E, 0x4ADE80)]

    var body: some View {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.count > 1 ? String(words[0].prefix(1) + words[1].prefix(1)) : String(name.prefix(2))
        let pair = Self.tints[Int(name.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value } % UInt32(Self.tints.count))]
        let tint = Color(nsColor: Theme.dynamic(light: pair.0, dark: pair.1))
        Text(letters.uppercased()).font(.system(size: side * 0.37, weight: .semibold)).foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.26, style: .continuous).fill(tint.opacity(0.14)))
            .accessibilityHidden(true)
    }
}

/// The three figures of a detail view in one card, with an optional breakdown of the space underneath.
struct MetricsCard: View {
    struct Metric: Identifiable {
        let value: String?
        let caption: String
        var id: String { caption }
    }

    let metrics: [Metric]
    var breakdown: [(Theme.Storage, Int64)] = []
    var pendingNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                    if index > 0 { Theme.hairline.frame(width: 0.5, height: 34).padding(.trailing, 14) }
                    VStack(alignment: .leading, spacing: 3) {
                        if let value = metric.value {
                            Text(value).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(Theme.inkPrimary).lineLimit(1).minimumScaleFactor(0.7)
                        } else {
                            Skeleton(width: 64, height: 12).frame(height: 22)
                        }
                        Text(metric.caption).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            if let pendingNote {
                Capsule().fill(Color.primary.opacity(0.08)).frame(height: 6)
                Text(pendingNote).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
            } else if breakdown.count > 1 {
                let total = max(1, breakdown.reduce(0) { $0 + $1.1 })
                GeometryReader { area in
                    HStack(spacing: 2) {
                        ForEach(breakdown, id: \.0) { part in
                            part.0.color.frame(width: max(3, (area.size.width - CGFloat(breakdown.count - 1) * 2)
                                                          * CGFloat(part.1) / CGFloat(total)))
                        }
                    }
                }
                .frame(height: 6).clipShape(Capsule()).accessibilityHidden(true)
                FlowRow(spacing: 12) {
                    ForEach(breakdown, id: \.0) { part in
                        HStack(spacing: 5) {
                            Circle().fill(part.0.color).frame(width: 6, height: 6).accessibilityHidden(true)
                            Text(part.0.title).foregroundStyle(Theme.inkSecondary)
                            Text(humanSize(part.1)).fontWeight(.medium).monospacedDigit().foregroundStyle(Theme.inkPrimary)
                        }.font(.system(size: 11.5)).fixedSize()
                    }
                }
            }
        }.card(padding: 14)
    }
}

/// Lays children out left to right and wraps to the next line when they run out of room.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, point) in place(subviews, width: bounds.width).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + 5; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + line))
    }
}

/// Turns off the table's own selection bar, so a row can draw the brand's rounded one instead.
private struct TableHighlightRemover: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view: NSView? = self
            while let current = view {
                if let table = current as? NSTableView {
                    table.selectionHighlightStyle = .none
                    table.focusRingType = .none
                    return
                }
                view = current.superview
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

extension View {
    /// The selection pill already shows where the keyboard is, so the system's blue ring is left out.
    @ViewBuilder func noFocusRing() -> some View {
        if #available(macOS 14, *) { focusEffectDisabled() } else { self }
    }

    /// A list row whose selection is a soft teal pill.
    func pillRow(selected: Bool) -> some View {
        background(TableHighlightRemover().frame(width: 0, height: 0))
            .listRowBackground(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Theme.accentSoft : Color.clear).padding(.horizontal, 6))
    }
}
