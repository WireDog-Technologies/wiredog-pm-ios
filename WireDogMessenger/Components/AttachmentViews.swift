import QuickLook
import SwiftUI

/// One photo or file on a message.
struct AttachmentTile: View {
    let attachment: Attachment
    let outgoing: Bool
    let messageID: Message.ID
    let chatID: Chat.ID
    /// How round a picture's corners are. Zero when the bubble around it does the rounding.
    var cornerRadius: CGFloat = 14
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var previewURL: URL?
    @Environment(VoicePlayer.self) private var voice
    @State private var saved: Bool?
    @State private var viewingOnce = false
    @State private var viewOnceNote: String?
    @State private var gifData: Data?
    /// A picture that says it is far bigger than any our own app sends: not opened.
    @State private var tooLarge = false

    private var pointer: AttachmentPointer { attachment.pointer }

    private var viewOnce: Bool { pointer.viewOnce == true && (pointer.kind == .image || pointer.kind == .video) }
    private var canSave: Bool { !viewOnce && attachment.state == .ready && (pointer.kind == .image || pointer.kind == .video) }

    @ViewBuilder var body: some View {
        // Only a picture or video has a menu of its own. A voice note or file must leave a long press to the message
        // menu (reply, delete for me, delete for everyone), which a button or an empty menu would swallow.
        if canSave {
            tile.contextMenu {
                Button("Save to Photos", systemImage: "square.and.arrow.down") { Task { await save() } }
            }
        } else {
            tile
        }
    }

    @ViewBuilder private var content: some View {
        switch pointer.kind {
        case .image, .video: if viewOnce { viewOnceRow } else { picture }
        case .voice: voiceRow
        case .file: fileRow
        }
    }

    @ViewBuilder private var tapTarget: some View {
        if pointer.kind == .voice || pointer.kind == .file || viewOnce {
            content.contentShape(Rectangle()).onTapGesture(perform: tapped).accessibilityAddTraits(.isButton)
        } else {
            Button(action: tapped) { content }.buttonStyle(.plain)
        }
    }

