import SwiftUI
import PhotosUI
import UIKit

// MARK: - Choices

/// A color for the messages you send. One color is solid, two run from top to bottom.
struct ChatColorChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let colors: [Color]

    var style: AnyShapeStyle {
        colors.count > 1
            ? AnyShapeStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            : AnyShapeStyle(colors[0])
    }

    static let auto = ChatColorChoice(id: "auto", title: "Auto", colors: [WD.blue])
    /// What messages you receive use when nothing is chosen: the usual gray card.
    static let autoIncoming = ChatColorChoice(id: "auto", title: "Auto", colors: [WD.card])

    static let all: [ChatColorChoice] = [
        auto,
        solid("blue", "Blue", 0x2E5BE0), solid("red", "Red", 0xC2303F), solid("orange", "Orange", 0xB84A24),
        solid("olive", "Olive", 0x6B6A57), solid("green", "Green", 0x4B7A4B), solid("emerald", "Emerald", 0x3F8463),
        solid("teal", "Teal", 0x337C8E), solid("steel", "Steel", 0x3F6A9B), solid("indigo", "Indigo", 0x5B57C0),
        solid("purple", "Purple", 0x8A38BE), solid("plum", "Plum", 0x9B4073), solid("rose", "Rose", 0x87686C),
        solid("slate", "Slate", 0x70707C),
        ChatColorChoice(id: "sunset", title: "Sunset", colors: [Color(hex: 0xD98A2D), Color(hex: 0x5A1408)]),
        ChatColorChoice(id: "dusk", title: "Dusk", colors: [Color(hex: 0x33334A), Color(hex: 0x73738F)]),
        ChatColorChoice(id: "aurora", title: "Aurora", colors: [Color(hex: 0xE8606A), Color(hex: 0x4A30E0)]),
        ChatColorChoice(id: "ocean", title: "Ocean", colors: [Color(hex: 0x1F4E6C), Color(hex: 0x4A8A80)]),
        ChatColorChoice(id: "nebula", title: "Nebula", colors: [Color(hex: 0xD030D8), Color(hex: 0x2E30C0)]),
        ChatColorChoice(id: "forest", title: "Forest", colors: [Color(hex: 0x4A9078), Color(hex: 0x2E6E48)]),
    ]

    private static func solid(_ id: String, _ title: String, _ hex: UInt32) -> ChatColorChoice {
        ChatColorChoice(id: id, title: title, colors: [Color(hex: hex)])
    }
}

/// A picture behind the messages.
struct WallpaperChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let colors: [Color]

    var style: AnyShapeStyle {
        colors.count > 1
            ? AnyShapeStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            : AnyShapeStyle(colors[0])
    }

    static let none = "none"
    static let photo = "photo"

    static let presets: [WallpaperChoice] = [
        solid("crimson", "Crimson", 0x9A2D40), solid("rust", "Rust", 0x833A1F), solid("khaki", "Khaki", 0x524F42),
        solid("forest", "Forest", 0x3E5440), solid("teal", "Teal", 0x255A66), solid("navy", "Navy", 0x344B6B),
        solid("violet", "Violet", 0x5E2390), solid("wine", "Wine", 0x6B2650), solid("graphite", "Graphite", 0x4A4A55),
        WallpaperChoice(id: "dusk", title: "Dusk", colors: [Color(hex: 0x2B2B45), Color(hex: 0x5A5A8A)]),
        WallpaperChoice(id: "ember", title: "Ember", colors: [Color(hex: 0x5A1F10), Color(hex: 0xB8501F)]),
        WallpaperChoice(id: "deep", title: "Deep sea", colors: [Color(hex: 0x0F2A3A), Color(hex: 0x2A6A6A)]),
    ]

    private static func solid(_ id: String, _ title: String, _ hex: UInt32) -> WallpaperChoice {
        WallpaperChoice(id: id, title: title, colors: [Color(hex: hex)])
    }
}

// MARK: - What is chosen

/// The chat color and wallpaper. They belong to this device, are never sent anywhere, and a picture chosen as a
/// wallpaper stays in this app's own storage, out of device backups.
@Observable
final class ChatAppearance {
    static let shared = ChatAppearance()

    private enum Key {
        static let color = "chatColor"
        static let incomingColor = "chatColorReceived"
        static let wallpaper = "chatWallpaper"
    }

