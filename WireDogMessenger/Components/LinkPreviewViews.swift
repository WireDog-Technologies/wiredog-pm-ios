import SwiftUI

/// A small card for a web address: a picture, its title and the site it is on. In a message it opens the address;
/// above the message bar it has a button to leave it out.
struct LinkPreviewCard: View {
    let preview: LinkPreview
    var onRemove: (() -> Void)? = nil
    var light = false
    /// In a message: the picture across the top, the title and site under it, like a card.
    var large = false

    private var largeContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let data = preview.image, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: Self.cardWidth, height: 170).clipped()
            }
            VStack(alignment: .leading, spacing: 3) {
                if let title = preview.title { Text(title).wdFont(16, .semibold).lineLimit(3).multilineTextAlignment(.leading) }
                Text(preview.host ?? preview.url).wdFont(14).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            .padding(.horizontal, 13).padding(.vertical, 10)
            .frame(width: Self.cardWidth, alignment: .leading)
        }
        .frame(width: Self.cardWidth)
        .background(.black.opacity(0.22))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    static let cardWidth: CGFloat = 250

    private var content: some View {
        HStack(spacing: 10) {
            if let data = preview.image, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 2) {
                if let title = preview.title { Text(title).wdFont(15, .semibold).lineLimit(2).multilineTextAlignment(.leading) }
                Text(preview.host ?? preview.url).wdFont(13).foregroundStyle(light ? .white.opacity(0.8) : WD.text2).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    var body: some View {
        HStack(spacing: 6) {
            if let onRemove {
                content
                Button(action: onRemove) { WDIcon(.close, 16).foregroundStyle(WD.text2).frame(width: 32, height: 32) }
                    .accessibilityLabel("Leave out the link preview")
            } else if let url = URL(string: preview.url) {
                Link(destination: url) { if large { largeContent } else { content } }.buttonStyle(.plain)
            } else {
                content
            }
        }
        .accessibilityElement(children: .contain)
    }
}
