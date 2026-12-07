import AppKit
import SwiftUI

/// Shared surfaces, spacing and small building blocks, so every pane reads as one window.
enum Theme {
    static let chrome = Color(nsColor: dynamic(light: 0xF0F4FB, dark: 0x15181E))
    static let navigation = Color(nsColor: dynamic(light: 0xE7EEFC, dark: 0x191D25))
    static let canvas = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x1F242C))
    static let surface = Color(nsColor: dynamic(light: 0xF7F9FE, dark: 0x1B1F26))
    static let card = canvas
    static let toolbar = canvas
    static let detailWash = Color(nsColor: dynamic(light: 0xEBF2FF, dark: 0x242C3A))
    /// Where the window's background gradient ends. Dark mode keeps it the darkest layer so cards stay lifted.
    static let windowFloor = Color(nsColor: dynamic(light: 0xEAF0FB, dark: 0x121419))
    static let inset = Color(nsColor: dynamic(light: 0xEAF0FB, dark: 0x282E38))
    static let cardShadow = Color(nsColor: dynamic(light: 0x1B3266, dark: 0x000000, alpha: 0.08))
    static let cardEdge = Color(nsColor: dynamic(light: 0xDCE4F4, dark: 0x2D343F))
    static let hairline = Color(nsColor: dynamic(light: 0xDBE3F2, dark: 0x313843))
    static let controlBorder = Color(nsColor: dynamic(light: 0x7283A5, dark: 0x768194))

    static let inkPrimary = Color(nsColor: dynamic(light: 0x182749, dark: 0xECEFF4))
    static let inkSecondary = Color(nsColor: dynamic(light: 0x41557C, dark: 0xB7BFCB))
    static let inkTertiary = Color(nsColor: dynamic(light: 0x526589, dark: 0x8E98A8))
    // Dark: 0x3768D8 keeps white button text above 4.5:1 (0x3F74E8 was 4.3:1).
    static let accent = Color(nsColor: dynamic(light: 0x335ACE, dark: 0x3768D8))
    static let accentText = Color(nsColor: dynamic(light: 0x254BAC, dark: 0x9DBBFF))
    static let accentSoft = Color(nsColor: dynamic(light: 0xE6EDFF, dark: 0x25304A))
    static let accentSoftText = Color(nsColor: dynamic(light: 0x234698, dark: 0xC9D8FF))
    static let onAccent = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0xFFFFFF))
    static let navigationMotion = Animation.timingCurve(0.22, 0.76, 0.26, 1, duration: 0.24)

    static let destructive = Color(nsColor: dynamic(light: 0xA53637, dark: 0xC5484B))
    static let destructiveText = Color(nsColor: dynamic(light: 0x9E2F31, dark: 0xF2A9A7))
    static let destructiveSoft = Color(nsColor: dynamic(light: 0xFAEAE9, dark: 0x3A2427))
    static let caution = Color(nsColor: dynamic(light: 0x835515, dark: 0xE2B66B))
    static let cautionText = Color(nsColor: dynamic(light: 0x765013, dark: 0xEBC787))
    static let cautionSoft = Color(nsColor: dynamic(light: 0xFBF1DF, dark: 0x332B20))
    static let success = Color(nsColor: dynamic(light: 0x27604B, dark: 0x8FD3B3))
    static let successSoft = Color(nsColor: dynamic(light: 0xE4F3EB, dark: 0x1C3129))
    /// Glyphs drawn on a solid `success` or `caution` fill. Those fills turn light in dark mode, where white on
    /// them fell below 2:1.
    static let onSuccess = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x0F2B20))
    static let onCaution = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x2E2008))

    /// Body text never goes below 11 pt; `meta` is the floor for paths, dates and counts.
    static let meta = Font.system(size: 11)
    static let metaMedium = Font.system(size: 11, weight: .medium)

    /// An animation, or none when the user asked macOS to reduce motion. Usable outside views (stores).
    static func motion(_ animation: Animation) -> Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation
    }

    /// Softer chart fills for space meters: what can be cleaned, what needs a look, sessions, what stays.
    static let meterReclaim = Color(nsColor: dynamic(light: 0x46A47E, dark: 0x6CC49C))
    static let meterOptional = Color(nsColor: dynamic(light: 0xE0A24A, dark: 0xD9A95E))
    static let meterSessions = Color(nsColor: dynamic(light: 0x6B8FEA, dark: 0x7C9EF2))
    static let meterUnknown = Color(nsColor: dynamic(light: 0xA9B4C7, dark: 0x5E6878))
    static let meterKept = Color(nsColor: dynamic(light: 0xCDD5E3, dark: 0x3B434F))
    static let meterTrack = Color(nsColor: dynamic(light: 0xEEF2F8, dark: 0x262B34))

    /// Glyph tints for tools that have no app icon, one per kind of tool.
    static func glyphTint(_ pair: (light: Int, dark: Int)) -> Color { Color(nsColor: dynamic(light: pair.light, dark: pair.dark)) }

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
            case .bundle: return Color(nsColor: Theme.dynamic(light: 0x426CE2, dark: 0x88A8FF))
            case .copies: return Color(nsColor: Theme.dynamic(light: 0x7866C7, dark: 0xB3A3F1))
            case .support: return Color(nsColor: Theme.dynamic(light: 0x34889D, dark: 0x75CCDE))
            case .caches: return Color(nsColor: Theme.dynamic(light: 0xB97A41, dark: 0xF2B981))
            case .other: return Color(nsColor: Theme.dynamic(light: 0x7587AE, dark: 0xA6B8DB))
            }
        }

        static func of(kind: String) -> Storage {
            if kind == "应用程序副本" { return .copies }
            if kind.contains("支持") || kind.contains("容器") { return .support }
            if kind.contains("缓存") || kind.contains("日志") { return .caches }
            return .other
        }
    }

    static let radius: CGFloat = 9
    static let workspaceRadius: CGFloat = 13
    static let gutter: CGFloat = 20
    static let inspectorPadding: CGFloat = 24
    static let navigationWidth: CGFloat = 178
    static let detailTitle = Font.system(size: 26, weight: .semibold)
    static let pageTitle = Font.system(size: 20, weight: .semibold)
    static let sectionTitle = Font.system(size: 14, weight: .semibold)

    fileprivate static func dynamic(light: Int, dark: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
        }
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceRule()
            Text(title).font(Theme.sectionTitle).foregroundStyle(Theme.inkPrimary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label with its value at the trailing edge.
struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(Theme.inkTertiary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 13))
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
            actions.buttonStyle(ChipButtonStyle())
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 5).frame(minHeight: 36)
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
            InspectorGlyph(symbol: symbol, size: 54)
                .padding(.bottom, 5)
            Text(title).font(Theme.sectionTitle).multilineTextAlignment(.center)
            if let message {
                Text(message).font(.callout).foregroundStyle(Theme.inkTertiary).multilineTextAlignment(.center)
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
            Text(title).font(Theme.sectionTitle).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text(count).font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.inkSecondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.inset, in: Capsule())
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 15).frame(height: 45)
    }
}