    var colorID: String { didSet { UserDefaults.standard.set(colorID, forKey: Key.color) } }
    var incomingColorID: String { didSet { UserDefaults.standard.set(incomingColorID, forKey: Key.incomingColor) } }
    var wallpaperID: String { didSet { UserDefaults.standard.set(wallpaperID, forKey: Key.wallpaper) } }
    private(set) var photo: UIImage?

    init() {
        colorID = UserDefaults.standard.string(forKey: Key.color) ?? ChatColorChoice.auto.id
        incomingColorID = UserDefaults.standard.string(forKey: Key.incomingColor) ?? ChatColorChoice.auto.id
        wallpaperID = UserDefaults.standard.string(forKey: Key.wallpaper) ?? WallpaperChoice.none
        photo = UIImage(contentsOfFile: Self.photoURL.path)
        if wallpaperID == WallpaperChoice.photo && photo == nil { wallpaperID = WallpaperChoice.none }
    }

    var color: ChatColorChoice { ChatColorChoice.all.first { $0.id == colorID } ?? .auto }
    var outgoingStyle: AnyShapeStyle { color.style }

    /// The color of messages you receive. Auto is the usual gray.
    var incomingColor: ChatColorChoice {
        incomingColorID == ChatColorChoice.auto.id ? .autoIncoming : (ChatColorChoice.all.first { $0.id == incomingColorID } ?? .autoIncoming)
    }
    var incomingStyle: AnyShapeStyle { incomingColor.style }

    private static var photoURL: URL {
        URL.applicationSupportDirectory.appending(path: "wallpaper.jpg")
    }

    /// Keeps a chosen picture, scaled down to what a phone screen needs. False if it couldn't be used.
    func setPhoto(_ data: Data) -> Bool {
        guard let image = UIImage(data: data) else { return false }
        return setPhoto(image)
    }

    func setPhoto(_ image: UIImage) -> Bool {
        let longest: CGFloat = 1600
        let scale = min(1, longest / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = scaled.jpegData(compressionQuality: 0.8) else { return false }
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            var url = Self.photoURL
            try jpeg.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch { return false }
        photo = scaled
        wallpaperID = WallpaperChoice.photo
        return true
    }

    /// Whether a wallpaper is chosen, so the bars around the messages must not cut it with a hard edge.
    var hasWallpaper: Bool { wallpaperID != WallpaperChoice.none }

    /// Back to the defaults, and the picture removed. For wiping the app and deleting the account.
    func reset() {
        try? FileManager.default.removeItem(at: Self.photoURL)
        photo = nil
        colorID = ChatColorChoice.auto.id
        incomingColorID = ChatColorChoice.auto.id
        wallpaperID = WallpaperChoice.none
    }
}

/// The wallpaper, filling whatever it is put behind.
struct WallpaperView: View {
    private let look = ChatAppearance.shared

