import AVKit
import SwiftUI

/// What the full-screen viewer shows: every photo and video in the chat that is on this phone, starting at one.
struct MediaViewer: View {
    let chat: Chat
    let start: String
    var onClose: () -> Void
    @Environment(AppModel.self) private var model
    @State private var current: String
    @State private var dragged: CGFloat = 0
    @State private var zoomed = false
    @State private var loaded: [String: URL] = [:]
    @State private var notice: String?

    init(chat: Chat, start: String, onClose: @escaping () -> Void) {
        self.chat = chat
        self.start = start
        self.onClose = onClose
        _current = State(initialValue: start)
    }

    private var items: [Attachment] {
        chat.messages.flatMap(\.attachments).filter { ($0.pointer.kind == .image || $0.pointer.kind == .video) && $0.state == .ready && $0.pointer.viewOnce != true }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.7, abs(dragged) / 400)).ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(items) { item in
                    page(item).tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: dragged)
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        guard !zoomed, abs(value.translation.height) > abs(value.translation.width) else { return }
                        dragged = value.translation.height
                    }
                    .onEnded { value in
                        if !zoomed, abs(value.translation.height) > 120 { onClose() } else { withAnimation { dragged = 0 } }
                    })
            VStack {
                HStack {
                    Button(action: onClose) {
                        WDIcon(.close, 20).foregroundStyle(.white).frame(width: 44, height: 44).background(.black.opacity(0.4), in: Circle())
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                    if items.count > 1, let index = items.firstIndex(where: { $0.id == current }) {
                        Text("\(index + 1) of \(items.count)").wdFont(14).foregroundStyle(.white)
                    }
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                .padding(.horizontal, 12)
                Spacer()
                HStack(spacing: 30) {
                    if let url = loaded[current] {
                        ShareLink(item: url) { barIcon("square.and.arrow.up", "Share") }
                    }
                    Button { Task { await save() } } label: { barIcon("square.and.arrow.down", "Save to Photos") }
                        .disabled(loaded[current] == nil)
                }
                .padding(.bottom, 24)
            }
            .opacity(zoomed || abs(dragged) > 10 ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: zoomed)
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .onDisappear {
            if items.contains(where: { $0.pointer.kind == .video && loaded[$0.id] != nil }) { VideoSound.end(inCall: model.call != nil) }
            for url in loaded.values { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func barIcon(_ name: String, _ label: String) -> some View {
        Image(systemName: name).font(.system(size: 22)).foregroundStyle(.white)
            .frame(width: 52, height: 52).background(.black.opacity(0.4), in: Circle()).accessibilityLabel(label)
    }

    @ViewBuilder private func page(_ item: Attachment) -> some View {
        MediaPage(item: item, active: current == item.id, zoomed: item.id == current ? $zoomed : .constant(false)) { loaded[item.id] = $0 }
    }

    private func save() async {
        guard let url = loaded[current], let item = items.first(where: { $0.id == current }) else { return }
        let isVideo = item.pointer.kind == .video
        let copy = url.deletingLastPathComponent().appending(path: "\(UUID().uuidString).\(isVideo ? "mov" : "jpg")")
        guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
        defer { try? FileManager.default.removeItem(at: copy) }
        notice = await MediaPrep.saveToPhotos(copy, isVideo: isVideo) ? "Saved to Photos" : "Couldn't save. Allow adding to Photos in Settings."
    }
}

/// One photo or video, opened from its scrambled copy when it comes into view.
private struct MediaPage: View {
    let item: Attachment
    let active: Bool
    @Binding var zoomed: Bool
    var onLoaded: (URL) -> Void
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var url: URL?

    var body: some View {
        ZStack {
            if let image {
                ZoomableImage(image: image, zoomed: $zoomed)
            } else if let player {
                VideoPlayer(player: player)
            } else if failed {
                Text("Couldn't open this").wdFont(15).foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: active) {
            if active { await load() } else { player?.pause() }
        }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        guard image == nil, player == nil, let service = model.attachmentService else {
            if player != nil { VideoSound.begin(inCall: model.call != nil) }
            player?.play(); return
        }
        guard let opened = try? await service.open(item.pointer) else { failed = true; return }
        url = opened
        onLoaded(opened)
        if item.pointer.kind == .video {
            // The player needs a name that says what it is.
            let named = opened.deletingLastPathComponent().appending(path: "\(UUID().uuidString).mov")
            if (try? FileManager.default.moveItem(at: opened, to: named)) != nil {
                url = named
                onLoaded(named)
                player = AVPlayer(url: named)
                VideoSound.begin(inCall: model.call != nil)
                player?.play()
            } else { failed = true }
        } else if let picture = SafeImage.load(url: opened, maxSide: SafeImage.fullScreenSide) {
            image = picture
        } else { failed = true }
    }
}

/// Pinch to zoom, double-tap to zoom in and out, drag to move around when zoomed.
struct ZoomableImage: View {
    let image: UIImage
    @Binding var zoomed: Bool
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnifyGesture()
                    .onChanged { scale = min(6, max(1, settled * $0.magnification)); zoomed = scale > 1.01 }
                    .onEnded { _ in
                        settled = scale
                        if scale <= 1.01 { reset() }
                    })
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard scale > 1.01 else { return }
                        offset = CGSize(width: settledOffset.width + value.translation.width, height: settledOffset.height + value.translation.height)
                    }
                    .onEnded { _ in settledOffset = offset })
            .onTapGesture(count: 2) {
                withAnimation(.easeOut(duration: 0.2)) {
                    if scale > 1.01 { reset() } else { scale = 2.5; settled = 2.5; zoomed = true }
                }
            }
            .accessibilityLabel("Photo")
    }

    private func reset() {
        scale = 1; settled = 1; offset = .zero; settledOffset = .zero; zoomed = false
    }
}
