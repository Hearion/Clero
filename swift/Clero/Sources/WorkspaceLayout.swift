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
        files.countLimit = 2048
        files.setObject(icon, forKey: key)
        return icon
    }

    private static let thumbnails = NSCache<NSString, NSImage>()

    /// The file's icon drawn once into a bitmap of `side` points. A workspace icon holds representations up to
    /// 1024 pixels, and a scrolling list that scales one of those for every row it brings in stutters.
    static func thumbnail(_ url: URL, side: CGFloat) -> NSImage {
        let key = "\(Int(side))|\(url.path)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        let source = file(url)
        let pixels = Int((side * max(2, NSScreen.main?.backingScaleFactor ?? 2)).rounded())
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return source }
        // The context was made while the bitmap's size still equalled its pixels, so it draws in pixels.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = NSSize(width: side, height: side)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        thumbnails.countLimit = 2048
        thumbnails.setObject(image, forKey: key)
        return image
    }

    static func invalidate() {
        files.removeAllObjects()
        thumbnails.removeAllObjects()
    }
}

/// The app icon tile without the Dock shadow, which turns into a dark rim when drawn small.
/// Loaded once: menu bar and sidebar views read it on every redraw.
let cleroBrandIcon: NSImage = {
    if let url = Bundle.main.url(forResource: "BrandIcon", withExtension: "png")
        ?? Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
       let icon = NSImage(contentsOf: url) {
        return icon
    }
    return NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Clero") ?? NSImage()
}()

/// The Clero mark (an app frame opened into a C, its corner lifted away) as a template image,
/// so it takes the menu bar's and the sidebar's own ink colour. Geometry matches AppIcon.svg.
let cleroMark: NSImage = {
    let image = NSImage(size: NSSize(width: 64, height: 64), flipped: true) { rect in
        let box: CGFloat = 506, origin = CGPoint(x: 259, y: 261)
        let scale = rect.width / box
        var transform = AffineTransform(translationByX: -origin.x, byY: -origin.y)
        transform.append(AffineTransform(scaleByX: scale, byY: scale))
        let frame = NSBezierPath()
        frame.move(to: NSPoint(x: 532, y: 344))
        frame.appendArc(from: NSPoint(x: 294, y: 344), to: NSPoint(x: 294, y: 732), radius: 96)
        frame.appendArc(from: NSPoint(x: 294, y: 732), to: NSPoint(x: 682, y: 732), radius: 96)
        frame.appendArc(from: NSPoint(x: 682, y: 732), to: NSPoint(x: 682, y: 494), radius: 96)
        frame.line(to: NSPoint(x: 682, y: 494))
        let corner = NSBezierPath()
        corner.move(to: NSPoint(x: 616, y: 296))
        corner.appendArc(from: NSPoint(x: 730, y: 296), to: NSPoint(x: 730, y: 410), radius: 96)
        corner.line(to: NSPoint(x: 730, y: 410))
        NSColor.black.setStroke()
        for path in [frame, corner] {
            path.transform(using: transform)
            path.lineWidth = 70 * scale
            path.lineCapStyle = .butt
            path.lineJoinStyle = .round
            path.stroke()
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Clero"
    return image
}()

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
            indicator.layer?.cornerRadius = 10
            indicator.layer?.cornerCurve = .continuous
            indicator.layer?.shadowOpacity = 1
            indicator.layer?.shadowRadius = 5
            indicator.layer?.shadowOffset = CGSize(width: 0, height: -1.5)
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
                indicator.layer?.backgroundColor = NSColor(Theme.canvas).cgColor
                indicator.layer?.shadowColor = NSColor(Theme.cardShadow).cgColor
            }
        }
    }
}

/// Replays a short fade-and-rise whenever `value` changes, so switching items in a list visibly
/// hands over to the new details instead of swapping them in place.
struct SelectionReveal<Value: Equatable>: ViewModifier {
    let value: Value
    @State private var shown = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0.15)
            .offset(y: shown ? 0 : 8)
            .onChange(of: value) { _ in
                guard !reduceMotion else { return }
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { shown = false }
                DispatchQueue.main.async {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) { shown = true }
                }
            }
    }
}

extension View {
    func selectionReveal<Value: Equatable>(_ value: Value) -> some View { modifier(SelectionReveal(value: value)) }
}

/// Clero always uses the thin overlay scroll bars that appear while scrolling, even when the Mac is set to
/// show the wide classic ones, so the floating cards are not cut by a heavy track.
enum SlimScrollers {
    static func install() {
        guard let original = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)),
              let replacement = class_getClassMethod(NSScroller.self, #selector(NSScroller.cleroPreferredScrollerStyle))
        else { return }
        method_exchangeImplementations(original, replacement)
    }
}

extension NSScroller {
    /// Slim overlay scrollers, except when the user chose to always show scroll bars in System Settings:
    /// that choice is an accessibility one and wins.
    @objc class func cleroPreferredScrollerStyle() -> NSScroller.Style {
        UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always" ? .legacy : .overlay
    }
}