/// A search field with a leading glyph and a clear button.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkTertiary).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.inkTertiary)
                    .accessibilityLabel("清除搜索").help("清除搜索")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 11).frame(height: 32)
        .background(Theme.canvas, in: Capsule())
        .overlay(Capsule()
            .strokeBorder(focused ? Theme.accent : Theme.hairline, lineWidth: focused ? 1.5 : 1)
            .allowsHitTesting(false))
    }
}

/// One destination in a sidebar. Every glyph is the same monochrome line symbol in the same box, so the
/// list reads as one column of words; the chosen row alone switches to the filled symbol in the accent.
struct SidebarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    var badge: Int = 0
    var drawsSelection = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : Theme.inkSecondary)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Theme.inkPrimary)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text(badge.formatted()).font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected ? Theme.accentText : Theme.inkTertiary)
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: Theme.radius)
                    .fill(selected && drawsSelection ? Theme.accentSoft
                          : Theme.inkPrimary.opacity(hovering && !selected ? 0.05 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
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
            .keyboardFocusRing(RoundedRectangle(cornerRadius: 6.5, style: .continuous), inset: -2)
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
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.inkTertiary)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Used at the point where a user reviews or confirms a removal.
struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 16).frame(minWidth: 76).frame(height: 34)
            .background(Theme.destructive.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .keyboardFocusRing(Capsule())
            .opacity(enabled ? 1 : 0.55)
            .contentShape(Rectangle())
    }
}

/// A soft bar standing in for a figure that is still being worked out.
struct Skeleton: View {
    var width: CGFloat = 44
    var height: CGFloat = 8

    // Static on purpose: hundreds of rows each running a repeating animation kept the list redrawing during scans.
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.10)).frame(width: width, height: height)
            .accessibilityLabel("正在计算")
    }
}

/// Two letters on a tinted tile, so sources without an icon can still be told apart at a glance.
struct SourceBadge: View {
    let name: String
    var side: CGFloat = 30

    private static let tints: [(Int, Int)] = [(0x346C5B, 0xA0CCB6), (0x426979, 0xA2C9DB), (0x625777, 0xC7B5DD),
                                              (0x795038, 0xDEC0A1), (0x54666A, 0xB1C6CA), (0x546B39, 0xB9D19A)]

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

struct InspectorMetrics: View {
    struct Metric: Identifiable {
        let value: String?
        let caption: String
        var id: String { caption }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isActive
    @State private var fillFraction = 1.0