    var body: some View {
        Group {
            if look.wallpaperID == WallpaperChoice.photo, let photo = look.photo {
                Color.clear.overlay { Image(uiImage: photo).resizable().scaledToFill() }.clipped()
            } else if let choice = WallpaperChoice.presets.first(where: { $0.id == look.wallpaperID }) {
                Rectangle().fill(choice.style)
            } else {
                WD.bg
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Preview

/// A few sample bubbles on the chosen wallpaper, in the chosen color. Shown on the Appearance page and while picking a color.
struct ChatPreview: View {
    var incoming = "Here's a preview of the chat color."
    var outgoing = "The color is visible to only you."
    private let look = ChatAppearance.shared

    var body: some View {
        VStack(spacing: 14) {
            Text("Today").wdFont(13).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(.black.opacity(0.35), in: Capsule())
            VStack(spacing: 10) {
                bubble(incoming, outgoing: false)
                bubble(outgoing, outgoing: true)
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background { WallpaperView() }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(WD.border, lineWidth: 1) }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private func bubble(_ text: String, outgoing: Bool) -> some View {
        Text(text).wdFont(16)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background(outgoing ? look.outgoingStyle : look.incomingStyle, in: bubbleShape(outgoing: outgoing))
            .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
    }
}

// MARK: - Chat color

/// One screen for both colors: the messages you send, and the messages you receive.
struct ChatColorScreen: View {
    /// True for the color of messages you receive.
    var incoming = false
    private let look = ChatAppearance.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 4)

    var body: some View {
        SettingsPage(title: incoming ? "Recipient Chat Color" : "Sender Chat Color", spacing: 14) {
            ChatPreview()
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(ChatColorChoice.all) { choice in
                    let selected = (incoming ? look.incomingColorID : look.colorID) == choice.id
                    Button { if incoming { look.incomingColorID = choice.id } else { look.colorID = choice.id } } label: {
                        ZStack {
                            Circle().fill(incoming && choice.id == ChatColorChoice.auto.id ? ChatColorChoice.autoIncoming.style : choice.style)
                                .overlay { if incoming && choice.id == ChatColorChoice.auto.id { Circle().strokeBorder(WD.border, lineWidth: 1) } }
                                .frame(width: 60, height: 60)
                            if choice.id == ChatColorChoice.auto.id { Text("auto").wdFont(16) }
                        }
                        .padding(5)
                        .overlay { if selected { Circle().strokeBorder(.white, lineWidth: 3) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .background(WD.card, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
            Footnote(text: incoming ? "The color of messages you receive. Only you see it." : "The color of messages you send. Only you see it.", centered: true)
        }
    }
}

// MARK: - Wallpaper

struct WallpaperScreen: View {
    private let look = ChatAppearance.shared
    @State private var picked: PhotosPickerItem?
    @State private var failed = false
    @State private var editing: PhotoToEdit?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    /// A very large photo is brought down first, so moving and zooming it stays smooth.
    private static func limited(_ image: UIImage) -> UIImage {
        let longest: CGFloat = 2400
        let scale = min(1, longest / max(image.size.width, image.size.height))
        guard scale < 1 else { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    var body: some View {
        SettingsPage(title: "Wallpaper", spacing: 12) {
            ListGroup {
                PhotosPicker(selection: $picked, matching: .images) {
                    HStack(spacing: 12) {
                        IconTile(icon: .image)
                        Text("Choose from Photos").wdFont(17)
                        Spacer(minLength: 0)
                        WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
                    }
                    .listRow()
                }
                .buttonStyle(.plain)
            }
            SectionTitle(text: "Presets")
            LazyVGrid(columns: columns, spacing: 10) {
                tile(id: WallpaperChoice.none, title: "Default") { Rectangle().fill(WD.bg) }
                if let photo = look.photo {
                    tile(id: WallpaperChoice.photo, title: "Your photo") {
                        Color.clear.overlay { Image(uiImage: photo).resizable().scaledToFill() }.clipped()
                    }
                }
                ForEach(WallpaperChoice.presets) { choice in
                    tile(id: choice.id, title: choice.title) { Rectangle().fill(choice.style) }
                }
            }
            .padding(14)
            .background(WD.card, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 16)
            Footnote(text: "Your wallpaper is only visible to you and stays on this device.", centered: true)
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    editing = PhotoToEdit(image: Self.limited(image))
                } else { failed = true }
            }
        }
        .alert("Couldn't use that photo", isPresented: $failed) { Button("OK", role: .cancel) {} }
        .fullScreenCover(item: $editing) { item in
            WallpaperPhotoEditor(image: item.image) { result in
                editing = nil
                if let result, !look.setPhoto(result) { failed = true }
            }
        }
    }

    private func tile<Fill: View>(id: String, title: String, @ViewBuilder fill: () -> Fill) -> some View {
        let selected = look.wallpaperID == id
        return Button { look.wallpaperID = id } label: {
            fill()
                .aspectRatio(0.55, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? .white : WD.border, lineWidth: selected ? 3 : 1) }
                .overlay(alignment: .bottomTrailing) {
                    if selected {
                        WDIcon(.check, 12, weight: .bold).foregroundStyle(.black)
                            .frame(width: 22, height: 22).background(.white, in: Circle()).padding(8)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Bars around the messages

/// The top bar and the composer. With the default look they are plain; with a wallpaper they fade into it instead of
/// ending in a hard line.
struct ChatBarBackground: ViewModifier {
    /// Which side of the screen the bar is on.
    let edge: VerticalEdge
    private let look = ChatAppearance.shared

    func body(content: Content) -> some View {
        if look.hasWallpaper {
            content.background {
                LinearGradient(colors: [.black.opacity(0.5), .clear],
                               startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
                    .ignoresSafeArea(edges: edge == .top ? .top : .bottom)
            }
        } else if edge == .bottom {
            content.background(WD.bg).overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
        } else {
            content.overlay(alignment: .bottom) { Rectangle().fill(WD.border).frame(height: 1) }
        }
    }
}

// MARK: - Placing a photo

struct PhotoToEdit: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Move, zoom and blur a photo before it becomes the wallpaper. What is on screen is what is kept.
struct WallpaperPhotoEditor: View {
    let image: UIImage
    var onDone: (UIImage?) -> Void
    private let look = ChatAppearance.shared

    @State private var blur = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                canvas(size)
                    .contentShape(Rectangle())
                    .gesture(drag(size).simultaneously(with: zoom(size)))
                VStack {
                    topBar(size)
                    Spacer()
                    blurToggle
                }
                .padding(.bottom, 12)
                samples
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .background(.black)
        .foregroundStyle(.white)
    }

    // MARK: Picture

    private func cover(_ size: CGSize) -> CGSize {
        let fit = max(size.width / image.size.width, size.height / image.size.height)
        return CGSize(width: image.size.width * fit, height: image.size.height * fit)
    }

    /// The picture always covers the whole screen: it can't be dragged or shrunk past its edges.
    private func clamped(_ value: CGSize, _ size: CGSize, scale: CGFloat) -> CGSize {
        let base = cover(size)
        let x = max(0, (base.width * scale - size.width) / 2)
        let y = max(0, (base.height * scale - size.height) / 2)
        return CGSize(width: min(max(value.width, -x), x), height: min(max(value.height, -y), y))
    }

    private func canvas(_ size: CGSize) -> some View {
        let base = cover(size)
        return Image(uiImage: image)
            .resizable()
            .frame(width: base.width * scale, height: base.height * scale)
            .offset(offset)
            .blur(radius: blur ? 22 : 0)
            // A little extra, so a blurred edge never shows the black behind.
            .scaleEffect(blur ? 1.1 : 1)
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                offset = clamped(CGSize(width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height), size, scale: scale)
            }
            .onEnded { _ in lastOffset = offset }
    }

    private func zoom(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(lastScale * value.magnification, 1), 4)
                offset = clamped(offset, size, scale: scale)
            }
            .onEnded { _ in
                lastScale = scale
                lastOffset = offset
            }
    }

    // MARK: Controls

    private func topBar(_ size: CGSize) -> some View {
        ZStack {
            Text("Preview").wdFont(20, .bold)
            HStack {
                Button { onDone(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Cancel")
                Spacer()
                Button { onDone(render(size)) } label: {
                    Image(systemName: "checkmark").font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44).background(WD.blue, in: Circle())
                }
                .accessibilityLabel("Use as wallpaper")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 58)
        .padding(.bottom, 10)
        .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
    }

    private var blurToggle: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { blur.toggle() } } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().strokeBorder(WD.blue, lineWidth: 2).frame(width: 22, height: 22)
                    if blur { Circle().fill(WD.blue).frame(width: 22, height: 22)
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                }
                Text("Blur Photo").wdFont(18, .semibold)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.black.opacity(0.7), in: Capsule())
        }
        .accessibilityAddTraits(blur ? .isSelected : [])
    }

    /// What a chat will look like on it.
    private var samples: some View {
        VStack(spacing: 12) {
            Text("Today").wdFont(13, .semibold)
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(.black.opacity(0.6), in: Capsule())
            bubble("Pinch to zoom, drag to adjust.", outgoing: false)
            bubble("Set wallpaper for all chats.", outgoing: true)
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bubble(_ text: String, outgoing: Bool) -> some View {
        Text(text).wdFont(16)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background(outgoing ? look.outgoingStyle : AnyShapeStyle(.black.opacity(0.75)), in: bubbleShape(outgoing: outgoing))
            .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
    }

    /// The picture as placed, at the size of the screen.
    private func render(_ size: CGSize) -> UIImage? {
        let renderer = ImageRenderer(content: canvas(size).frame(width: size.width, height: size.height))
        renderer.scale = 2
        return renderer.uiImage
    }
}