/// Eases mouse-wheel scrolling. A wheel moves a list in fixed steps, one jump per notch; here each notch becomes a
/// short glide, and notches that follow quickly add to the glide under way. Trackpads and the Magic Mouse already
/// send continuous deltas with momentum, so their events, horizontal scrolling and Reduce Motion keep the
/// system behaviour. Every SwiftUI `List` and `ScrollView` in the app is an NSScrollView, so this covers all of them.
enum SmoothWheelScrolling {
    /// Points per notch. macOS accelerates fast spins by reporting larger deltas, which this scales with.
    static let step: CGFloat = 46
    static let duration: TimeInterval = 0.2

    static func install() {
        guard let original = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.scrollWheel(with:))),
              let replacement = class_getInstanceMethod(NSScrollView.self, #selector(NSScrollView.cleroScrollWheel(with:)))
        else { return }
        method_exchangeImplementations(original, replacement)
    }

    fileprivate static var targets = [ObjectIdentifier: NSPoint]()
}

extension NSScrollView {
    /// After the exchange this name runs the system's own `scrollWheel(with:)`.
    @objc func cleroScrollWheel(with event: NSEvent) {
        let vertical = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        guard !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty, vertical,
              !event.modifierFlags.contains(.shift), hasVerticalScroller || verticalScrollElasticity != .none,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let document = documentView else {
            cleroScrollWheel(with: event)
            return
        }
        let clip = contentView
        let key = ObjectIdentifier(self)
        let start = SmoothWheelScrolling.targets[key] ?? clip.bounds.origin
        let distance = event.scrollingDeltaY * SmoothWheelScrolling.step
        var proposed = start
        proposed.y += document.isFlipped ? -distance : distance
        let target = clip.constrainBoundsRect(NSRect(origin: proposed, size: clip.bounds.size)).origin
        // At either end there is nowhere to glide: let the system handle it, so an enclosing scroll view can take
        // the event and the edge can bounce.
        guard abs(target.y - clip.bounds.origin.y) > 0.5 else {
            cleroScrollWheel(with: event)
            return
        }
        SmoothWheelScrolling.targets[key] = target
        NSAnimationContext.runAnimationGroup { context in
            context.duration = SmoothWheelScrolling.duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.61, 0.36, 1)
            clip.animator().setBoundsOrigin(target)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if SmoothWheelScrolling.targets[key] == target { SmoothWheelScrolling.targets[key] = nil }
                self.reflectScrolledClipView(clip)
            }
        }
        reflectScrolledClipView(clip)
    }
}

/// A page body as two floating cards: the list on the left, details on the right.
struct WorkspaceSplit<Inventory: View, Inspector: View>: View {
    @ViewBuilder var inventory: Inventory
    @ViewBuilder var inspector: Inspector

    var body: some View {
        GeometryReader { workspace in
            let listWidth = min(380, max(290, workspace.size.width * 0.37))
            HStack(spacing: 10) {
                inventory
                    .frame(width: listWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .workspaceCard()
                inspector
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .workspaceCard()
                    .layoutPriority(1)
            }
        }
    }
}

/// White rounded panel floating on the window background with a soft shadow.
struct WorkspaceCard: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.workspaceRadius, style: .continuous)
        content
            .clipShape(shape)
            .background {
                shape.fill(Theme.canvas)
                    .shadow(color: Theme.cardShadow, radius: 12, y: 4)
                    .shadow(color: Theme.cardShadow, radius: 1.5, y: 0.5)
            }
            .overlay(shape.strokeBorder(Theme.cardEdge, lineWidth: 1).allowsHitTesting(false))
    }
}

extension View {
    func workspaceCard() -> some View { modifier(WorkspaceCard()) }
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
    /// Dialog footers use the larger size so every button in a sheet shares one height.
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 13 : 12, weight: large ? .medium : .semibold))
            .lineLimit(1)
            .padding(.horizontal, large ? 16 : prominent ? 14 : 10)
            .frame(minWidth: large ? 76 : 32, minHeight: large ? 34 : 32)
            .foregroundStyle(prominent ? Theme.onAccent
                             : configuration.role == .destructive ? Theme.destructiveText : Theme.inkPrimary)
            .background(prominent ? Theme.accent : Theme.canvas, in: Capsule())
            .overlay(Capsule()
                .strokeBorder(prominent ? Color.clear : Theme.hairline, lineWidth: 1))
            .keyboardFocusRing(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.48)
            .contentShape(Rectangle())
    }
}

/// A compact two-or-more option switch drawn in the workspace style instead of the system segmented control.
struct WorkspaceSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    let label: String
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let selected = value == selection
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)) { selection = value }
                } label: {
                    Text(title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.accentText : Theme.inkSecondary)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background {
                            if selected {
                                Capsule().fill(Theme.canvas)
                                    .shadow(color: .black.opacity(0.10), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(Theme.inset, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
