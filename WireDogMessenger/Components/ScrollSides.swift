import SwiftUI
import UIKit

/// On a wide display a screen's content is a centered column, so the blank areas either side are not part of its scroll view
/// and a scroll with the cursor there did nothing. These two areas catch scroll gestures (a trackpad, a wheel, a pointer on
/// an iPad) and pass them to the screen's scroll view.
struct ScrollSides: View {
    var body: some View {
        GeometryReader { proxy in
            let side = max(0, (proxy.size.width - WD.columnWidth) / 2)
            if side > 1 {
                HStack(spacing: 0) {
                    ScrollForwarder().frame(width: side)
                    Spacer(minLength: 0)
                    ScrollForwarder().frame(width: side)
                }
            }
        }
    }
}

private struct ScrollForwarder: UIViewRepresentable {
    func makeUIView(context: Context) -> ForwardingView { ForwardingView() }
    func updateUIView(_ view: ForwardingView, context: Context) {}

    final class ForwardingView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            let pan = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
            // Only scrolling (trackpad, wheel, pointer), never a finger or a click.
            pan.allowedScrollTypesMask = .all
            pan.allowedTouchTypes = []
            pan.maximumNumberOfTouches = 0
            addGestureRecognizer(pan)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @objc private func scrolled(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .began || pan.state == .changed else { return }
            let move = pan.translation(in: self)
            pan.setTranslation(.zero, in: self)
            guard let scroll = target() else { return }
            let top = -scroll.adjustedContentInset.top
            let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.contentOffset.y = min(max(scroll.contentOffset.y - move.y, top), bottom)
        }

        /// The tallest scroll view of the screen that is not itself one of these areas: the one with the content.
        private func target() -> UIScrollView? {
            guard let window else { return nil }
            var best: UIScrollView?
            func visit(_ view: UIView) {
                if let scroll = view as? UIScrollView, !(scroll is UITextView), scroll.isScrollEnabled,
                   scroll.contentSize.height > scroll.bounds.height + 1 {
                    let frame = scroll.convert(scroll.bounds, to: window)
                    let mine = convert(bounds, to: window)
                    // Beside this area, at the same height, and not the whole screen's backdrop.
                    if frame.maxY > mine.minY, frame.minY < mine.maxY, frame.width < window.bounds.width - 1,
                       best == nil || frame.height > best!.convert(best!.bounds, to: window).height {
                        best = scroll
                    }
                }
                view.subviews.forEach(visit)
            }
            visit(window)
            return best
        }
    }
}
