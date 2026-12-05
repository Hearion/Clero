import AppKit
import QuartzCore
import SwiftUI

@MainActor
enum WorkspaceIcons {
    private static let files = NSCache<NSURL, NSImage>()

    static func file(_ url: URL) -> NSImage {
        let key = url as NSURL
        if let icon = files.object(forKey: key) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        files.countLimit = 256
        files.setObject(icon, forKey: key)
        return icon
    }

    static func invalidate() {
        files.removeAllObjects()
    }
}

@MainActor
var cleroBrandIcon: NSImage {
    if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
       let icon = NSImage(contentsOf: url) {
        return icon
    }
    return NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Clero") ?? NSImage()
}

struct WorkspaceRule: View {
    var body: some View {
        Theme.hairline.frame(height: 1).accessibilityHidden(true)
    }
}

struct AppReviewOverlay: View {
    @ObservedObject var presentation: AppReviewPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = presentation.phase
        ZStack {
            if phase != .idle {
                Theme.canvas.opacity(phase == .targeting ? 0.68 : 0.45)
                    .ignoresSafeArea()
                    .transition(.opacity)
                feedback(preparing: phase == .preparing)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: phase)
    }

    private func feedback(preparing: Bool) -> some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Theme.detailWash)
                if preparing {
                    ProgressView().controlSize(.regular)
                        .transition(.opacity)
                } else {
                    Image(systemName: "arrow.down.app")
                        .font(.system(size: 29, weight: .medium))
                        .foregroundStyle(Theme.accentText)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .frame(width: 62, height: 62)
            Text(preparing ? "正在查找关联文件…" : "松开以检查应用")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.inkPrimary)
        }
        .padding(.horizontal, 27).padding(.vertical, 24)
        .frame(minWidth: 260)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.hairline, lineWidth: 1))
        .shadow(color: Theme.inkPrimary.opacity(0.13), radius: 18, y: 7)
        .accessibilityElement(children: .combine)
    }
}

struct SidebarRowBounds: PreferenceKey {
    static let defaultValue: [Tab: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Tab: Anchor<CGRect>], nextValue: () -> [Tab: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct SidebarSelectionTrack: NSViewRepresentable {
    let target: CGRect?
    var animated: Bool

    func makeNSView(context: Context) -> TrackView { TrackView() }

    func updateNSView(_ view: TrackView, context: Context) {
        view.move(to: target, animated: animated)
    }

    final class TrackView: NSView {
        private let indicator = NSView()
        private var target: CGRect?
        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            indicator.wantsLayer = true
            indicator.layer?.cornerRadius = Theme.radius
            indicator.isHidden = true
            addSubview(indicator)
        }

        required init?(coder: NSCoder) { return nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColor()
        }

        func move(to rect: CGRect?, animated: Bool) {
            guard let rect else {
                target = nil
                indicator.isHidden = true
                return
            }
            if !animated {
                indicator.layer?.removeAllAnimations()
                indicator.frame = rect
            } else if target != rect, target != nil {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.24
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.76, 0.26, 1)
                    indicator.animator().frame = rect
                }
            } else if target == nil {
                indicator.frame = rect
            }
            target = rect
            indicator.isHidden = false
            updateColor()
        }

        private func updateColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                indicator.layer?.backgroundColor = NSColor(Theme.navigationSelection).cgColor
            }
        }
    }
}

struct WorkspaceSplit<Inventory: View, Inspector: View>: View {
    @ViewBuilder var inventory: Inventory
    @ViewBuilder var inspector: Inspector

    var body: some View {
        GeometryReader { workspace in
            let listWidth = min(360, max(290, workspace.size.width * 0.365))
            HSplitView {
                inventory
                    .frame(minWidth: listWidth, maxWidth: 530, maxHeight: .infinity, alignment: .top)
                    .background(Theme.surface)
                inspector
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Theme.canvas)
                    .layoutPriority(1)
            }
        }
    }
}

struct InventoryScroll<Selection: Hashable, Content: View>: View {
    @Environment(\.isEnabled) private var isActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selection: Selection?
    @ViewBuilder var content: Content

    var body: some View {
        let target = isActive ? selection : nil
        ScrollViewReader { proxy in
            content.task(id: target) {
                guard let target else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : Theme.navigationMotion) {
                    proxy.scrollTo(target)
                }
            }
        }
    }
}

struct WorkspaceFooter<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            HStack(spacing: 9) { content }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(minHeight: 50)
                .background(Theme.toolbar)
        }
    }
}

struct InspectorGlyph: View {
    let symbol: String
    var size: CGFloat = 46

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle(Theme.inkSecondary)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

struct InspectorHeading<Icon: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var icon: Icon

    var body: some View {
        HStack(spacing: 13) {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.detailTitle).tracking(-0.45).lineLimit(2)
                    .accessibilityAddTraits(.isHeader).textSelection(.enabled)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.callout).foregroundStyle(Theme.inkTertiary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct WorkspaceIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 31, height: 30)
                .foregroundStyle(hovering ? Theme.inkPrimary : Theme.inkSecondary)
                .background(Theme.inset.opacity(hovering ? 1 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .help(title)
    }
}

struct WorkspaceButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, prominent ? 14 : 10)
            .frame(minWidth: 32, minHeight: 32)
            .foregroundStyle(prominent ? Theme.onAccent : Theme.inkPrimary)
            .background(prominent ? Theme.accent : Theme.canvas, in: Capsule())
            .overlay(Capsule()
                .strokeBorder(prominent ? Color.clear : Theme.hairline, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.48)
            .contentShape(Rectangle())
    }
}