    let metrics: [Metric]
    var breakdown: [(Theme.Storage, Int64)] = []
    var pendingNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 16) {
                ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                    metricLabel(metric, isStorage: index == 0)
                    if index == 0 { Spacer(minLength: 0) }
                }
            }
            if let pendingNote {
                Capsule().fill(Theme.inset).frame(height: 12)
                Text(pendingNote).font(Theme.meta).foregroundStyle(Theme.inkTertiary)
            } else if !breakdown.isEmpty {
                storageBar
                    .task(id: isActive ? breakdown.map(\.1) : []) {
                        guard isActive, !reduceMotion else {
                            fillFraction = 1
                            return
                        }
                        fillFraction = 0.26
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.28)) { fillFraction = 1 }
                    }
                FlowRow(spacing: 14) {
                    ForEach(breakdown, id: \.0) { part in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(part.0.color).frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                            Text(part.0.title).foregroundStyle(Theme.inkSecondary)
                            Text(humanSize(part.1)).fontWeight(.medium).monospacedDigit().foregroundStyle(Theme.inkPrimary)
                        }
                        .font(.system(size: 11.5)).fixedSize()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(.vertical, 14)
    }

    private func metricLabel(_ metric: Metric, isStorage: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if isStorage {
                Label(metric.caption, systemImage: "chart.bar.xaxis")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accentText)
            } else {
                Text(metric.caption).font(.system(size: 12)).foregroundStyle(Theme.inkTertiary)
            }
            if let value = metric.value {
                Text(value).font(.system(size: isStorage ? 30 : 14, weight: isStorage ? .medium : .semibold))
                    .tracking(isStorage ? -0.7 : 0).monospacedDigit()
                    .foregroundStyle(Theme.inkPrimary).lineLimit(1).minimumScaleFactor(0.75)
            } else {
                Skeleton(width: isStorage ? 76 : 44, height: 8).frame(height: isStorage ? 36 : 17)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var storageBar: some View {
        Canvas { context, size in
            let total = max(1, breakdown.reduce(0.0) { $0 + Double($1.1) })
            var offset: CGFloat = 0
            for (index, part) in breakdown.enumerated() {
                let width = size.width * CGFloat(Double(part.1) / total)
                let gap = index == 0 ? 0 : min(2, width / 2)
                let segment = CGRect(x: offset + gap, y: 0, width: width - gap, height: size.height)
                context.fill(Path(segment), with: .color(part.0.color))
                offset += width
            }
        }
        .frame(height: 14)
        .mask(alignment: .leading) {
            Rectangle().scaleEffect(x: fillFraction, y: 1, anchor: .leading)
        }
        .background(Theme.inset, in: Capsule())
        .clipShape(Capsule())
        .accessibilityHidden(true)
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
                    // Keyboard focus already shows as the soft row highlight; the system ring adds a hard blue frame.
                    table.focusRingType = .none
                    table.enclosingScrollView?.focusRingType = .none
                    return
                }
                view = current.superview
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// The workspace's own focus ring. The system ring is hidden app-wide (`noFocusRing`), so custom controls draw
/// this one; without it, Full Keyboard Access moved focus with nothing on screen to show where.
private struct KeyboardFocusRing<S: InsettableShape>: ViewModifier {
    let shape: S
    let inset: CGFloat
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content.overlay(
            shape.inset(by: inset).strokeBorder(Theme.accent, lineWidth: 2)
                .opacity(focused ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }
}

extension View {
    func keyboardFocusRing<S: InsettableShape>(_ shape: S, inset: CGFloat = -3) -> some View {
        modifier(KeyboardFocusRing(shape: shape, inset: inset))
    }

    /// Hides the system keyboard focus ring. Rows and controls show focus through their own highlight instead.
    @ViewBuilder func noFocusRing() -> some View {
        if #available(macOS 14.0, *) { focusEffectDisabled() } else { self }
    }

    func inventoryRow(selected: Bool) -> some View {
        background(TableHighlightRemover().frame(width: 0, height: 0))
            .listRowBackground(RowSelectionHighlight(selected: selected))
    }
}

/// The soft highlight behind a selected list row. It grows in from the row's centre, and the row
/// that loses the selection fades out at the same time, so moving through a list feels continuous.
struct RowSelectionHighlight: View {
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            .fill(Theme.accentSoft)
            .overlay(alignment: .leading) {
                Capsule().fill(Theme.accent)
                    .frame(width: 3, height: selected ? 20 : 4)
                    .padding(.leading, 3)
            }
            .opacity(selected ? 1 : 0)
            .scaleEffect(x: selected ? 1 : 0.94, y: selected ? 1 : 0.8)
            .padding(.horizontal, 7)
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: selected)
    }
}

/// Small white capsule for actions inside banners and inline strips.
struct ChipButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(configuration.role == .destructive ? Theme.destructiveText : Theme.inkPrimary)
            .lineLimit(1)
            .padding(.horizontal, 11).frame(height: 24)
            .background(Theme.canvas.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .keyboardFocusRing(Capsule())
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Capsule())
    }
}
