import AppKit
import SwiftUI

/// A program the user has to add to a list in System Settings.
struct PermissionDragTarget: Equatable {
    let url: URL
    let name: String
}

/// A guide that sits inside the System Settings window, under the permission list, while the user grants a
/// permission. macOS only lists a program after it has been added once, so the guide holds the programs
/// themselves, ready to drag into the list above it.
@MainActor
final class PermissionDragPanel {
    static let shared = PermissionDragPanel()

    /// The settings anchor the guide is helping with, e.g. "AllFiles".
    private(set) var pane: String?
    private var panel: NSPanel?
    private var tracking: Task<Void, Never>?
    private var openedAt = Date()

    private static let settingsID = "com.apple.systempreferences"
    /// System Settings' sidebar, which the guide stays clear of.
    private static let sidebarWidth: CGFloat = 232

    func show(pane: String, title: String, targets: [PermissionDragTarget]) {
        guard !targets.isEmpty else { return close() }
        let panel = self.panel ?? makePanel()
        let isNew = self.panel == nil
        self.panel = panel
        self.pane = pane
        render(title: title, targets: targets, width: 460)
        if isNew {
            openedAt = Date()
            startTracking()
        }
    }

    /// Keeps the guide current while it is open: closes it once nothing is left to add.
    func update(pane: String, title: String, targets: [PermissionDragTarget]) {
        guard self.pane == pane, panel != nil else { return }
        if targets.isEmpty { close() } else { render(title: title, targets: targets, width: panel?.frame.width ?? 460) }
    }

    func close() {
        tracking?.cancel()
        tracking = nil
        panel?.orderOut(nil)
        panel = nil
        pane = nil
    }

    // MARK: Window

    private var lastTitle = ""
    private var lastTargets: [PermissionDragTarget] = []

    private func render(title: String, targets: [PermissionDragTarget], width: CGFloat) {
        guard let panel else { return }
        lastTitle = title
        lastTargets = targets
        let host = NSHostingView(rootView: PermissionDragGuide(title: title, targets: targets, width: width) { [weak self] in
            self?.close()
        })
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 160),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        return panel
    }

    /// Follows the System Settings window: shown while it is in front, hidden when the user is elsewhere,
    /// closed when System Settings quits.
    private func startTracking() {
        tracking?.cancel()
        tracking = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func tick() {
        guard let panel else { return }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsID).isEmpty
        // System Settings needs a moment to launch; after that, quitting it ends the guide.
        if !running {
            if Date().timeIntervalSince(openedAt) > 5 { close() }
            return
        }
        let inFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.settingsID
        guard inFront, let window = Self.settingsWindowFrame() else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        // Fill the content column, leaving the same margin System Settings uses.
        let width = min(max(window.width - Self.sidebarWidth - 40, 340), 560)
        if abs(panel.frame.width - width) > 1 { render(title: lastTitle, targets: lastTargets, width: width) }
        let size = panel.frame.size
        let origin = NSPoint(x: window.maxX - 20 - size.width, y: window.minY + 22)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// The frame of System Settings' main window, in screen coordinates. Window bounds need no permission.
    private static func settingsWindowFrame() -> NSRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).first?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primary = NSScreen.screens.first?.frame else { return nil }
        let frames: [CGRect] = windows.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 500, rect.height > 300 else { return nil }
            return rect
        }
        guard let rect = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        // Quartz measures from the top of the primary screen, AppKit from its bottom.
        return NSRect(x: rect.minX, y: primary.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

// MARK: - Guide

/// Styled with system colours and material so it reads as part of System Settings, which it sits inside.
private struct PermissionDragGuide: View {
    let title: String
    let targets: [PermissionDragTarget]
    let width: CGFloat
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                PointingArrow()
                VStack(alignment: .leading, spacing: 4) {
                    Text(targets.count == 1 ? "把 \(targets[0].name) 拖到上面的列表里" : "把下面的程序逐个拖到上面的列表里")
                        .font(.system(size: 14, weight: .semibold))
                    Text("“\(title)”的列表不会自动列出它，需要手动加进去。")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("关闭指引")
                .accessibilityLabel("关闭指引")
            }

            HStack(spacing: 10) {
                ForEach(targets, id: \.url) { DragTile(target: $0) }
            }

            HStack(spacing: 16) {
                Step(number: 1, text: "按住图标拖进列表")
                Step(number: 2, text: "按提示验证密码")
                Step(number: 3, text: "打开它右侧的开关")
            }
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1))
    }
}

/// An arrow pointing at the list above, nudging upward once in a while unless motion is reduced.
private struct PointingArrow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lifted = false

    var body: some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Color.accentColor, in: Circle())
            .offset(y: lifted ? -4 : 0)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { lifted = true }
            }
            .accessibilityHidden(true)
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Text("\(number)")
                .font(.system(size: 10, weight: .bold)).monospacedDigit()
                .frame(width: 16, height: 16)
                .background(Color.primary.opacity(0.1), in: Circle())
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

private struct DragTile: View {
    let target: PermissionDragTarget
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: target.url.path))
                .resizable().interpolation(.high).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(target.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text("按住拖动").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "hand.draw").font(.system(size: 14)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(hovering ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(hovering ? 0.8 : 0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
        .overlay(FileDragSource(url: target.url))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(target.name)，拖到系统设置的列表里")
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Starts a drag of the file itself, the same thing Finder hands to System Settings.
private struct FileDragSource: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        view.url = url
        return view
    }

    func updateNSView(_ view: DragSourceView, context: Context) { view.url = url }

    final class DragSourceView: NSView, NSDraggingSource {
        var url: URL?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            guard let url else { return }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 64, height: 64)
            let point = convert(event.locationInWindow, from: nil)
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: point.x - 32, y: point.y - 32, width: 64, height: 64), contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : []
        }
    }
}