    private var tile: some View {
        tapTarget
        .task(id: attachment.state) {
            await loadImage()
            // A picture that is not on this phone yet is fetched as it comes into view, so it appears without being asked.
            if attachment.state == .waiting, pointer.kind == .image || pointer.kind == .video {
                model.downloadFiles(of: messageID, in: chatID)
            }
        }
        .quickLookPreview($previewURL)
        .alert(viewOnceNote ?? "", isPresented: Binding(get: { viewOnceNote != nil }, set: { if !$0 { viewOnceNote = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $viewingOnce) {
            ViewOnceViewer(pointer: pointer, onOpened: {
                model.finishViewOnce(attachment, messageID: messageID, in: chatID)
            }) {
                viewingOnce = false
            }
            .environment(model)
        }
        .accessibilityLabel(label)
        .alert(saved == true ? "Saved to Photos" : "Couldn't save", isPresented: Binding(get: { saved != nil }, set: { if !$0 { saved = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(saved == true ? "" : "Allow adding to Photos in Settings, then try again.") }
    }

    private func save() async {
        guard let service = model.attachmentService, let url = try? await service.open(pointer) else { saved = false; return }
        let named = url.deletingLastPathComponent().appending(path: "\(UUID().uuidString).\(pointer.kind == .video ? "mov" : "jpg")")
        try? FileManager.default.moveItem(at: url, to: named)
        saved = await MediaPrep.saveToPhotos(named, isVideo: pointer.kind == .video)
        try? FileManager.default.removeItem(at: named)
    }

    /// A picture or video that can be opened once. It takes the place of the picture, the same shape, as a closed frosted
    /// card: nothing of the picture shows. An eye says it can be looked at; a crossed-out eye says it has been.
    private var viewOnceRow: some View {
        let opened = attachment.state == .expired
        let busy = attachment.state == .downloading || attachment.state == .uploading
        let what = pointer.kind == .video ? "video" : "photo"
        let title: String = {
            if outgoing { return opened ? "Opened" : "Sent to view once" }
            switch attachment.state {
            case .expired: return "Opened"
            case .downloading: return "Getting it\u{2026}"
            case .waiting: return "Tap to get it"
            case .failed: return "Tap to try again"
            default: return "Tap to view"
            }
        }()
        let note: String = {
            if opened { return outgoing ? "It has expired" : "Expired, can't be opened again" }
            if outgoing { return "Disappears once they open it" }
            return "A \(what) you can open once"
        }()
        // A small card, not a picture-sized one: an icon with two short lines.
        return HStack(spacing: 12) {
            ZStack {
                Circle().fill(.white.opacity(opened ? 0.06 : 0.16))
                if busy { ProgressView().tint(.white) } else { WDIcon(opened ? .eyeOff : .eye, 20) }
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).wdFont(15, .semibold)
                Text(note).wdFont(12).opacity(0.7)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 210)
        .background {
            LinearGradient(colors: opened ? [Color(hex: 0x1D242E), Color(hex: 0x181E26)] : [Color(hex: 0x3A4658), Color(hex: 0x252E3B)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .foregroundStyle(.white.opacity(opened ? 0.6 : 1))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    private var voiceRow: some View {
        let playing = voice.playingID == attachment.id
        return HStack(spacing: 10) {
            Group {
                if attachment.state == .uploading || attachment.state == .downloading { ProgressView().tint(.white) }
                else { WDIcon(playing ? .pause : .play, 16) }
            }
            .frame(width: 34, height: 34)
            .background(.white.opacity(0.2), in: Circle())
            VoiceWaveform(wave: pointer.waveform, progress: playing ? voice.progress : 0,
                          lit: outgoing ? .white : WD.blue, dim: outgoing ? .white.opacity(0.4) : WD.text2.opacity(0.5))
            Text(attachment.state == .expired ? "Unavailable" : clockLabel(pointer.duration ?? 0))
                .wdFont(14).foregroundStyle(outgoing ? .white : WD.text2)
        }
    }
    private var label: String {
        switch pointer.kind {
        case .image: return "Photo"
        case .video: return "Video"
        case .voice: return "Voice message"
        case .file: return pointer.fileName ?? "File"
        }
    }

    private var picture: some View {
        let ratio = (pointer.width ?? 4).clamped(1, 20_000), tall = (pointer.height ?? 3).clamped(1, 20_000)
        let aspect = min(max(CGFloat(ratio) / CGFloat(tall), 0.6), 1.8)
        return ZStack {
            if let gifData {
                AnimatedGIFView(data: gifData)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if tooLarge {
                Color(hex: 0x2C3948)
                VStack(spacing: 6) {
                    WDIcon(.image, 30).foregroundStyle(Color(hex: 0x8FA3B8))
                    Text("This picture is too large to show").wdFont(13).foregroundStyle(Color(hex: 0xB8C7D6))
                        .multilineTextAlignment(.center).padding(.horizontal, 12)
                }
            } else if let data = pointer.preview, let tiny = SafeImage.preview(data) {
                Image(uiImage: tiny).resizable().scaledToFill().blur(radius: 6)
            } else {
                Color(hex: 0x2C3948)
                WDIcon(.image, 40).foregroundStyle(Color(hex: 0x8FA3B8))
            }
            if pointer.kind == .video && attachment.state == .ready {
                WDIcon(.play, 22).foregroundStyle(.white).frame(width: 54, height: 54).background(.black.opacity(0.45), in: Circle())
            }
            overlay
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(width: 230)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    @ViewBuilder private var overlay: some View {
        switch attachment.state {
        case .uploading, .downloading:
            ZStack { WD.bg.opacity(0.35); ProgressView().tint(.white) }
        case .waiting where (pointer.kind == .video || pointer.kind == .image) && pointer.storedSize > AppModel.autoDownloadLimit:
            // A big picture or video waits to be asked for. It shows as one to open, never as a download.
            ZStack {
                WD.bg.opacity(0.3)
                VStack(spacing: 6) {
                    WDIcon(pointer.kind == .video ? .play : .image, 22).foregroundStyle(.white).frame(width: 54, height: 54).background(.black.opacity(0.45), in: Circle())
                    Text(size).wdFont(12).foregroundStyle(.white.opacity(0.9))
                }
            }
        case .waiting:
            // About to be fetched: the picture's own blurred preview with a small spinner, nothing about downloading.
            ZStack { WD.bg.opacity(0.2); ProgressView().tint(.white) }
        case .failed:
            ZStack {
                WD.bg.opacity(0.5)
                WDIcon(.retry, 24).foregroundStyle(.white)
            }
        case .expired:
            ZStack { WD.bg.opacity(0.7); Text("No longer available").wdFont(13).foregroundStyle(.white) }
        case .ready:
            EmptyView()
        }
    }

    private var size: String { ByteCountFormatter.string(fromByteCount: Int64(pointer.size), countStyle: .file) }

    private var fileRow: some View {
        HStack(spacing: 10) {
            WDIcon(.file, 22)
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.2), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(pointer.fileName ?? "File").wdFont(15, .semibold).lineLimit(1)
                Text(stateLine).wdFont(12).foregroundStyle(outgoing ? .white.opacity(0.8) : WD.text2)
            }
            Spacer(minLength: 0)
            if attachment.state == .uploading || attachment.state == .downloading { ProgressView().tint(.white) }
        }
        .frame(width: 230, alignment: .leading)
    }

    private var stateLine: String {
        switch attachment.state {
        case .expired: return "No longer available"
        case .failed: return "Tap to try again"
        case .waiting: return "Tap to download, \(size)"
        default: return size
        }
    }

    private func tapped() {
        switch attachment.state {
        case .ready where pointer.kind == .voice:
            Task { if let service = model.attachmentService { await voice.toggle(id: attachment.id) { try await service.open(pointer) } } }
        case .ready where viewOnce:
            if outgoing { viewOnceNote = "View-once media can't be opened again after it is sent." } else { viewingOnce = true }
        case .expired where viewOnce:
            viewOnceNote = outgoing ? "They opened it, so it has expired and can't be opened again."
                                    : "You already opened it, so it has expired and can't be opened again."
        case .ready where pointer.kind == .image || pointer.kind == .video:
            model.viewing = attachment.id
        case .ready:
            Task {
                guard let service = model.attachmentService, let url = try? await service.open(pointer) else {
                    model.attachmentProblem = "Couldn't open that file."
                    return
                }
                previewURL = url
            }
        case .waiting, .failed: model.retryDownload(of: messageID, in: chatID)
        default: break
        }
    }

    /// Photos up to a modest size are opened to show in the chat.
    private func loadImage() async {
        guard !viewOnce, attachment.state == .ready, pointer.kind == .image, image == nil, pointer.size <= 25_000_000,
              let service = model.attachmentService, let url = try? await service.open(pointer) else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        // A GIF keeps moving. Anything else is a still picture.
        if pointer.contentType == "image/gif", let data = try? Data(contentsOf: url), data.count <= 8_000_000, AnimatedGIFView.fitsInMemory(data) { gifData = data }
        image = SafeImage.load(url: url, maxSide: SafeImage.chatSide)
        if image == nil, SafeImage.isTooLarge(url: url) { tooLarge = true }
    }
}

private extension Int {
    func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(Swift.max(self, low), high) }
}
