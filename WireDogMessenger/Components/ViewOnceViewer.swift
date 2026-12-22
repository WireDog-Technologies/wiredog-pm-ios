import AVKit
import SwiftUI

/// Shows a view-once photo or video, full screen. Closing it is what uses it up: the caller then deletes it from this
/// phone and tells the sender it was opened. Nothing here saves or shares it.
struct ViewOnceViewer: View {
    let pointer: AttachmentPointer
    /// It opened: from now on it is used up, even if the app is closed without tapping Close. Not called if it fails to open.
    var onOpened: () -> Void = {}
    let onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var fileURL: URL?
    @State private var failed = false
    @State private var zoomed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                // Pinch, double-tap and drag, like any other photo.
                ZoomableImage(image: image, zoomed: $zoomed).ignoresSafeArea(edges: .bottom)
            } else if let player {
                VideoPlayer(player: player).ignoresSafeArea()
            } else if failed {
                Text("Couldn't open this").wdFont(17).foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
            VStack {
                HStack {
                    Button(action: close) {
                        WDIcon(.close, 20).foregroundStyle(.white).frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle())
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                    Text("View once").wdFont(14, .semibold).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 32).background(.black.opacity(0.5), in: Capsule())
                }
                .padding(.horizontal, 16).padding(.top, 8)
                Spacer()
            }
        }
        .task { await load() }
        .onDisappear { cleanUp() }
    }

    private func load() async {
        guard let service = model.attachmentService, let url = try? await service.open(pointer) else { failed = true; return }
        if pointer.kind == .video {
            fileURL = url
            let made = AVPlayer(url: url)
            player = made
            VideoSound.begin(inCall: model.call != nil)
            made.play()
            onOpened()
        } else {
            image = SafeImage.load(url: url, maxSide: SafeImage.fullScreenSide)
            try? FileManager.default.removeItem(at: url)
            if image == nil { failed = true } else { onOpened() }
        }
    }

    private func cleanUp() {
        player?.pause()
        if player != nil { VideoSound.end(inCall: model.call != nil) }
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    private func close() {
        cleanUp()
        onDone()
    }
}

/// The switch for sending a picture that can be opened only once. A labeled pill that says what will happen: "View
/// unlimited" by default, and blue "View once" when on, with a line the first time that explains it.
struct ViewOnceToggle: View {
    @Binding var on: Bool
    var dark = false
    @State private var explained = false

    var body: some View {
        Button {
            on.toggle()
            Haptic.light()
            if on { explained = true; Task { try? await Task.sleep(for: .seconds(3)); explained = false } }
        } label: {
            HStack(spacing: 6) {
                WDIcon(on ? .eye : .infinity, 18)
                Text(on ? "View once" : "View unlimited").wdFont(15, .semibold)
            }
            .foregroundStyle(on ? WD.ink : .white)
            .padding(.horizontal, 14).frame(height: 40)
            .background(on ? WD.blue : (dark ? Color.black.opacity(0.45) : WD.card), in: Capsule())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if explained {
                Text("It disappears after they open it")
                    .wdFont(13, .semibold).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(WD.alertBackground, in: RoundedRectangle(cornerRadius: 12))
                    .fixedSize()
                    .offset(y: -46)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: explained)
        .accessibilityLabel(on ? "View once" : "View unlimited")
        .accessibilityHint("The picture can be opened one time, then it is gone")
    }
}
