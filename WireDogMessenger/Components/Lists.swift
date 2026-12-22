import SwiftUI

/// Rounded card of rows. The 1 pt spacing over the border color draws the dividers.
struct ListGroup<Content: View>: View {
    var margin: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 1) { content }
            .background(WD.border)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, margin)
    }
}

extension View {
    /// Standard row inside a `ListGroup`.
    func listRow(minHeight: CGFloat = 52) -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(WD.card)
            .contentShape(Rectangle())
    }
}

/// 30 pt rounded square behind a row icon.
struct IconTile: View {
    let icon: Icon
    var color: Color = WD.blue
    var iconSize: CGFloat = 18
    var side: CGFloat = 30

    var body: some View {
        WDIcon(icon, iconSize)
            .foregroundStyle(color)
            .frame(width: side, height: side)
            .background(WD.secondary, in: RoundedRectangle(cornerRadius: 7))
    }
}

/// A tappable row: icon tile, title, optional value, chevron.
struct NavRow: View {
    var icon: Icon? = nil
    var iconColor: Color = WD.blue
    let title: String
    var value: String? = nil
    var accessory: Icon? = .chevronRight
    var minHeight: CGFloat = 52
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon { IconTile(icon: icon, color: iconColor) }
                Text(title).wdFont(17).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if let value { Text(value).wdFont(16).foregroundStyle(WD.text2) }
                if let accessory { WDIcon(accessory, 18).foregroundStyle(WD.text2) }
            }
            .listRow(minHeight: minHeight)
        }
        .buttonStyle(.plain)
    }
}

/// A red destructive row.
struct DestructiveRow: View {
    let icon: Icon
    let title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(icon: icon, color: WD.redText)
                Text(title).wdFont(17)
                Spacer(minLength: 0)
            }
            .foregroundStyle(WD.redText)
            .listRow()
        }
        .buttonStyle(.plain)
    }
}

/// A switch with a small info button next to its title, so the explanation is there without taking up room.
struct InfoToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var infoLabel: String
    var onInfo: () -> Void
    var minHeight: CGFloat = 56

    var body: some View {
        HStack(spacing: 8) {
            Text(title).wdFont(17).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            Button(action: onInfo) {
                Image(systemName: "info.circle").font(.system(size: 18)).foregroundStyle(WD.text2)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(infoLabel)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(WDToggleStyle()).fixedSize()
        }
        .listRow(minHeight: minHeight)
        .accessibilityElement(children: .contain)
    }
}

struct ToggleRow: View {
    let title: String
    var icon: Icon? = nil
    @Binding var isOn: Bool
    var minHeight: CGFloat = 56

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                if let icon { IconTile(icon: icon, color: WD.text2) }
                Text(title).wdFont(17)
            }
        }
        .toggleStyle(WDToggleStyle())
        .listRow(minHeight: minHeight)
    }
}

struct SectionHeader: View {
    let title: String
    var top: CGFloat = 20
    var bottom: CGFloat = 8

    var body: some View {
        Text(title.uppercased())
            .wdFont(13)
            .kerning(0.65)
            .foregroundStyle(WD.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section title in sentence case, as on the Help screen.
struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .wdFont(19, .semibold)
            .foregroundStyle(WD.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 22)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Footnote: View {
    let text: String
    var centered = false
    var horizontal: CGFloat = 32

    var body: some View {
        Text(text)
            .wdFont(13)
            .lineSpacing(2)
            .foregroundStyle(WD.text2)
            .multilineTextAlignment(centered ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .padding(.horizontal, horizontal)
            // A little room after a description, before whatever comes next.
            .padding(.bottom, 12)
    }
}
