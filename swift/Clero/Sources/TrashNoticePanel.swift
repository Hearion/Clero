import AppKit
import SwiftUI

@MainActor
final class TrashNoticePanel: NSPanel {
    init(store: AppStore, review: @escaping () -> Void) {
        let size = CGSize(width: 370, height: 224)
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "废纸篓提醒"
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = NSHostingView(rootView: TrashNoticeView(store: store, review: review).noFocusRing())
    }

    func present() {
        guard !isVisible else { return }
        let cursor = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
            let available = screen.visibleFrame
            setFrameTopLeftPoint(NSPoint(x: available.maxX - frame.width - 18, y: available.maxY - 18))
        }
        orderFrontRegardless()
    }
}

private struct TrashNoticeView: View {
    @ObservedObject var store: AppStore
    let review: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InspectorHeading(title: "\(store.trashOffers.count) 个应用已移到废纸篓", subtitle: "这些应用仍有关联文件。") {
                InspectorGlyph(symbol: "trash", size: 36)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.trashOffers) { offer in
                        HStack(spacing: 10) {
                            Text(offer.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(offer.itemCount) 项 · \(humanSize(offer.bytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.trailing, 4)
            }
            WorkspaceRule()
            HStack {
                Spacer()
                Button("忽略") { store.dismissTrashOffers() }
                Button("检查关联文件", action: review)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .disabled(!store.canReviewTrashOffers)
            }
        }
        .padding(16)
        .frame(width: 370, height: 224)
        .background(Theme.canvas)
        .foregroundStyle(Theme.inkPrimary)
    }
}
