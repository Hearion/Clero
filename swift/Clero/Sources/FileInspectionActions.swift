import AppKit
import QuickLookUI
import SwiftUI

@MainActor
enum FileInspectionActions {
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func showInfo(_ url: URL) {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString(url.path, forType: .string)
        if !NSPerformService("Finder/Show Info", pasteboard) {
            let alert = NSAlert()
            alert.messageText = "无法显示文件简介"
            alert.informativeText = url.path
            if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) }
            else { alert.runModal() }
        }
    }
}

enum FileInspectionKey {
    case quickLook, info, toggleRemoval, moveUp, moveDown

    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
        case ([], " "): self = .quickLook
        case ([.command], "i"): self = .info
        case ([], "\r"), ([], "\u{3}"): self = .toggleRemoval
        case ([], "\u{f700}"): self = .moveUp
        case ([], "\u{f701}"): self = .moveDown
        default: return nil
        }
    }

    var allowsRepeat: Bool { self == .moveUp || self == .moveDown }
}

/// The active row handles file keys on macOS 13 and newer. Search and other controls keep ordinary input.
struct FileInspectionKeys: NSViewRepresentable {
    let focused: Bool
    let handle: (FileInspectionKey) -> Bool

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.update(focused: focused, handle: handle)
    }

    static func dismantleNSView(_ view: KeyView, coordinator: Void) {
        view.removeMonitor()
    }

    final class KeyView: NSView {
        private var focused = false
        private var handle: (FileInspectionKey) -> Bool = { _ in false }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(focused: Bool, handle: @escaping (FileInspectionKey) -> Bool) {
            self.focused = focused
            self.handle = handle
            updateMonitor()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
        }

        private func updateMonitor() {
            guard focused, window != nil else {
                removeMonitor()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window,
                      (event.window ?? NSApp.keyWindow) === window,
                      !(window.firstResponder is NSTextView),
                      let key = FileInspectionKey(event: event) else { return event }
                if event.isARepeat && !key.allowsRepeat { return nil }
                return self.handle(key) ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct FileInspectionRow<AdditionalActions: View>: ViewModifier {
    let url: URL
    var allowsPreview = true
    var removal: Binding<Bool>? = nil
    var handlesListKeys: Bool? = nil
    @ViewBuilder let additionalActions: () -> AdditionalActions
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isActive
    @State private var showsPreview = false

    func body(content: Content) -> some View {
        keyboardFocus(content.contentShape(Rectangle()))
            .simultaneousGesture(TapGesture(count: 2).onEnded { FileInspectionActions.reveal(url) })
            .contextMenu {
                Button("在访达中显示") { FileInspectionActions.reveal(url) }
                Button("显示简介") { FileInspectionActions.showInfo(url) }
                if allowsPreview {
                    Button("快速查看") { _ = perform(.quickLook) }
                }
                if let removal {
                    Divider()
                    Button(removal.wrappedValue ? "取消选择要移除的项目" : "选择要移除的项目") {
                        removal.wrappedValue.toggle()
                    }
                }
                additionalActions()
            }
            .onChange(of: isActive) { active in
                if !active && focused { focused = false }
                if !active && showsPreview { showsPreview = false }
            }
            .popover(isPresented: $showsPreview) {
                FileQuickLookView(url: url).frame(width: 430, height: 330)
            }
    }

    @ViewBuilder private func keyboardFocus(_ content: some View) -> some View {
        // The key view is an AppKit view. Only the focused row carries one: a view per row makes every row a
        // scrolling list brings in host an NSView, and the list stutters.
        if let handlesListKeys {
            content.background {
                if isActive && handlesListKeys { FileInspectionKeys(focused: true, handle: perform) }
            }
        } else {
            content
                .focusable()
                .noFocusRing()
                .focused($focused)
                .simultaneousGesture(TapGesture().onEnded { focused = true })
                .background {
                    if isActive && focused { FileInspectionKeys(focused: true, handle: perform) }
                }
        }
    }

    private func perform(_ key: FileInspectionKey) -> Bool {
        switch key {
        case .quickLook:
            guard allowsPreview, FileIdentity(url) != nil else { return false }
            showsPreview.toggle()
        case .info:
            FileInspectionActions.showInfo(url)
        case .toggleRemoval:
            guard let removal else { return false }
            removal.wrappedValue.toggle()
        case .moveUp, .moveDown:
            return false
        }
        return true
    }
}

struct FileQuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else {
            return NSTextField(labelWithString: "无法快速查看此文件。")
        }
        preview.previewItem = url as NSURL
        return preview
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Void) {
        (view as? QLPreviewView)?.close()
    }
}
