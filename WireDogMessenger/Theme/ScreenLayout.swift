import SwiftUI

extension View {
    /// Full-screen container. Design bottom paddings are measured from the
    /// physical bottom edge, so screens extend under the home indicator.
    ///
    /// On a wide display (iPad, Mac) the content is one centered column, as wide as a large phone held upright and no wider,
    /// so buttons, fields and rows are not stretched across the screen. The background still fills it. Chat, calls and the
    /// tab lists pass `wide: true`: they lay themselves out for the space they have. On an iPhone nothing changes.
    func wdScreen(_ background: Color = WD.bg, wide: Bool = false) -> some View {
        self
            .frame(maxWidth: wide ? .infinity : WD.columnWidth, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // The blank areas beside the column pass scrolling on to the screen's scroll view.
            .overlay { if !wide { ScrollSides() } }
            .foregroundStyle(.white)
            .ignoresSafeArea(.container, edges: .bottom)
            .background(background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
    }
}

/// Fills the available height and scrolls only when the content does not fit
/// (small devices or large text sizes).
struct FillScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
