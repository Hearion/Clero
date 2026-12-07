import AppKit
import SwiftUI

/// The floating reminder for apps found in the Trash. Clero and its background assistant both show this panel.
@MainActor
final class TrashNoticePanel: NSPanel {
    init() {
        super.init(contentRect: CGRect(origin: .zero, size: TrashNoticeView.size), styleMask: [.titled, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "废纸篓提醒"
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    convenience init(store: AppStore, review: @escaping () -> Void) {
        self.init()
        contentView = NSHostingView(rootView: StoreTrashNoticeView(store: store, review: review).noFocusRing())
    }

    /// Replaces what the panel shows. For a caller that keeps the offers itself.
    func show(offers: [TrashReviewOffer], note: String? = nil, canReview: Bool,
              dismiss: @escaping () -> Void, review: @escaping () -> Void) {
        contentView = NSHostingView(rootView: TrashNoticeView(offers: offers, note: note, canReview: canReview,
                                                              dismiss: dismiss, review: review).noFocusRing())
    }

    /// The top right corner of the screen the pointer is on.
    func moveNearPointer() {
        let cursor = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
            let available = screen.visibleFrame
            setFrameTopLeftPoint(NSPoint(x: available.maxX - frame.width - 18, y: available.maxY - 18))
        }
    }

    func present() {
        guard !isVisible else { return }
        moveNearPointer()
        orderFrontRegardless()
    }
}

private struct StoreTrashNoticeView: View {
    @ObservedObject var store: AppStore
    let review: () -> Void

    var body: some View {
        TrashNoticeView(offers: store.trashOffers, note: nil, canReview: store.canReviewTrashOffers,
                        dismiss: { store.dismissTrashOffers() }, review: review)
    }
}

private struct TrashNoticeView: View {
    static let size = CGSize(width: 370, height: 224)

    let offers: [TrashReviewOffer]
    let note: String?
    let canReview: Bool
    let dismiss: () -> Void
    let review: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InspectorHeading(title: "\(offers.count) 个应用已移到废纸篓", subtitle: "这些应用仍有关联文件。") {
                InspectorGlyph(symbol: "trash", size: 36)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(offers) { offer in
                        HStack(spacing: 10) {
                            Text(offer.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(offer.itemCount) 项 · \(humanSize(offer.bytes))")
                                .font(Theme.meta).foregroundStyle(Theme.inkTertiary)
                        }
                    }
                }.padding(.trailing, 4)
            }
            if let note {
                Text(note).font(Theme.meta).foregroundStyle(Theme.inkTertiary)
            }
            WorkspaceRule()
            HStack {
                Spacer()
                Button("忽略", action: dismiss)
                Button("检查关联文件", action: review)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .disabled(!canReview)
            }
        }
        .padding(16)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.canvas)
        .foregroundStyle(Theme.inkPrimary)
    }
}
