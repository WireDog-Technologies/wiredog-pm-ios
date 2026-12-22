import SwiftUI

/// Wraps a picture so a full-screen cover can be opened for it.
struct CropRequest: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Pick which part of a picture becomes the profile photo: pinch to zoom, drag to move, and the circle shows what
/// will be kept.
struct AvatarCropper: View {
    let image: UIImage
    var onDone: (UIImage?) -> Void

    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    init(image: UIImage, onDone: @escaping (UIImage?) -> Void) {
        self.image = AvatarCrop.prepared(image)
        self.onDone = onDone
    }

    var body: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width - 40, 340, proxy.size.height - 40)
            let scale = AvatarCrop.fill(imageSize: image.size, diameter: diameter) * zoom
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * scale, height: image.size.height * scale)
                    .offset(offset)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    .accessibilityLabel("Picture to crop")
                // Everything outside the circle is dimmed.
                Canvas { context, size in
                    var path = Path(CGRect(origin: .zero, size: size))
                    path.addEllipse(in: CGRect(x: (size.width - diameter) / 2, y: (size.height - diameter) / 2, width: diameter, height: diameter))
                    context.fill(path, with: .color(.black.opacity(0.62)), style: FillStyle(eoFill: true))
                    context.stroke(Path(ellipseIn: CGRect(x: (size.width - diameter) / 2, y: (size.height - diameter) / 2, width: diameter, height: diameter)),
                                   with: .color(.white.opacity(0.9)), lineWidth: 2)
                }
                .allowsHitTesting(false)
            }
            .onAppear { lastDiameter = diameter }
            .onChange(of: diameter) { _, new in lastDiameter = new }
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        zoom = AvatarCrop.clamp(zoom: baseZoom * value.magnification)
                        offset = AvatarCrop.clamp(offset: baseOffset, imageSize: image.size, diameter: diameter, zoom: zoom)
                    }
                    .onEnded { _ in baseZoom = zoom; baseOffset = offset })
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        offset = AvatarCrop.clamp(offset: CGSize(width: baseOffset.width + value.translation.width,
                                                                  height: baseOffset.height + value.translation.height),
                                                  imageSize: image.size, diameter: diameter, zoom: zoom)
                    }
                    .onEnded { _ in baseOffset = offset })
            .onTapGesture(count: 2) {
                withAnimation(.easeOut(duration: 0.2)) {
                    zoom = zoom > 1.01 ? 1 : 2.5
                    baseZoom = zoom
                    offset = AvatarCrop.clamp(offset: offset, imageSize: image.size, diameter: diameter, zoom: zoom)
                    baseOffset = offset
                }
            }
        }
        // The buttons sit inside the safe area: a title below the clock, the actions above the home bar.
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("Move and zoom").wdFont(20, .semibold).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 14).background(Color.black)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button("Cancel") { onDone(nil) }.frame(minWidth: 90, minHeight: 52, alignment: .leading)
                Spacer()
                Button("Reset") { withAnimation { zoom = 1; baseZoom = 1; offset = .zero; baseOffset = .zero } }
                    .foregroundStyle(.white.opacity(0.85)).frame(minHeight: 52)
                Spacer()
                Button("Choose") { onDone(chosen) }.fontWeight(.semibold).frame(minWidth: 90, minHeight: 52, alignment: .trailing)
            }
            .font(.system(size: 20))
            .padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 34)
            .foregroundStyle(.white)
            .background(Color.black)
        }
        .background(Color.black.ignoresSafeArea())
    }

    /// The part inside the circle, at the size the circle had on screen.
    @State private var lastDiameter: CGFloat = 300
    private var chosen: UIImage? { result(diameter: lastDiameter) }

    private func result(diameter: CGFloat) -> UIImage? {
        let rect = AvatarCrop.rect(imageSize: image.size, diameter: diameter, zoom: zoom, offset: offset)
        return AvatarCrop.cropped(image, to: rect)
    }
}
