import Photos
import PhotosUI
import SwiftUI

/// What the app may see of the photo library. The picker button always works without any of this: this is only for showing the
/// latest pictures right in the attach panel.
@MainActor @Observable
final class PhotoAccess {
    enum State { case unknown, full, limited, denied }

    var state: State = .unknown
    var assets: [PHAsset] = []

    private var watcher: LibraryWatcher?

    /// Nothing touches the photo library until the attach panel is opened: reaching for it is what makes iOS offer its
    /// "select more photos" question, and that should never come up just from opening a chat.
    func start() {
        guard watcher == nil else { return refresh() }
        refresh()
        // Pictures added through "Select more photos" (or taken, or deleted) show up at once.
        watcher = LibraryWatcher { [weak self] in Task { @MainActor in self?.refresh() } }
    }

    private static func state(of status: PHAuthorizationStatus) -> State {
        switch status {
        case .authorized: return .full
        case .limited: return .limited
        case .denied, .restricted: return .denied
        default: return .unknown
        }
    }

    func refresh() {
        state = Self.state(of: PHPhotoLibrary.authorizationStatus(for: .readWrite))
        guard state == .full || state == .limited else { assets = []; return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 40
        let found = PHAsset.fetchAssets(with: options)
        assets = (0..<found.count).map { found.object(at: $0) }
    }

    /// Asks once. After an answer iOS never asks again, so this only does something while the answer is still "not yet".
    func ask() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        state = Self.state(of: status)
        refresh()
    }

    /// This app's page in the iOS Settings app, where photo access is changed.
    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    /// With limited access: iOS's own screen for choosing which photos this app can see.
    func manage() {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene,
              let controller = scene.keyWindow?.rootViewController else { return }
        var top = controller
        while let next = top.presentedViewController { top = next }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    /// The file for a picked picture or video, ready to send.
    static func file(for asset: PHAsset) async -> PickedFile? {
        if asset.mediaType == .video {
            let url: URL? = await withCheckedContinuation { continuation in
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                // The original: left to choose, iOS may hand over a lighter copy with half the frames, and motion stutters.
                options.deliveryMode = .highQualityFormat
                PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                    continuation.resume(returning: (avAsset as? AVURLAsset)?.url)
                }
            }
            guard let url else { return nil }
            return await MediaPrep.video(at: url)
        }
        let data: Data? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        return data.flatMap { MediaPrep.photo(from: $0) }
    }
}

/// The row of latest pictures at the top of the attach panel. Tap to pick; the panel sends what is picked.
struct RecentPhotoStrip: View {
    var assets: [PHAsset]
    var onPick: (PHAsset) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(assets, id: \.localIdentifier) { asset in
                    Thumbnail(asset: asset).onTapGesture { onPick(asset) }
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 150)
    }

    private struct Thumbnail: View {
        let asset: PHAsset
        @State private var image: UIImage?

        var body: some View {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image { Image(uiImage: image).resizable().scaledToFill() } else { WD.secondary }
                }
                .frame(width: 112, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                if asset.mediaType == .video {
                    Text(clock(asset.duration)).wdFont(12, .semibold).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
                }
            }
            .frame(width: 112, height: 150)
            .contentShape(RoundedRectangle(cornerRadius: 22))
            .accessibilityLabel(asset.mediaType == .video ? "Video" : "Photo")
            .accessibilityAddTraits(.isButton)
            .task {
                let options = PHImageRequestOptions()
                options.deliveryMode = .opportunistic
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = true
                let size = CGSize(width: 340, height: 450)
                for await loaded in thumbnails(size: size, options: options) { image = loaded }
            }
        }

        private func thumbnails(size: CGSize, options: PHImageRequestOptions) -> AsyncStream<UIImage> {
            AsyncStream { continuation in
                let id = PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, info in
                    if let image { continuation.yield(image) }
                    if (info?[PHImageResultIsDegradedKey] as? Bool) != true { continuation.finish() }
                }
                continuation.onTermination = { _ in PHImageManager.default().cancelImageRequest(id) }
            }
        }

        private func clock(_ seconds: TimeInterval) -> String {
            let total = Int(seconds.rounded())
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }
}

/// Tells the app when the photo library, or what the app may see of it, changes.
final class LibraryWatcher: NSObject, PHPhotoLibraryChangeObserver {
    private let changed: () -> Void

    init(_ changed: @escaping () -> Void) {
        self.changed = changed
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    func photoLibraryDidChange(_ changeInstance: PHChange) { changed() }
}

/// A picture or video chosen in the attach panel.
struct PreviewItem: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// Full screen look at the picked picture before it goes: a way out, who it is for, a caption, and send.
struct PhotoPreview: View {
    /// A picture from the library, or a picture just taken (then `picture` is set and there is no asset).
    let asset: PHAsset?
    var picture: UIImage? = nil
    let recipient: String
    var onSend: (String, Bool) -> Void
    var onClose: () -> Void
    @State private var image: UIImage?
    @State private var caption = ""
    @State private var viewOnce = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    WDIcon(.close, 20).frame(width: 48, height: 48).background(WD.card, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    WDIcon(.send, 15)
                    Text(recipient).wdFont(16, .semibold).lineLimit(1)
                }
                .padding(.horizontal, 14).frame(height: 40).background(WD.card, in: Capsule())
                .frame(maxWidth: 220, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            ZStack {
                if let image {
                    // As large as the space allows, edge to edge.
                    Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 6).padding(.vertical, 4)
                } else {
                    ProgressView().tint(.white)
                }
                if asset?.mediaType == .video {
                    WDIcon(.play, 40).foregroundStyle(.white).shadow(radius: 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { focused = false }
            // Under the picture: who can see it how many times.
            ViewOnceToggle(on: $viewOnce)
                .onChange(of: viewOnce) { _, on in if on { caption = ""; focused = false } }
                .padding(.top, 8).padding(.bottom, 6)
            }
            // The picture stays exactly where it is: the keyboard comes up over it and only the message field moves.
            .padding(.bottom, 74)
            .ignoresSafeArea(.keyboard)
            HStack(spacing: 8) {
                TextField("Message", text: $caption,
                          prompt: Text(viewOnce ? "No message with view once" : "Message").foregroundStyle(WD.text2), axis: .vertical)
                    .wdFont(17).lineLimit(1...4).focused($focused)
                    // A picture that can be opened once goes alone, with no message.
                    .disabled(viewOnce)
                    .opacity(viewOnce ? 0.6 : 1)
                    .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 48)
                    .background(WD.card, in: RoundedRectangle(cornerRadius: 24))
                Button { onSend(viewOnce ? "" : caption.trimmingCharacters(in: .whitespacesAndNewlines), viewOnce) } label: {
                    WDIcon(.send, 24, weight: .semibold).foregroundStyle(WD.ink)
                        .frame(width: 52, height: 52).background(WD.blue, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .task {
            if let picture { image = picture; return }
            guard let asset else { return }
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let size = CGSize(width: 1600, height: 1600)
            image = await withCheckedContinuation { continuation in
                PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit, options: options) { image, _ in
                    continuation.resume(returning: image)
                }
            }
        }
    }
}
