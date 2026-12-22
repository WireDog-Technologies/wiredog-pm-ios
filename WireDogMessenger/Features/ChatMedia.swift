import SwiftUI

// MARK: - Media, links and files

/// Everything shared in one chat, pulled out of the scroll: pictures and videos, files and voice notes, and links. A tap goes
/// to the message in the chat.
struct ChatMediaScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let chatID: Chat.ID

    private enum Section: String, CaseIterable, Identifiable {
        case media = "Media", files = "Files", links = "Links"
        var id: String { rawValue }
    }

    @State private var section: Section = .media

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Media, links and files", backTitle: "Back", onBack: router.backAction)
            Picker("Show", selection: $section) {
                ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if let chat = model.chat(chatID) {
                switch section {
                case .media: media(chat)
                case .files: files(chat)
                case .links: links(chat)
                }
            } else {
                Spacer()
            }
        }
        .wdScreen()
    }

    private func open(_ messageID: Message.ID) {
        model.jumpTo = messageID
        router.popToRoot()
        router.show(.chat(chatID))
    }

    // MARK: Media

    private struct Item: Identifiable {
        let attachment: Attachment
        let messageID: Message.ID
        let date: Date?
        var id: String { "\(messageID.uuidString)-\(attachment.id)" }
    }

    /// Newest first. A picture meant to be seen once is not kept here.
    private func items(_ chat: Chat, kinds: Set<AttachmentPointer.Kind>) -> [Item] {
        chat.messages.reversed().flatMap { message in
            message.attachments.compactMap { attachment -> Item? in
                guard kinds.contains(attachment.pointer.kind), attachment.pointer.viewOnce != true, attachment.state != .expired else { return nil }
                return Item(attachment: attachment, messageID: message.id, date: message.sentAt)
            }
        }
    }

    @ViewBuilder private func media(_ chat: Chat) -> some View {
        let found = items(chat, kinds: [.image, .video])
        if found.isEmpty {
            empty("No pictures or videos yet", "Pictures and videos shared in this chat show up here.")
        } else {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: router.isSplit ? 5 : 3), spacing: 2) {
                    ForEach(found) { item in
                        Button { open(item.messageID) } label: { MediaThumb(attachment: item.attachment) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.attachment.pointer.kind == .video ? "Video" : "Photo")
                    }
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 30)
            }
        }
    }

    // MARK: Files

    @ViewBuilder private func files(_ chat: Chat) -> some View {
        let found = items(chat, kinds: [.file, .voice])
        if found.isEmpty {
            empty("No files yet", "Files and voice notes shared in this chat show up here.")
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(found) { item in
                        let pointer = item.attachment.pointer
                        Button { open(item.messageID) } label: {
                            HStack(spacing: 12) {
                                IconTile(icon: pointer.kind == .voice ? .mic : .file, color: WD.text2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pointer.kind == .voice ? "Voice message" : (pointer.fileName ?? "File"))
                                        .wdFont(16).lineLimit(1)
                                    Text(detail(pointer, item.date)).wdFont(13).foregroundStyle(WD.text2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(WD.card, in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
    }

    private func detail(_ pointer: AttachmentPointer, _ date: Date?) -> String {
        var parts: [String] = []
        if pointer.kind == .voice, let seconds = pointer.duration { parts.append(clockLabel(seconds)) }
        else { parts.append(ByteCountFormatter.string(fromByteCount: Int64(pointer.size), countStyle: .file)) }
        if let date { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Links

    private struct LinkItem: Identifiable {
        let url: URL
        let title: String?
        let messageID: Message.ID
        let date: Date?
        var id: String { "\(messageID.uuidString)-\(url.absoluteString)" }
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private func linkItems(_ chat: Chat) -> [LinkItem] {
        var out: [LinkItem] = []
        for message in chat.messages.reversed() {
            guard case .text(let text) = message.body, !text.isEmpty else { continue }
            let whole = NSRange(text.startIndex..., in: text)
            for match in Self.detector?.matches(in: text, options: [], range: whole) ?? [] {
                guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
                let title = message.linkPreview?.url == url.absoluteString ? message.linkPreview?.title : nil
                out.append(LinkItem(url: url, title: title, messageID: message.id, date: message.sentAt))
            }
        }
        return out
    }

    @ViewBuilder private func links(_ chat: Chat) -> some View {
        let found = linkItems(chat)
        if found.isEmpty {
            empty("No links yet", "Web addresses shared in this chat show up here.")
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(found) { item in
                        Button { open(item.messageID) } label: {
                            HStack(spacing: 12) {
                                IconTile(icon: .link, color: WD.text2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title ?? (item.url.host() ?? item.url.absoluteString)).wdFont(16).lineLimit(1)
                                    Text(item.url.absoluteString).wdFont(13).foregroundStyle(WD.text2).lineLimit(1).truncationMode(.middle)
                                    if let date = item.date {
                                        Text(date.formatted(date: .abbreviated, time: .omitted)).wdFont(12).foregroundStyle(WD.text2)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(WD.card, in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { UIApplication.shared.open(item.url) } label: { Label("Open link", systemImage: "arrow.up.right.square") }
                            Button { Clipboard.copy(item.url.absoluteString) } label: { Label("Copy link", systemImage: "doc.on.doc") }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
    }

    private func empty(_ title: String, _ note: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Text(title).wdFont(18, .semibold)
            Text(note).wdFont(15).foregroundStyle(WD.text2).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
    }
}

/// One square in the media grid: the picture when it is on this phone, the small blurred one before that.
private struct MediaThumb: View {
    let attachment: Attachment
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    private var pointer: AttachmentPointer { attachment.pointer }

    var body: some View {
        Color(WD.card)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let data = pointer.preview, let tiny = SafeImage.preview(data) {
                    Image(uiImage: tiny).resizable().scaledToFill().blur(radius: 5)
                } else {
                    WDIcon(.image, 26).foregroundStyle(WD.text2)
                }
            }
            .overlay {
                if pointer.kind == .video {
                    WDIcon(.play, 20).foregroundStyle(.white)
                        .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                }
            }
            .clipped()
            .task { await load() }
    }

    private func load() async {
        guard pointer.kind == .image, attachment.state == .ready, image == nil, pointer.size <= 25_000_000,
              let service = model.attachmentService, let url = try? await service.open(pointer) else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        // Only a reduced copy is ever made, and a picture that claims to be enormous is not opened.
        guard let full = SafeImage.load(url: url, maxSide: 360) else { return }
        image = full
    }
}
