import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum ComposerMode: Equatable {
    case idle, recording
    /// Slid up to lock: recording carries on with the finger lifted.
    case recordingLocked
    /// A finished recording waiting to be played, sent or deleted.
    case voiceDraft
}

// MARK: - 11 and 14 Conversation

/// One screen for direct (11), group (14) and two-column conversations.
struct ConversationScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let chatID: Chat.ID

    @State private var confirmEveryone: Message.ID?
    @State private var deleteFailed = false
    /// Choosing several messages to delete.
    @State private var selecting = false
    @State private var selected: Set<Message.ID> = []
    @State private var choosingDelete = false
    @State private var confirmDeleteAll = false
    /// The message a reaction from the full emoji list is for.
    @State private var emojiTarget: Message.ID?
    @State private var context: ComposerContext?
    @State private var editFailed = false
    @State private var draft: String
    @State private var mode: ComposerMode
    /// The attach panel is up, standing where the keyboard would be (the message box's own input view). The + shows an X.
    @State private var attachOpen: Bool
    @State private var pickingPhotos = false
    /// iPad and Mac: the small menu over the + (the iPhone uses the panel in the keyboard's place instead).
    @State private var showAttachMenu = false
    @State private var pickingGif = false
    @State private var takingPicture = false
    @State private var pickingFile = false
    @State private var photoAccess = PhotoAccess()
    @State private var previewing: PreviewItem?
    @State private var managingPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var recorder = VoiceRecorder()
    @State private var preview: LinkPreview?
    @State private var previewDismissed: String?
    @State private var menuMessageID: Message.ID?
    @State private var flashID: Message.ID?
    /// The message box has the cursor: the keyboard or the attach panel is up.
    @State private var composing: Bool
    @Environment(\.scenePhase) private var scenePhase
    /// For a moment after the chat comes into view, while its size is still settling, the newest message is kept at the bottom.
    @State private var settling = false
    /// The person started scrolling: the settling stops at once, so it never pulls them back down.
    @State private var userScrolled = false
    /// The message the "N unread messages" line sits above, and how many were unread when the chat was opened.
    @State private var unreadDividerID: Message.ID?
    @State private var unreadAtOpen = 0
    /// Opening a chat with unread messages scrolls to that line, once.
    @State private var openedAtDivider = false
    @State private var settlingAtDivider = false
    /// How far the end of the list is below the bottom of the screen: when it is far, the scroll-to-latest button shows.
    @State private var distanceFromBottom: CGFloat = 0
    /// How many messages the chat had the last time the list was at the bottom, so the button can count the ones since.
    @State private var countAtBottom = 0
    /// Swipe to reply: which row is being dragged, and how far.
    @State private var swipeID: Message.ID?
    @State private var swipeX: CGFloat = 0
    /// Searching inside this chat.
    @State private var searching = false
    @State private var query = ""
    @State private var searchIndex = 0
    @FocusState private var searchFocused: Bool
    /// People chosen from the @ list for the message being written: their names with their accounts.
    @State private var pendingMentions: [String: String] = [:]

    init(chatID: Chat.ID, draft: String = "", mode: ComposerMode = .idle,
         attachOpen: Bool = false, menuMessageID: Message.ID? = nil) {
        self.chatID = chatID
        _draft = State(initialValue: draft)
        _mode = State(initialValue: mode)
        _attachOpen = State(initialValue: attachOpen)
        _composing = State(initialValue: attachOpen)
        _menuMessageID = State(initialValue: menuMessageID)
    }

    var body: some View {
        if let chat = model.chat(chatID) {
            VStack(spacing: 0) {
                if selecting { selectionHeader(chat) } else if searching { searchBar(chat) } else { header(chat) }
                if chat.isGroup, model.call == nil, let ongoing = model.joinableCall(in: chat.id), let groupID = chat.groupID {
                    Button { model.joinGroupCall(groupID) } label: {
                        HStack(spacing: 8) {
                            WDIcon(ongoing.video ? .video : .phone, 18)
                            Text("A call may still be going. Join").wdFont(15, .semibold)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(WD.bg)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(WD.green)
                    }
                    .accessibilityLabel("Join the group call")
                }
                if model.keyCheckLines.contains(chat.id) {
                    KeyCheckLine(name: chat.shownName) { router.push(.keyCheck(chat.id)) }
                }
                messages(chat)
                    .onAppear { model.updateKeyCheckLine(chat.id) }
                    .overlay { messageMenu(chat) }
                    .overlay { attachMenu }
                    .overlay(alignment: .bottomLeading) { mentionPicker(chat) }
                    .simultaneousGesture(TapGesture().onEnded { if attachOpen { hidePanel() } })
                    .photosPicker(isPresented: $pickingPhotos, selection: $pickedPhotos, maxSelectionCount: 30, matching: .any(of: [.images, .videos]),
                                  preferredItemEncoding: .current)
                    .onChange(of: pickedPhotos) { _, items in
                        guard !items.isEmpty else { return }
                        pickedPhotos = []
                        Task {
                            var files: [PickedFile] = []
                            for item in items {
                                if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                                    if let movie = try? await item.loadTransferable(type: PickedMovie.self), let file = await MediaPrep.video(at: movie.url) {
                                        files.append(file)
                                    } else { model.attachmentProblem = "A video was too large. The limit is 100 MB." }
                                } else if let data = try? await item.loadTransferable(type: Data.self), let file = MediaPrep.photo(from: data) {
                                    files.append(file)
                                }
                            }
                            sendPicked(files)
                        }
                    }
                    .fullScreenCover(isPresented: Binding(get: { model.viewing != nil }, set: { if !$0 { model.viewing = nil } })) {
                        if let start = model.viewing { MediaViewer(chat: chat, start: start) { model.viewing = nil }.environment(model) }
                    }
                    .fullScreenCover(item: $previewing) { item in
                        PhotoPreview(asset: item.asset, recipient: chat.shownName,
                                     onSend: { sendPreviewed(item, caption: $0, viewOnce: $1) }, onClose: { previewing = nil })
                    }
                    .sheet(isPresented: $pickingGif) {
                        if let service = GifService.current { GifPicker(service: service) { sendPicked([$0]) } }
                    }
                    .fullScreenCover(isPresented: $takingPicture) {
                        ChatCameraView(recipient: chat.shownName) { files, caption, once in
                            model.sendFiles(files, caption: caption, to: chatID, viewOnce: once)
                        }
                    }
                    .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                        guard case .success(let urls) = result else { return }
                        let files = urls.compactMap(MediaPrep.file(at:))
                        if files.count < urls.count { model.attachmentProblem = "A file was too large. The limit is 100 MB." }
                        sendPicked(files)
                    }
                    .alert("Couldn't send", isPresented: Binding(get: { model.attachmentProblem != nil }, set: { if !$0 { model.attachmentProblem = nil } })) {
                        Button("OK", role: .cancel) {}
                    } message: { Text(model.attachmentProblem ?? "") }
                if selecting {
                    selectionBar(chat)
                } else if let note = model.cannotWriteNote(in: chat) {
                    Text(note)
                        .wdFont(15)
                        .foregroundStyle(WD.text2)
                        .multilineTextAlignment(.center)
                        .padding(16)
                        .frame(maxWidth: .infinity)
                        .background(WD.bg)
                        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
                } else {
                    if let preview, context == nil {
                        LinkPreviewCard(preview: preview, onRemove: { previewDismissed = preview.url; self.preview = nil })
                            .padding(.horizontal, 12).padding(.top, 6)
                            .background(WD.bg)
                    }
                    composer
                }
            }
            .animation(.easeOut(duration: 0.2), value: selecting)
            // Putting the keyboard away puts the panel away too.
            .onChange(of: composing) { _, on in
                if on { managingPhotos = false; showAttachMenu = false } else { attachOpen = false }
            }
            .wdScreen(.clear, wide: true)
            .background { WallpaperView() }
            .onAppear {
                // What was unread when the chat was opened: a line above the first of those messages.
                if unreadDividerID == nil, let opened = model.chat(chatID), opened.unread > 0 {
                    let real = opened.messages.filter { !$0.outgoing && $0.hasFooter }
                    let count = min(opened.unread, real.count)
                    if count > 0 { unreadDividerID = real[real.count - count].id; unreadAtOpen = count }
                }
                model.openChatID = chatID
                model.update(chatID) { $0.unread = 0; $0.markedUnread = false }
                model.markRead(chatID)
                // What was being written when the person left comes back.
                if draft.isEmpty, let saved = model.chat(chatID)?.draft, !saved.isEmpty { draft = saved }
            }
            .onDisappear {
                if model.openChatID == chatID { model.openChatID = nil }
                keepDraft()
            }
            // A message half written is kept if the app is closed or sent away too.
            .onChange(of: scenePhase) { _, phase in if phase != .active { keepDraft() } }
            .wdAlert(isPresented: Binding(get: { confirmEveryone != nil }, set: { if !$0 { confirmEveryone = nil } }),
                     WDAlertContent(logID: "delete-for-everyone", title: "Delete for everyone?",
                                    message: "This asks their app to remove the message. It can't remove a copy, a screenshot or anything they have already seen, and an app that has been changed may ignore it.",
                                    confirmTitle: "Delete for everyone")) {
                if let message = confirmEveryone {
                    Task {
                        do { try await model.deleteForEveryone(message, in: chatID) } catch { deleteFailed = true }
                    }
                }
            }
            .sheet(isPresented: Binding(get: { emojiTarget != nil }, set: { if !$0 { emojiTarget = nil } })) {
                EmojiPickerSheet { emoji in
                    if let target = emojiTarget { model.react(emoji, to: target, in: chatID) }
                }
            }
            .bottomSheet(isPresented: $choosingDelete) { deleteSheet(chat) }
            .wdAlert(isPresented: $confirmDeleteAll,
                     WDAlertContent(logID: "delete-all-messages", title: "Delete all messages?",
                                    message: "Every message in this chat is removed from this device. The other person keeps their copies. This can't be undone.",
                                    confirmTitle: "Delete All")) {
                model.deleteAllMessages(in: chatID)
                endSelecting()
            }
            .wdAlert(isPresented: $editFailed,
                     WDAlertContent(logID: "edit-failed", title: "Couldn't edit the message",
                                    message: "Check your connection and try again. Nothing was changed.",
                                    confirmTitle: "OK", cancelTitle: nil))
            .wdAlert(isPresented: $deleteFailed,
                     WDAlertContent(logID: "delete-for-everyone-failed", title: "Couldn't delete it for everyone",
                                    message: "Check your connection and try again. Nothing was changed.",
                                    confirmTitle: "OK", cancelTitle: nil))
            // The other person sees that we are typing.
            .onChange(of: draft) { _, text in
                if text.isEmpty { model.userStoppedTyping(in: chatID) } else { model.userIsTyping(in: chatID) }
            }
        } else {
            Color.clear.wdScreen(wide: true)
        }
    }

    // MARK: Header

    private func header(_ chat: Chat) -> some View {
        HStack(spacing: 4) {
            if let back = router.backAction {
                Button(action: back) {
                    WDIcon(.chevronLeft, 22, weight: .semibold)
                        .frame(minWidth: 36, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(WD.blue)
                .accessibilityLabel("Back")
            }

            Button {
                router.push(chat.isGroup ? .groupInfo(chat.id) : .chatInfo(chat.id))
            } label: {
                HStack(spacing: router.isSplit ? 12 : 8) {
                    Avatar(name: chat.shownName, tone: chat.tone, size: .small,
                           icon: chat.isNotes ? .edit : (chat.isGroup ? .users : nil), iconSize: 18,
                           photoOf: chat.isNotes ? nil : (chat.groupID.map(AppModel.groupPhotoKey) ?? chat.contact?.accountID))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(chat.shownName).wdFont(17, .semibold).lineLimit(1)
                        if chat.disappearing != .off {
                            HStack(spacing: 4) {
                                WDIcon(.timer, 16)
                                Text("Disappearing: \(chat.disappearing.label)").wdFont(13)
                            }
                            .foregroundStyle(WD.blue)
                        } else if chat.isGroup {
                            Text("\(chat.memberCount) members").wdFont(13).foregroundStyle(WD.text2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(chat.isNotes)
            .accessibilityHint("Shows chat info")

            NavIconButton(icon: .search, label: "Search in this chat", size: router.isSplit ? 24 : 22) {
                searching = true
                searchFocused = true
            }
            if !chat.isNotes {
            NavIconButton(icon: .phone, label: chat.isGroup ? "Group audio call" : "Audio call", size: router.isSplit ? 24 : 22) {
                model.startCall(in: chat.id, video: false)
            }
            NavIconButton(icon: .video, label: chat.isGroup ? "Group video call" : "Video call", size: router.isSplit ? 26 : 24) {
                model.startCall(in: chat.id, video: true)
            }
            if chat.isGroup || router.isSplit {
                NavIconButton(icon: .info, label: chat.isGroup ? "Group info" : "Chat info", size: 24) {
                    router.push(chat.isGroup ? .groupInfo(chat.id) : .chatInfo(chat.id))
                }
            }
            }
        }
        .padding(.leading, router.isSplit ? 24 : 8)
        .padding(.trailing, router.isSplit ? 16 : 4)
        .frame(height: router.isSplit ? 68 : 60)
        .modifier(ChatBarBackground(edge: .top))
    }

    // MARK: Messages

    private func messages(_ chat: Chat) -> some View {
        let inset: CGFloat = router.isSplit ? 28 : 14
        let days = DayLabel.dividers(for: chat.messages)
        let footers = MessageFooter.shown(in: chat.messages, dividers: days)
        return ScrollViewReader { scroll in
          ZStack(alignment: .bottomTrailing) {
          GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(chat.messages) { message in
                        // Where a new day starts: "Today", "Yesterday", a weekday, or the date.
                        if message.id == unreadDividerID {
                            UnreadLine(count: unreadAtOpen).id("unread-line")
                        }
                        if let label = days[message.id] {
                            Text(label).wdFont(13).foregroundStyle(WD.text2).padding(.vertical, 8)
                        }
                        HStack(spacing: 10) {
                            if selecting && isSelectable(message) { selectionCircle(selected.contains(message.id)) }
                        MessageView(
                            message: shown(message),
                            width: proxy.size.width - inset * 2 - (selecting ? 40 : 0),
                            maxFraction: router.isSplit ? 0.56 : 0.78,
                            showStatus: footers.contains(message.id),
                            showChecks: !chat.isNotes,
                            highlighted: message.id == menuMessageID || message.id == flashID,
                            contactName: chat.contact?.name ?? chat.title,
                            chatID: chat.id,
                            onVerify: {
                                // In a group the warning is about one member: their own chat if there is one.
                                guard chat.isGroup, let member = message.senderID else { return router.push(.safetyNumber(chat.id)) }
                                if let own = model.existingChat(for: member) { router.push(.safetyNumber(own.id)) }
                                else { router.push(.memberSafetyNumber(chat.id, member)) }
                            },
                            onQuoteTap: { jumpToQuoted($0, in: chat) })
                        .onLongPressGesture {
                            guard !selecting, message.body != .deleted, message.body != .safetyNumberChanged else { return }
                            if case .notice = message.body { return }
                            composing = false
                            menuMessageID = message.id
                        }
                        }
                        .id(message.id)
                        // Swipe right to reply: the row follows the finger, and an arrow shows how far to go.
                        .overlay(alignment: .leading) {
                            if swipeID == message.id && swipeX > 12 {
                                WDIcon(.reply, 20).foregroundStyle(swipeX >= 60 ? WD.blue : WD.text2)
                                    .opacity(min(1, Double(swipeX) / 50)).offset(x: -30)
                            }
                        }
                        .overlay(alignment: .trailing) {
                            if swipeID == message.id && swipeX < -12 {
                                WDIcon(.reply, 20).foregroundStyle(swipeX <= -60 ? WD.blue : WD.text2)
                                    .scaleEffect(x: -1, y: 1)
                                    .opacity(min(1, Double(-swipeX) / 50)).offset(x: 30)
                            }
                        }
                        .offset(x: swipeID == message.id ? swipeX : 0)
                        .simultaneousGesture(replyGesture(for: message, in: chat))
                        // While choosing, a tap anywhere on the row picks or unpicks it, whatever is under it.
                        .overlay {
                            if selecting && isSelectable(message) {
                                Color.clear.contentShape(Rectangle()).onTapGesture { toggle(message.id) }
                            }
                        }
                        // A message that didn't go, or that the server let go of after 45 days.
                        if model.needsResend(message) {
                            HStack(spacing: 8) {
                                Text(message.status == .failed ? "Not sent" : "Not delivered")
                                    .wdFont(13).foregroundStyle(WD.redText)
                                Button("Resend") { model.resend(message.id, in: chat.id) }
                                    .wdFont(13, .semibold).foregroundStyle(WD.blue)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, 6)
                        }
                    }
                    if chat.typing && model.typingIndicators {
                        HStack(alignment: .bottom, spacing: 8) {
                            if chat.isGroup, !chat.typers.isEmpty { TypingPeople(typers: chat.typers) }
                            TypingBubble()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("end")
                        .background(GeometryReader { end in
                            Color.clear.preference(key: ChatBottomKey.self, value: end.frame(in: .named("chatScroll")).maxY)
                        })
                }
                .padding(.horizontal, inset)
                .padding(.vertical, 10)
                .frame(minHeight: proxy.size.height, alignment: .bottom)
            }
            .coordinateSpace(name: "chatScroll")
            .onPreferenceChange(ChatBottomKey.self) { bottom in
                distanceFromBottom = bottom - proxy.size.height
                if distanceFromBottom <= 60 { countAtBottom = chat.messages.count }
            }
            .animation(.easeOut(duration: 0.2), value: selecting)
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // Opening the chat, or coming back to it: the list's size is not final yet (the bars and keyboard are still
            // being placed), and a position worked out too early leaves the newest message partly under the composer. So
            // for a moment it goes to the end again each time the size changes, and a few times as things settle.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                userScrolled = false
                settling = true
                // The first time, with unread messages: to the line above them, not the very end.
                settlingAtDivider = unreadDividerID != nil && !openedAtDivider
                openedAtDivider = true
                for delay in [0.0, 0.12, 0.3, 0.6, 1.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    // Stops the moment the person touches the list.
                    guard !Task.isCancelled, !userScrolled else { break }
                    if settlingAtDivider { scroll.scrollTo("unread-line", anchor: .top) } else { scroll.scrollTo("end", anchor: .bottom) }
                }
                settling = false
                settlingAtDivider = false
            }
            .simultaneousGesture(DragGesture(minimumDistance: 2).onChanged { _ in
                userScrolled = true
                settling = false
                settlingAtDivider = false
            })
            .onChange(of: proxy.size.height) {
                if settling && !userScrolled { scroll.scrollTo(settlingAtDivider ? "unread-line" : "end", anchor: settlingAtDivider ? .top : .bottom) }
            }
            // The keyboard or panel came or went: the newest message stays in view.
            .onChange(of: proxy.size.height) { if !userScrolled && !settlingAtDivider { scroll.scrollTo("end", anchor: .bottom) } }
            // A new message comes into view, unless the person has scrolled up to read: then the button says it came.
            .onChange(of: chat.messages.count) {
                if distanceFromBottom <= 120 || chat.messages.last?.outgoing == true { withAnimation { scroll.scrollTo("end", anchor: .bottom) } }
            }
            .onChange(of: chat.typing) { if distanceFromBottom <= 120 { withAnimation { scroll.scrollTo("end", anchor: .bottom) } } }
            // Coming from a search result: scroll to that message and mark it for a moment.
            .task(id: model.jumpTo) {
                guard let target = model.jumpTo, chat.messages.contains(where: { $0.id == target }) else { return }
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation { scroll.scrollTo(target, anchor: .center) }
                flashID = target
                model.jumpTo = nil
                try? await Task.sleep(for: .seconds(2))
                withAnimation { flashID = nil }
            }
          }
          // Scrolled away from the newest message: a button to go back, counting what arrived meanwhile.
          if distanceFromBottom > 120 && !settling {
              scrollToLatestButton(missed: chat.messages.dropFirst(countAtBottom).filter { !$0.outgoing && $0.hasFooter }.count) {
                  withAnimation { scroll.scrollTo("end", anchor: .bottom) }
              }
          }
          }
        }
    }

    private func scrollToLatestButton(missed: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(WD.secondary, in: Circle())
                .overlay { Circle().strokeBorder(WD.border, lineWidth: 1) }
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                .overlay(alignment: .topTrailing) {
                    if missed > 0 { UnreadBadge(count: missed).offset(x: 6, y: -8) }
                }
        }
        .buttonStyle(.plain)
        .padding(.trailing, router.isSplit ? 28 : 14)
        .padding(.bottom, 12)
        .transition(.scale.combined(with: .opacity))
        .accessibilityLabel(missed > 0 ? "Go to the newest message, \(missed) new" : "Go to the newest message")
    }

    // MARK: Mentions

    /// What follows the last "@", when it is the start of a word and there is no space after it yet.
    private func mentionQuery(_ text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at != text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
        let tail = text[text.index(after: at)...]
        guard tail.count <= 20, !tail.contains(where: { $0.isWhitespace }) else { return nil }
        return String(tail)
    }

    /// The people who match what has been typed after the @.
    private func mentionMatches(_ chat: Chat) -> [(id: String, name: String, label: String)] {
        guard chat.isGroup, context.map({ if case .edit = $0 { return false }; return true }) ?? true,
              let typed = mentionQuery(draft) else { return [] }
        let all = model.mentionCandidates(in: chat)
        // Found by either name: what the group calls them, or the nickname only this person knows.
        let found = typed.isEmpty ? all : all.filter {
            $0.name.localizedCaseInsensitiveContains(typed) || $0.label.localizedCaseInsensitiveContains(typed)
        }
        return Array(found.prefix(5))
    }

    /// The list of people over the message bar while an @ is being typed.
    @ViewBuilder private func mentionPicker(_ chat: Chat) -> some View {
        let matches = mentionMatches(chat)
        if !matches.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(matches.enumerated()), id: \.element.id) { index, person in
                    Button {
                        guard let at = draft.lastIndex(of: "@") else { return }
                        draft = String(draft[..<at]) + "@\(person.name) "
                        pendingMentions[person.name] = person.id
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(name: person.name, tone: Handle.tone(for: person.id), size: .xs, photoOf: person.id)
                            // The nickname is for this person only; what goes into the message is the name the group knows.
                            Text(person.label).wdFont(16).lineLimit(1)
                            if person.label != person.name {
                                Text("@\(person.name)").wdFont(13).foregroundStyle(WD.text2).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .top) { if index > 0 { Rectangle().fill(WD.border).frame(height: 1) } }
                }
            }
            .frame(width: 280)
            .background(WD.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(WD.border, lineWidth: 1) }
            .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
            .padding(.leading, 12)
            .padding(.bottom, 8)
        }
    }

    /// Where each chosen person is named in the text being sent, so the message can say who was mentioned.
    private func mentionRanges(in text: String) -> [Mention] {
        var found: [Mention] = []
        for (name, id) in pendingMentions {
            let token = "@" + name
            var search = text.startIndex..<text.endIndex
            while let range = text.range(of: token, range: search) {
                let start = text.distance(from: text.startIndex, to: range.lowerBound)
                if !found.contains(where: { $0.start == start }) {
                    found.append(Mention(id: id, start: start, length: token.count))
                    break
                }
                search = range.upperBound..<text.endIndex
            }
        }
        return found.sorted { $0.start < $1.start }
    }

    // MARK: Reply by swipe, quotes, search

    private func canReply(_ message: Message, in chat: Chat) -> Bool {
        guard !selecting, model.cannotWriteNote(in: chat) == nil else { return false }
        if case .text = message.body { return true }
        return false
    }

    private func startReply(_ message: Message, in chat: Chat) {
        guard case .text(let text) = message.body else { return }
        context = .reply(message.id, author: message.outgoing ? "You" : (message.sender?.name ?? chat.shownName),
                         text: String(text.prefix(AppModel.quoteLength)))
        composing = true
    }

    /// Drag a message sideways, either way, to reply to it (towards the middle is the natural way for your own messages, which sit
    /// on the right). Only a mostly sideways drag counts, so scrolling is never taken.
    private func replyGesture(for message: Message, in chat: Chat) -> some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .global)
            .onChanged { value in
                // A drag that starts at the left edge is the swipe back to the chat list, not a reply.
                guard swipeID == message.id || value.startLocation.x > 28 else { return }
                guard canReply(message, in: chat) else { return }
                let across = value.translation.width, down = value.translation.height
                guard swipeID == message.id || abs(across) > abs(down) * 2 else { return }
                swipeID = message.id
                swipeX = max(-90, min(across, 90))
            }
            .onEnded { _ in
                let done = swipeID == message.id && abs(swipeX) >= 60
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { swipeID = nil; swipeX = 0 }
                if done { Haptic.tap(); startReply(message, in: chat) }
            }
    }

    /// A tap on the quote above a reply goes to the message it answers, when that message is still in the chat.
    private func jumpToQuoted(_ quote: Message.Quote, in chat: Chat) {
        var target = quote.id.flatMap { id in chat.messages.contains { $0.id == id } ? id : nil }
        if target == nil {
            // A reply from before quotes carried the message: the latest one that starts the same way.
            let start = String(quote.text.prefix(30))
            target = chat.messages.last(where: { if case .text(let text) = $0.body { return !start.isEmpty && text.hasPrefix(start) }; return false })?.id
        }
        if let target { Haptic.light(); model.jumpTo = target }
    }

    private func searchHits(_ chat: Chat) -> [Message.ID] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return chat.messages.compactMap { message in
            if case .text(let text) = message.body, text.localizedCaseInsensitiveContains(needle) { return message.id }
            return nil
        }
    }

    private func stepSearch(_ chat: Chat, by delta: Int) {
        let hits = searchHits(chat)
        guard !hits.isEmpty else { return }
        searchIndex = (searchIndex + delta + hits.count) % hits.count
        model.jumpTo = hits[searchIndex]
    }

    private func endSearch() {
        searching = false
        searchFocused = false
        query = ""
    }

    /// Replaces the top bar while searching: a field, where you are among the matches, and the way through them.
    private func searchBar(_ chat: Chat) -> some View {
        let hits = searchHits(chat)
        return HStack(spacing: 8) {
            WDIcon(.search, 18).foregroundStyle(WD.text2)
            TextField("Search in this chat", text: $query)
                .focused($searchFocused)
                .submitLabel(.search)
                .wdFont(17)
                .onSubmit { stepSearch(chat, by: -1) }
                .onChange(of: query) {
                    let found = searchHits(chat)
                    searchIndex = max(0, found.count - 1)
                    if let last = found.last { model.jumpTo = last }
                }
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(hits.isEmpty ? "None" : "\(searchIndex + 1) of \(hits.count)").wdFont(13).foregroundStyle(WD.text2)
            }
            NavIconButton(icon: .chevronUp, label: "Older match", size: 20) { stepSearch(chat, by: -1) }
            NavIconButton(icon: .chevronUp, label: "Newer match", size: 20) { stepSearch(chat, by: 1) }
                .rotationEffect(.degrees(180))
            Button("Done") { endSearch() }.wdFont(17, .semibold).foregroundStyle(WD.blue)
        }
        .padding(.horizontal, 14)
        .frame(height: router.isSplit ? 68 : 60)
        .modifier(ChatBarBackground(edge: .top))
        .onAppear { searchFocused = true }
    }

    /// Without read receipts, "read" is never shown.
    private func shown(_ message: Message) -> Message {
        guard !model.readReceipts, message.status == .read else { return message }
        var copy = message
        copy.status = .delivered
        return copy
    }

    // MARK: Choosing several messages

    /// Only real messages are picked: not the lines about disappearing messages, a changed safety number, or a deleted message.
    private func isSelectable(_ message: Message) -> Bool {
        switch message.body {
        case .text, .photo, .voice: return true
        default: return false
        }
    }

    private func toggle(_ id: Message.ID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func endSelecting() {
        selecting = false
        selected = []
    }

    private func selectionCircle(_ on: Bool) -> some View {
        ZStack {
            Circle().strokeBorder(on ? WD.blue : WD.text2, lineWidth: 2)
            if on { Circle().fill(WD.blue); WDIcon(.check, 14, weight: .bold).foregroundStyle(.white) }
        }
        .frame(width: 30, height: 30)
        .transition(.move(edge: .leading).combined(with: .opacity))
        .accessibilityHidden(true)
    }

    /// "Delete All" on the left, who it is, and a way out: replaces the usual top bar while choosing.
    private func selectionHeader(_ chat: Chat) -> some View {
        HStack {
            Button { confirmDeleteAll = true } label: {
                Text("Delete All").wdFont(16, .semibold).padding(.horizontal, 18).frame(height: 44)
                    .background(WD.card, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(chat.messages.isEmpty)
            Spacer()
            Text(chat.shownName).wdFont(17, .semibold).lineLimit(1)
            Spacer()
            Button { endSelecting() } label: {
                WDIcon(.close, 20).frame(width: 44, height: 44).background(WD.card, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop selecting")
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
        .transition(.opacity)
    }

    /// The bin, how many are picked, in place of the composer while choosing.
    private func selectionBar(_ chat: Chat) -> some View {
        HStack {
            Button { choosingDelete = true } label: {
                WDIcon(.trash, 22).frame(width: 48, height: 48).background(WD.card, in: Circle())
                    .foregroundStyle(selected.isEmpty ? WD.text2 : WD.redText)
            }
            .buttonStyle(.plain)
            .disabled(selected.isEmpty)
            .accessibilityLabel("Delete selected")
            Spacer()
            Text(selected.isEmpty ? "Select messages" : "\(selected.count) Selected")
                .wdFont(16, .semibold).padding(.horizontal, 20).frame(height: 44)
                .background(WD.card, in: Capsule())
            Spacer()
            Color.clear.frame(width: 48, height: 48)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Delete for me always; for everyone too when every message picked is the person's own and still within the window.
    private func deleteSheet(_ chat: Chat) -> some View {
        let picked = chat.messages.filter { selected.contains($0.id) }
        let everyone = !picked.isEmpty && picked.allSatisfy { model.canDeleteForEveryone($0) }
        return SheetPanel(bottom: 12) {
            Text("Delete \(picked.count) message\(picked.count == 1 ? "" : "s")?").wdFont(18, .bold)
                .padding(.horizontal, 12).padding(.bottom, 10)
            ListGroup(margin: 0) {
                if everyone {
                    NavRow(title: "Delete for everyone", accessory: nil, minHeight: 56) {
                        choosingDelete = false
                        deleteSelected(forEveryone: true, from: picked)
                    }
                    .foregroundStyle(WD.redText)
                }
                NavRow(title: "Delete for me", accessory: nil, minHeight: 56) {
                    choosingDelete = false
                    deleteSelected(forEveryone: false, from: picked)
                }
                .foregroundStyle(WD.redText)
            }
            ListGroup(margin: 0) {
                NavRow(title: "Cancel", accessory: nil, minHeight: 56) { choosingDelete = false }
            }
            .padding(.top, 6)
        }
    }

    private func deleteSelected(forEveryone: Bool, from picked: [Message]) {
        let ids = picked.map(\.id)
        endSelecting()
        if forEveryone {
            Task {
                var failed = false
                for id in ids {
                    do { try await model.deleteForEveryone(id, in: chatID) } catch { failed = true }
                }
                if failed { deleteFailed = true }
            }
        } else {
            for id in ids { model.deleteForMe(id, in: chatID) }
        }
    }

    // MARK: Long-press menu (14)

    private func messageMenu(_ chat: Chat) -> some View {
        // The container is always there and the dimming and the menu come and go inside it, so each can ease in and out.
        ZStack(alignment: .bottomTrailing) {
            if let id = menuMessageID, let message = chat.messages.first(where: { $0.id == id }) {
                Color.black.opacity(0.45)
                    .onTapGesture { menuMessageID = nil }
                    .accessibilityLabel("Close menu")
                    .transition(.opacity)
                VStack(spacing: 0) {
                    if case .text = message.body {
                        reactionRow(message, id: id)
                    }
                    if chat.isGroup && message.outgoing {
                        let others = max(0, chat.memberCount - 1)
                        let read = message.receipts.values.filter { $0 == .read }.count
                        let delivered = message.receipts.values.filter { $0.rank >= MessageStatus.delivered.rank }.count
                        Button {
                            menuMessageID = nil
                            router.push(.messageInfo(chatID, id))
                        } label: {
                            HStack(spacing: 12) {
                                WDIcon(.eye, 22).foregroundStyle(WD.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Delivered to \(delivered) of \(others)").wdFont(16, .semibold)
                                    Text(model.readReceipts ? "Read by \(read) of \(others)" : "Read receipts are off")
                                        .wdFont(13).foregroundStyle(WD.text2)
                                }
                                Spacer(minLength: 0)
                                WDIcon(.chevronRight, 16).foregroundStyle(WD.text2)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows who has it")
                    }
                    if case .text(let text) = message.body {
                        menuRow(.reply, "Reply") {
                            context = .reply(id, author: message.outgoing ? "You" : chat.shownName,
                                             text: String(text.prefix(AppModel.quoteLength)))
                            composing = true
                        }
                    }
                    if model.canEdit(message), case .text(let text) = message.body {
                        menuRow(.edit, "Edit") {
                            context = .edit(id)
                            draft = text
                            composing = true
                        }
                    }
                    menuRow(.copy, "Copy") {
                        if case .text(let text) = message.body { Clipboard.copy(text) }
                    }
                    menuRow(.info, "Info") { router.push(.messageInfo(chatID, id)) }
                    menuRow(.checkCircle, "Select") {
                        selected = [id]
                        selecting = true
                    }
                    if model.canDeleteForEveryone(message) && !chat.isNotes {
                        menuRow(.trash, "Delete for everyone", color: WD.redText) { confirmEveryone = id }
                    }
                    menuRow(.trash, "Delete for me", color: WD.redText) { model.deleteForMe(id, in: chatID) }
                }
                .background(WD.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.5), radius: 20, y: 20)
                .frame(maxWidth: 320)
                .padding(.trailing, 24)
                .padding(.bottom, 40)
                .transition(.scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: menuMessageID)
    }

    /// Six quick reactions: heart, thumbs up, thumbs down, laughing, shocked, prayer hands. The one already chosen is marked, and choosing it again takes it back.
    private func reactionRow(_ message: Message, id: Message.ID) -> some View {
        let mine = message.reactions.first(where: \.mine)?.emoji
        let quick = ["❤️", "👍", "👎", "😂", "😮", "🙏"]
        return HStack(spacing: 2) {
            ForEach(quick, id: \.self) { emoji in
                Button {
                    model.react(emoji, to: id, in: chatID)
                    menuMessageID = nil
                } label: {
                    Text(emoji)
                        .font(.system(size: 28))
                        .frame(width: 44, height: 44)
                        .background(mine == emoji ? WD.blue.opacity(0.3) : .clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("React with \(emoji)")
            }
            // Any other emoji: the full list.
            Button {
                emojiTarget = id
                menuMessageID = nil
            } label: {
                // A reaction chosen from the list that is not one of the six shows here, marked, so it can be taken back.
                if let chosen = mine, !quick.contains(chosen) {
                    Text(chosen).font(.system(size: 28)).frame(width: 44, height: 44).background(WD.blue.opacity(0.3), in: Circle())
                } else {
                    WDIcon(.more, 20).foregroundStyle(WD.text2).frame(width: 38, height: 38).background(WD.card, in: Circle()).frame(width: 44, height: 44)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More reactions")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(WD.border).frame(height: 1) }
    }

    private func menuRow(_ icon: Icon, _ title: String, color: Color = .white,
                         action: @escaping () -> Void) -> some View {
        Button {
            action()
            menuMessageID = nil
        } label: {
            HStack(spacing: 14) {
                WDIcon(icon, 20).foregroundStyle(color == .white ? WD.text2 : color)
                Text(title).wdFont(16).foregroundStyle(color)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
    }

    // MARK: Attach and composer

    /// The + was tapped: the panel takes the keyboard's place (or the keyboard comes up, if the panel was there). The
    /// message box keeps the cursor throughout, so one is swapped for the other in place.
    private func toggleAttach() {
        managingPhotos = false
        if attachOpen {
            attachOpen = false
        } else {
            attachOpen = true
            composing = true
        }
    }

    /// Everything at the bottom goes away: the panel and the keyboard.
    private func hidePanel() {
        attachOpen = false
        composing = false
    }

    /// An iPad or a Mac (the iPad app on a Mac): a pointer and a keyboard, and room for a small menu, so the + opens one over
    /// itself instead of the phone's panel in the keyboard's place.
    private var desktopClass: Bool {
        ProcessInfo.processInfo.isiOSAppOnMac || UIDevice.current.userInterfaceIdiom == .pad
    }

    /// The menu over the +: Photos and videos, File. Sits on the bottom left of the messages, just above the message bar. A
    /// tap anywhere else closes it.
    private var attachMenu: some View {
        ZStack(alignment: .bottomLeading) {
            if showAttachMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { showAttachMenu = false }
                    .accessibilityLabel("Close menu")
                VStack(spacing: 0) {
                    attachMenuRow(.image, "Photos & videos", first: true) { pickingPhotos = true }
                    attachMenuRow(.file, "File", first: false) { pickingFile = true }
                }
                .frame(width: 260)
                .background(WD.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(WD.border, lineWidth: 1) }
                .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
                .padding(.leading, 12)
                .padding(.bottom, 8)
                .transition(.scale(scale: 0.92, anchor: .bottomLeading).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: showAttachMenu)
    }

    private func attachMenuRow(_ icon: Icon, _ title: String, first: Bool, action: @escaping () -> Void) -> some View {
        Button {
            showAttachMenu = false
            action()
        } label: {
            HStack(spacing: 14) {
                WDIcon(icon, 20).foregroundStyle(WD.text2)
                Text(title).wdFont(16)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if !first { Rectangle().fill(WD.border).frame(height: 1) } }
    }

    /// Latest pictures on top when the app may see them, then Photos (the full library) and File.
    private var attachSheet: some View {
        VStack(spacing: 12) {
            switch photoAccess.state {
            case .full, .limited:
                HStack {
                    Text(photoAccess.state == .limited ? "WireDog has limited access to photos" : "WireDog has access to all photos")
                        .wdFont(15).foregroundStyle(WD.text2)
                    Spacer(minLength: 8)
                    Button {
                        // Limited access: choose between adding more pictures and the iOS settings. Full access: straight to settings.
                        if photoAccess.state == .limited { managingPhotos = true } else { photoAccess.openSettings() }
                    } label: {
                        Text("Manage").wdFont(15, .semibold).padding(.horizontal, 16).frame(height: 36).background(WD.card, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                if !photoAccess.assets.isEmpty {
                    RecentPhotoStrip(assets: photoAccess.assets) { asset in
                        hidePanel()
                        previewing = PreviewItem(asset: asset)
                    }.padding(.horizontal, -16)
                }
            case .unknown:
                accessNote("Show your latest pictures here to send one in a tap.", button: "Allow Access") {
                    Task { await photoAccess.ask() }
                }
            case .denied:
                accessNote("Photo access is off. You can still choose pictures with Photos. To see your latest ones here, allow access in Settings.", button: "Settings") {
                    photoAccess.openSettings()
                }
            }
            HStack(spacing: 10) {
                attachTile(.image, "Photos") { hidePanel(); pickingPhotos = true }
                attachTile(.file, "File") { hidePanel(); pickingFile = true }
            }
        }
        .foregroundStyle(.white)
        .padding(.top, 10).padding(.horizontal, 16).padding(.bottom, 30)
        .frame(maxWidth: .infinity)
        .background(WD.bg)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
        .onAppear { photoAccess.start(); managingPhotos = false }
        .onDisappear { managingPhotos = false }
        // WireDog's own small menu, opening over the Manage button.
        .overlay(alignment: .topTrailing) {
            if managingPhotos {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { managingPhotos = false }
                    VStack(spacing: 0) {
                        photoMenuRow("Select more photos", icon: .image) { photoAccess.manage() }
                        Rectangle().fill(WD.border).frame(height: 1)
                        photoMenuRow("Go to Settings", icon: .gear) { photoAccess.openSettings() }
                    }
                    .frame(width: 250)
                    .background(WD.card, in: RoundedRectangle(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(WD.border, lineWidth: 1) }
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 4)
                    .padding(.trailing, 16).padding(.top, 20)
                    // Sits above the Manage button, not on it.
                    .offset(y: -112)
                    .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: managingPhotos)
    }

    private func photoMenuRow(_ title: String, icon: Icon, action: @escaping () -> Void) -> some View {
        Button {
            managingPhotos = false
            action()
        } label: {
            HStack(spacing: 12) {
                WDIcon(icon, 20)
                Text(title).wdFont(16)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).frame(height: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func accessNote(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text).wdFont(15).foregroundStyle(WD.text2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: action) {
                Text(button).wdFont(15, .semibold).padding(.horizontal, 16).frame(height: 36).background(WD.card, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
    }

    private func attachTile(_ icon: Icon, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                WDIcon(icon, 28).frame(maxWidth: .infinity, minHeight: 64).background(WD.card, in: RoundedRectangle(cornerRadius: 24))
                Text(title).wdFont(15, .medium)
            }
        }
        .buttonStyle(.plain)
    }

    /// Sends the picture looked at in the preview, with its caption.
    private func sendPreviewed(_ item: PreviewItem, caption: String, viewOnce: Bool) {
        previewing = nil
        Task {
            if let file = await PhotoAccess.file(for: item.asset) {
                model.sendFiles([file], caption: caption, to: chatID, viewOnce: viewOnce)
            } else { model.attachmentProblem = "A video was too large. The limit is 100 MB." }
        }
    }

    /// Sends what was picked, with whatever is typed so far as the caption.
    private func sendPicked(_ files: [PickedFile], viewOnce: Bool = false) {
        guard !files.isEmpty else { return }
        model.sendFiles(files, caption: draft, to: chatID, viewOnce: viewOnce)
        draft = ""
        model.setDraft("", for: chatID)
    }

    /// Keeps what is typed in this chat, so leaving and coming back finds it again. Not while changing a sent message: that
    /// text is the old message, not a draft.
    private func keepDraft() {
        if case .edit = context { return }
        model.setDraft(draft, for: chatID)
    }

    /// The first web address in the draft, when previews are on: what the card is for.
    private var draftLink: String? {
        guard model.linkPreviewsOn, context == nil, let url = LinkPreviewRules.firstURL(in: draft) else { return nil }
        let link = url.absoluteString
        return link == previewDismissed ? nil : link
    }

    private var composer: some View {
        Composer(draft: $draft, mode: $mode, focused: $composing, context: $context, recorder: recorder,
                 onVoice: { sendPicked([$0]) },
                 isSplit: router.isSplit,
                 panelOpen: attachOpen && !desktopClass,
                 panel: attachOpen && !desktopClass ? AnyView(attachSheet.environment(model).environment(router)) : nil,
                 onTapWhilePanelUp: { attachOpen = false },
                 onGif: GifService.current == nil ? nil : {
                     composing = false
                     hidePanel()
                     pickingGif = true
                 },
                 onAttach: {
                     if desktopClass { showAttachMenu.toggle() } else { toggleAttach() }
                 },
                 onCamera: {
                     composing = false
                     takingPicture = true
                 },
                 onSend: {
                     let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                     guard !text.isEmpty else { return }
                     let sentPreview = preview
                     preview = nil
                     previewDismissed = nil
                     switch context {
                     case .edit(let id):
                         Task {
                             do { try await model.edit(id, to: text, in: chatID) } catch { editFailed = true }
                         }
                     case .reply(let id, _, _):
                         model.send(text, to: chatID, replyingTo: id, preview: sentPreview, mentions: mentionRanges(in: text))
                     case nil:
                         model.send(text, to: chatID, preview: sentPreview, mentions: mentionRanges(in: text))
                     }
                     pendingMentions = [:]
                     draft = ""
                     model.setDraft("", for: chatID)
                     context = nil
                 })
        // Looks for a card a moment after typing stops, and drops it when the address goes.
        .task(id: draftLink) {
            guard let link = draftLink else { preview = nil; return }
            if preview?.url == link { return }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            let found = await model.makePreview(for: draft)
            if !Task.isCancelled, draftLink == link { preview = found }
        }
    }
}

/// What the message bar is doing besides writing a new message.
enum ComposerContext: Equatable {
    /// Answering a message: its id, who wrote it, and a short piece of what it said.
    case reply(Message.ID, author: String, text: String)
    /// Changing the text of one of your own messages.
    case edit(Message.ID)
}

/// Idle, typing and recording states of the message bar.
struct Composer: View {
    @Binding var draft: String
    @Binding var mode: ComposerMode
    @Binding var focused: Bool
    @Binding var context: ComposerContext?
    var recorder: VoiceRecorder
    var onVoice: (PickedFile) -> Void = { _ in }
    var isSplit = false
    /// The attach panel is standing where the keyboard would be, so the bar sits low on it.
    var panelOpen = false
    /// The attach panel, shown where the keyboard goes.
    var panel: AnyView?
    var onTapWhilePanelUp: () -> Void = {}
    /// Opens the GIF picker. Nil when GIF search is not set up, and then there is no button.
    var onGif: (() -> Void)?
    var onAttach: () -> Void
    var onCamera: () -> Void = {}
    var onSend: () -> Void
    @State private var drag: CGFloat = 0
    @State private var gestureLocked = false
    @State private var dragUp: CGFloat = 0
    @State private var showHint = false

    var body: some View {
        VStack(spacing: 0) {
            if showHint {
                Text("Hold to record a voice note").wdFont(13, .semibold).foregroundStyle(WD.text2)
                    .frame(maxWidth: .infinity).padding(.top, 6)
            }
            if let context { contextBar(context) }
            if Limits.remaining(draft) < 200 {
                // Near the limit for one message: how much room is left, and red once it is too long.
                Text("\(Limits.remaining(draft))")
                    .wdFont(13, .semibold)
                    .foregroundStyle(Limits.fits(draft) ? WD.text2 : WD.redText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .accessibilityLabel(Limits.fits(draft) ? "\(Limits.remaining(draft)) left" : "Message too long")
            }
            bar
        }
        .modifier(ChatBarBackground(edge: .bottom))
    }

    /// Shows what is being answered or edited, with a way to drop it.
    private func contextBar(_ context: ComposerContext) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(WD.blue).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                switch context {
                case .reply(_, let author, let text):
                    Text("Replying to \(author)").wdFont(13, .semibold).foregroundStyle(WD.blue)
                    Text(text).wdFont(14).foregroundStyle(WD.text2).lineLimit(1)
                case .edit:
                    Text("Editing message").wdFont(13, .semibold).foregroundStyle(WD.blue)
                    Text("Change it and send. They will see that it was edited.")
                        .wdFont(14).foregroundStyle(WD.text2).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            NavIconButton(icon: .close, label: "Cancel", size: 18, color: WD.text2) {
                if case .edit = context { draft = "" }
                self.context = nil
            }
        }
        .padding(.horizontal, isSplit ? 16 : 14)
        .padding(.top, 8)
        .frame(minHeight: 44)
    }

    private var bar: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if mode == .recording || mode == .recordingLocked {
                if mode == .recordingLocked { button(.trash, "Delete recording", action: cancelRecording) }
                recordingBar
            } else if mode == .voiceDraft {
                button(.trash, "Delete recording") { recorder.discardDraft(); mode = .idle }
                draftBar
            } else {
                button(panelOpen ? .close : .plus, panelOpen ? "Close attachments" : "Attach", action: onAttach)
                MessageTextView(text: $draft, focused: $focused, panel: panel, placeholder: "Message",
                                onTapWhilePanelUp: onTapWhilePanelUp,
                                onReturn: { if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onSend() } })
                    .background(WD.secondary, in: RoundedRectangle(cornerRadius: 22))
                if draft.isEmpty, let onGif {
                    Button(action: onGif) {
                        Text("GIF").wdFont(13, .bold)
                            .foregroundStyle(WD.text2)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(WD.text2, lineWidth: 1.5) }
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("GIF")
                }
                if draft.isEmpty {
                    button(.camera, "Camera", action: onCamera)
                }
            }

            if !draft.isEmpty {
                Button(action: onSend) {
                    WDIcon(.send, 24, weight: .semibold)
                        .foregroundStyle(WD.ink)
                        .frame(width: 44, height: 44)
                        .background(WD.blue, in: Circle())
                }
                .disabled(!Limits.fits(draft))
                .opacity(Limits.fits(draft) ? 1 : 0.4)
                .accessibilityLabel("Send")
            } else if mode == .voiceDraft {
                Button {
                    if let note = recorder.takeDraft() { onVoice(note) }
                    mode = .idle
                } label: {
                    WDIcon(.send, 24, weight: .semibold)
                        .foregroundStyle(WD.ink)
                        .frame(width: 44, height: 44)
                        .background(WD.blue, in: Circle())
                }
                .accessibilityLabel("Send voice note")
            } else {
                microphone
            }
        }
        .padding(.horizontal, isSplit ? 16 : 10)
        .padding(.top, isSplit ? 10 : 8)
        .padding(.bottom, isSplit ? 14 : (focused ? 8 : 30))
    }

    private var recordingBar: some View {
        HStack(spacing: 12) {
            // Red only once the microphone really is recording.
            Circle().fill(recorder.recording ? WD.red : WD.text2).frame(width: 10, height: 10)
            Text(clockLabel(recorder.elapsed)).wdMono(16)
            // Takes the room between the time and the label, so it suits any width (an iPad turned upright, a Mac window).
            LiveWaveform(levels: recorder.levels)
                .frame(maxWidth: .infinity)
            if mode == .recordingLocked {
                Text("Recording").wdFont(13).foregroundStyle(WD.text2)
            } else {
                HStack(spacing: 4) {
                    WDIcon(.chevronLeft, 14)
                    Text(drag < -60 ? "Release to cancel" : "Slide to cancel").wdFont(13)
                }
                .foregroundStyle(drag < -60 ? WD.redText : WD.text2)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .background(WD.secondary, in: Capsule())
    }

    /// A finished recording: listen, then send or delete.
    private var draftBar: some View {
        HStack(spacing: 12) {
            Button { recorder.togglePreview() } label: {
                WDIcon(recorder.previewPlaying ? .pause : .play, 20)
                    .foregroundStyle(WD.blue)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(recorder.previewPlaying ? "Pause" : "Play recording")
            // The wave takes whatever room the time leaves.
            VoiceWaveform(wave: recorder.draft?.description.waveform, progress: recorder.previewProgress,
                          lit: WD.blue, dim: WD.text2.opacity(0.5), width: nil)
            Text(clockLabel(recorder.draft?.description.duration ?? 0)).wdMono(16).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .background(WD.secondary, in: Capsule())
    }

    private func cancelRecording() {
        _ = recorder.finish(keep: false)
        mode = .idle
        Haptic.light()
    }

    /// Hold to record and let go to stop: the note then waits to be played, sent or deleted. Slide left to cancel. Slide up
    /// to lock and keep recording with the finger lifted.
    private var microphone: some View {
        let active = mode == .recording || mode == .recordingLocked
        return WDIcon(mode == .recordingLocked ? .stop : .mic, active ? 28 : 24)
            .foregroundStyle(active ? .white : WD.text2)
            .frame(width: active ? 52 : 44, height: active ? 52 : 44)
            .background(active ? WD.red : .clear, in: Circle())
            .contentShape(Circle())
            .overlay(alignment: .top) { lockHint }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        switch mode {
                        case .idle:
                            gestureLocked = false
                            mode = .recording
                            Task { await recorder.start(); if !recorder.recording, mode == .recording { mode = .idle } }
                        case .recording:
                            drag = value.translation.width
                            dragUp = min(0, max(-60, value.translation.height))
                            if value.translation.height < -60, value.translation.width > -40 {
                                gestureLocked = true
                                drag = 0
                                dragUp = 0
                                mode = .recordingLocked
                                Haptic.tap()
                            }
                        default:
                            break
                        }
                    }
                    .onEnded { value in
                        let cancelled = value.translation.width < -60
                        drag = 0
                        dragUp = 0
                        switch mode {
                        case .recording:
                            // Letting go never sends: it stops, and the note waits to be listened to first.
                            if cancelled {
                                mode = .idle
                                _ = recorder.finish(keep: false)
                                Haptic.light()
                            } else if recorder.keepAsDraft() {
                                mode = .voiceDraft
                            } else {
                                mode = .idle
                                flashHint()
                            }
                        case .recordingLocked:
                            // The lifting of the finger that locked it is not a tap on stop.
                            if gestureLocked { gestureLocked = false; return }
                            if recorder.keepAsDraft() { mode = .voiceDraft } else { mode = .idle; flashHint() }
                        default:
                            break
                        }
                    })
            .alert("Microphone is off", isPresented: Binding(get: { recorder.denied }, set: { recorder.denied = $0 })) {
                Button("OK", role: .cancel) {}
            } message: { Text("Allow the microphone for this app in Settings to send voice notes.") }
            .accessibilityLabel(mode == .recordingLocked ? "Stop recording" : "Hold to record a voice note")
    }

    /// Above the microphone while it is held: slide up into the lock to keep recording with the finger lifted.
    @ViewBuilder private var lockHint: some View {
        if mode == .recording {
            VStack(spacing: 6) {
                WDIcon(.lock, 18)
                WDIcon(.chevronUp, 12)
            }
            .foregroundStyle(WD.text2)
            .frame(width: 40, height: 72)
            .background(WD.secondary, in: Capsule())
            .offset(y: -84 + dragUp * 0.5)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func flashHint() {
        showHint = true
        Task { try? await Task.sleep(for: .seconds(2)); showHint = false }
    }

    private func button(_ icon: Icon, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            WDIcon(icon, 24)
                .foregroundStyle(WD.text2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

/// A video from the library, copied to a temporary file.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// How far down the end of the chat is: the position of the last row, measured in the scroll view.
private struct ChatBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// "3 unread messages", over the first of the messages that were new when the chat was opened.
private struct UnreadLine: View {
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(WD.border).frame(height: 1)
            Text(count == 1 ? "1 unread message" : "\(count) unread messages")
                .wdFont(13, .semibold).foregroundStyle(WD.text2).fixedSize()
            Rectangle().fill(WD.border).frame(height: 1)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
