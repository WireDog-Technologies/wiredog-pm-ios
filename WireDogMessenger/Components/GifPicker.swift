import ImageIO
import SwiftUI

/// Plays an animated GIF from its data.
struct AnimatedGIFView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = Self.animated(from: data)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {}

    /// Whether all the frames of this GIF, each reduced to 512 pixels, fit in the memory set aside for them.
    static func fitsInMemory(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return fitsInMemory(source: source, frames: min(CGImageSourceGetCount(source), 120))
    }

    private static func fitsInMemory(source: CGImageSource, frames: Int) -> Bool {
        guard let size = SafeImage.dimensions(source), size.width * size.height <= SafeImage.maxPixels else { return false }
        let scale = min(1, 512.0 / Double(max(size.width, size.height)))
        let bytes = Double(size.width) * scale * Double(size.height) * scale * 4 * Double(max(frames, 1))
        return bytes <= Double(SafeImage.gifBytes)
    }

    /// The frames of a GIF, as one image that animates. A cap on frames keeps a long one from filling memory.
    static func animated(from data: Data, maxFrames: Int = 120) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = min(CGImageSourceGetCount(source), maxFrames)
        // Too large to hold as frames: the first picture, reduced, stands still.
        guard count > 1, fitsInMemory(source: source, frames: count) else { return SafeImage.load(data: data, maxSide: SafeImage.chatSide) }
        var frames: [UIImage] = []
        var total = 0.0
        for index in 0..<count {
            // Each frame no bigger than it is shown.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 512]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { continue }
            frames.append(UIImage(cgImage: image))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            total += delay < 0.02 ? 0.1 : delay
        }
        return UIImage.animatedImage(with: frames, duration: max(total, 0.1))
    }
}

/// The GIF picker: trending to start with, search as you type, tap one to send it.
struct GifPicker: View {
    let service: GifService
    var onPick: (PickedFile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var items: [GifItem] = []
    @State private var loading = true
    @State private var failure: GifError?
    @State private var sending: GifItem?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                WDIcon(.search, 18).foregroundStyle(WD.text2)
                TextField("Search GIPHY", text: $query, prompt: Text("Search GIPHY").foregroundStyle(WD.text2))
                    .wdFont(17).focused($focused).submitLabel(.search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { WDIcon(.close, 16).foregroundStyle(WD.text2) }.accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14).frame(height: 44)
            .background(WD.secondary, in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
            ZStack {
                if let failure { problem(failure) }
                else if loading && items.isEmpty { ProgressView().tint(.white) }
                else if items.isEmpty { Text("No GIFs found").wdFont(16).foregroundStyle(WD.text2) }
                else { grid }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("Powered By GIPHY").wdFont(12, .semibold).foregroundStyle(WD.text2).padding(.vertical, 8)
        }
        .wdScreen()
        .presentationDetents([.medium, .large])
        .task(id: query) {
            // A pause after typing, so each letter does not cost a search.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    private var grid: some View {
        ScrollView {
            // Two columns, each picture at its own shape.
            HStack(alignment: .top, spacing: 6) {
                ForEach(0..<2, id: \.self) { column in
                    LazyVStack(spacing: 6) {
                        ForEach(items.enumerated().filter { $0.offset % 2 == column }.map(\.element)) { item in
                            Button { pick(item) } label: { GifCell(service: service, item: item, busy: sending == item) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("GIF")
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func problem(_ error: GifError) -> some View {
        VStack(spacing: 10) {
            Text(error == .refused ? "Too many searches right now" : "GIFs aren't available right now")
                .wdFont(17, .semibold)
            Text("Try again in a little while.").wdFont(15).foregroundStyle(WD.text2)
            LinkButton(title: "Try again") { Task { await load() } }
        }
        .multilineTextAlignment(.center).padding(24)
    }

    private func load() async {
        loading = true
        failure = nil
        do {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = text.isEmpty ? try await service.trending() : try await service.search(text)
            guard !Task.isCancelled else { return }
            items = found
        } catch let error as GifError {
            if !Task.isCancelled { failure = error; items = [] }
        } catch {
            if !Task.isCancelled { failure = .unreachable }
        }
        loading = false
    }

    private func pick(_ item: GifItem) {
        guard sending == nil else { return }
        sending = item
        Task {
            defer { sending = nil }
            do {
                let url = try await service.download(item)
                let file = PickedFile(url: url, description: AttachmentDescription(
                    kind: .image, contentType: "image/gif", fileName: nil, width: item.width, height: item.height,
                    duration: nil, preview: nil))
                onPick(file)
                dismiss()
            } catch { failure = (error as? GifError) ?? .unreachable }
        }
    }
}

private struct GifCell: View {
    let service: GifService
    let item: GifItem
    let busy: Bool
    @State private var data: Data?

    var body: some View {
        ZStack {
            WD.secondary
            if let data { AnimatedGIFView(data: data) }
            if busy { Color.black.opacity(0.4); ProgressView().tint(.white) }
        }
        .aspectRatio(CGFloat(item.width) / CGFloat(max(item.height, 1)), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task { data = try? await service.data(for: item.previewURL) }
    }
}
