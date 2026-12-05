import AppKit
import SwiftUI

/// A white settings card on the tinted settings page. Rows inside are separated with `SettingsDivider`.
struct SettingsGroup<Content: View, Accessory: View>: View {
    var title: String?
    var footnote: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if title != nil || Accessory.self != EmptyView.self {
                HStack(alignment: .lastTextBaseline) {
                    if let title {
                        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.inkSecondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 8)
                    accessory
                }
                .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false))
            if let footnote {
                Text(footnote).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

extension SettingsGroup where Accessory == EmptyView {
    init(title: String? = nil, footnote: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, footnote: footnote, accessory: { EmptyView() }, content: content)
    }
}

/// Divider between rows of a settings card, starting where the row text starts.
struct SettingsDivider: View {
    var inset: CGFloat = 52

    var body: some View {
        Theme.hairline.frame(height: 1).padding(.leading, inset).accessibilityHidden(true)
    }
}

/// The small tinted tile that leads every settings row.
struct SettingsIcon: View {
    let symbol: String
    var tint: Color = Theme.accentText
    var wash: Color = Theme.accentSoft

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .background(wash, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// One settings row: icon, title and explanation on the left, its control on the right.
struct SettingsRow<Trailing: View>: View {
    let symbol: String
    let title: String
    var detail: String?
    var tint: Color = Theme.accentText
    var wash: Color = Theme.accentSoft
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SettingsIcon(symbol: symbol, tint: tint, wash: wash)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(minHeight: 54)
    }
}

/// A switch row. The whole row reads as one control for VoiceOver.
struct SettingsToggleRow: View {
    let symbol: String
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(symbol: symbol, title: title, detail: detail) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A folder or file row in a settings list: the real Finder icon, its name and where it lives.
struct SettingsPathRow<Trailing: View>: View {
    let path: String
    var dimmed = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let expanded = (path as NSString).expandingTildeInPath
        let display = (expanded as NSString).abbreviatingWithTildeInPath
        let name = FileManager.default.displayName(atPath: expanded)
        HStack(spacing: 11) {
            Image(nsImage: WorkspaceIcons.file(URL(fileURLWithPath: expanded)))
                .resizable().frame(width: 24, height: 24)
                .opacity(dimmed ? 0.6 : 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name.isEmpty ? display : name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text(display).font(.system(size: 11)).foregroundStyle(Theme.inkTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            trailing
        }
        .foregroundStyle(dimmed ? Theme.inkSecondary : Theme.inkPrimary)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 46)
        .help(expanded)
    }
}

/// A quiet capsule marking where a row came from, such as “默认”.
struct SettingsTag: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.inkTertiary)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Theme.inset, in: Capsule())
    }
}

/// The round minus button that removes one row from a settings list.
struct SettingsRemoveButton: View {
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(hovering ? Theme.destructive : Theme.inkTertiary.opacity(0.7))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label).accessibilityLabel(label)
    }
}
