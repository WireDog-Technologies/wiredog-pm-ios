import StoreKit
import SwiftUI

// MARK: - 07 Chat list

/// Screen 7. The tab bar is drawn by the container.
struct ChatListScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router
    var onNewChat: () -> Void

    @State var search = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @State var sharing = false
    @State var scanning = false
    @State private var deleting: Chat?
    /// The chat whose mute length is being chosen.
    @State private var muting: Chat?
    @State private var deletingSupport = false

    private var requests: [MessageRequest] {
        guard !search.isEmpty else { return model.requests }
        return model.requests.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    private var sentRequests: [AppModel.SentRequest] {
        guard !search.isEmpty else { return model.sentRequests }
        return model.sentRequests.filter { $0.handle.localizedCaseInsensitiveContains(search) }
    }

    private var chats: [Chat] {
        guard !search.isEmpty else { return model.sortedChats }
        return model.sortedChats.filter { $0.shownName.localizedCaseInsensitiveContains(search) }
    }

    private var messageHits: [MessageHit] { model.searchMessages(search) }

    /// The support conversation, once there is one. A search can find it by name.
    private var supportShown: Bool {
        SupportDesk.shared.exists && (search.isEmpty || "WireDog Support".localizedCaseInsensitiveContains(search))
    }

    var body: some View {
        VStack(spacing: 0) {
            if router.isSplit {
                splitHeader
            } else {
                TabHeader(title: "Chats") {
                    HStack(spacing: 4) {
                        NavIconButton(icon: .search, label: "Search", action: toggleSearch)
                        NavIconButton(icon: .compose, label: "New chat", action: onNewChat)
                    }
                }
                if searching { searchField }
            }
            content
        }
        // Looks for a reply from WireDog support whenever the list appears or the app comes back.
        .task { await SupportDesk.shared.check() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await SupportDesk.shared.check() } }
        }
        // After the list has been in view for a moment: if the counts on this phone say it is a good time, ask the
        // system to offer a rating. It decides whether to show, and limits how often.
        .task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            model.reviewMoment()
        }
        .onChange(of: model.reviewRequestPending) { _, pending in
            guard pending else { return }
            requestReview()
            model.reviewWasRequested()
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(items: [Handle.shareMessage(for: model.profile.handle)])
        }
        .fullScreenCover(isPresented: $scanning) {
            AddByQRScreen { handle in
                scanning = false
                router.show(.addHandle(handle))
            }
        }
    }

    /// iPad and Mac: title beside the compose button, then search.
    private var splitHeader: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Chats").wdFont(32, .bold).accessibilityAddTraits(.isHeader)
                Spacer()
                NavIconButton(icon: .compose, label: "New chat", action: onNewChat)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 6)

            searchField
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            WDIcon(.search, 18).foregroundStyle(WD.text2)
            TextField("Search chats and messages", text: $search, prompt: Text("Search chats and messages").foregroundStyle(WD.text2))
                .wdFont(16)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: { WDIcon(.close, 16).foregroundStyle(WD.text2) }
                    .accessibilityLabel("Clear search")
            }
        }
        .wdField(minHeight: 40)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func toggleSearch() {
        searching.toggle()
        if searching { searchFocused = true } else { search = ""; searchFocused = false }
    }

    @ViewBuilder private var content: some View {
        switch model.chatListState {
        case .loading:
            ChatListSkeleton()
        case .failed:
            EmptyStateView(icon: .warning, iconColor: WD.redText, iconBackground: WD.red.opacity(0.14),
                           title: "Can't load your chats",
                           message: "Check your connection and try again. Your messages are safe on this device.") {
                Button { model.load() } label: { IconLabel(title: "Try again", icon: .retry) }
                    .buttonStyle(.wdSecondary)
                    .frame(width: 200)
                    .padding(.top, 8)
            }
        case .loaded:
            if model.chats.isEmpty && model.requests.isEmpty && model.sentRequests.isEmpty
                && model.deviceAlert == nil && model.transparencyAlerts.isEmpty && !model.signInRefused && !searching {
                emptyState
            } else {
                list
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(icon: .chat, title: "No chats yet",
                       message: "Start a chat by sharing your handle, or add someone you know.") {
            VStack(spacing: 8) {
                Button("Share my handle") { sharing = true }.buttonStyle(.wdPrimary)
                Button("Enter a handle") { router.show(.enterHandle) }.buttonStyle(.wdSecondary)
                Button { scanning = true } label: { IconLabel(title: "Scan a QR code", icon: .qr) }
                    .buttonStyle(.wdSecondary)
            }
            .padding(.top, 12)
        }
    }

    private var list: some View {
        List {
            if model.signInRefused { SignInTroubleBanner().plainRow() }
            if case .suspended = model.standing { SuspendedBanner().plainRow() }
            if case .available = model.updateDecision, !model.updateBannerClosed { UpdateAvailableBanner().plainRow() }
            if let alert = model.deviceAlert {
                DeviceAlertBanner(alert: alert).plainRow()
            }
            ForEach(model.transparencyAlerts) { alert in
                TransparencyBanner(alert: alert).plainRow()
            }
            // A request looks like any other chat, marked "Message request".
            ForEach(requests) { request in
                Button { router.show(.request(request.id)) } label: {
                    RequestRow(request: request, selected: router.isSplit && router.path.first == .request(request.id))
                }
                .buttonStyle(.plain)
                .plainRow()
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button { model.delete(request) } label: { Label("Delete", systemImage: "trash") }
                        .tint(.red)
                }
            }
            ForEach(sentRequests) { request in
                Button { router.show(.sentRequest(request.id)) } label: {
                    SentRequestRow(request: request)
                }
                .buttonStyle(.plain)
                .plainRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { model.cancelRequest(request.id) } label: { Label("Remove", systemImage: "trash") }
                            .tint(.red)
                    }
            }
            if supportShown {
                Button { router.show(.supportChat) } label: { SupportRow() }
                    .buttonStyle(.plain)
                    .plainRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { deletingSupport = true } label: { Label("Delete", systemImage: "trash") }
                            .tint(.red)
                    }
                    .contextMenu {
                        Button("Delete", role: .destructive) { deletingSupport = true }
                    }
            }
            ForEach(chats) { chat in
                Button { router.show(.chat(chat.id)) } label: {
                    ChatRow(chat: chat, selected: isSelected(chat))
                }
                .buttonStyle(.plain)
                .plainRow()
                // Swipe right: mark it unread (or read), or pin it.
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button { model.setMarkedUnread(chat.id, !model.showsUnread(chat)) } label: {
                        Label(model.showsUnread(chat) ? "Mark as read" : "Mark as unread",
                              systemImage: model.showsUnread(chat) ? "envelope.open" : "envelope.badge")
                    }
                    .tint(WD.blue)
                    Button { model.update(chat.id) { $0.pinned.toggle() } } label: {
                        Label(chat.pinned ? "Unpin" : "Pin", systemImage: chat.pinned ? "pin.slash" : "pin")
                    }
                    .tint(.orange)
                }
                // Swipe left: Delete or Mute (Mute asks for how long).
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button { deleting = chat } label: { Label("Delete", systemImage: "trash") }
                        .tint(.red)
                    Button { if chat.muted { model.unmute(chat.id) } else { muting = chat } } label: {
                        Label(chat.muted ? "Unmute" : "Mute", systemImage: chat.muted ? "bell" : "bell.slash")
                    }
                    .tint(WD.text2)
                }
                .contextMenu {
                    Button {
                        model.setMarkedUnread(chat.id, !model.showsUnread(chat))
                    } label: {
                        Label(model.showsUnread(chat) ? "Mark as read" : "Mark as unread",
                              systemImage: model.showsUnread(chat) ? "envelope.open" : "envelope.badge")
                    }
                    Button { model.update(chat.id) { $0.pinned.toggle() } } label: {
                        Label(chat.pinned ? "Unpin" : "Pin", systemImage: chat.pinned ? "pin.slash" : "pin")
                    }
                    if chat.muted {
                        Button { model.unmute(chat.id) } label: { Label("Unmute", systemImage: "bell") }
                    } else {
                        Menu {
                            ForEach(MuteLength.allCases) { length in
                                Button(length.label) { model.mute(chat.id, for: length) }
                            }
                        } label: { Label("Mute", systemImage: "bell.slash") }
                    }
                    Button(role: .destructive) { deleting = chat } label: { Label("Delete", systemImage: "trash") }
                }
            }
            let hits = messageHits
            if !hits.isEmpty {
                Text("Messages").wdFont(13, .semibold).foregroundStyle(WD.text2)
                    .textCase(.uppercase)
                    .padding(.horizontal, 20).padding(.top, 10)
                    .plainRow()
                ForEach(hits) { hit in
                    Button {
                        model.jumpTo = hit.messageID
                        router.show(.chat(hit.chatID))
                    } label: { MessageHitRow(hit: hit) }
                        .buttonStyle(.plain)
                        .plainRow()
                }
            } else if search.trimmingCharacters(in: .whitespaces).count >= AppModel.shortestSearch && chats.isEmpty && requests.isEmpty {
                Text("Nothing found").wdFont(15).foregroundStyle(WD.text2)
                    .frame(maxWidth: .infinity).padding(.top, 30)
                    .plainRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomSheet(isPresented: Binding(get: { muting != nil }, set: { if !$0 { muting = nil } })) {
            if let chat = muting { MuteSheet(chatID: chat.id) { muting = nil } }
        }
        .supportDeleteAlert(isPresented: $deletingSupport) {
            if router.path.contains(.supportChat) { router.popToRoot() }
        }
        .wdAlert(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                 WDAlertContent(logID: "delete-chat", title: "Delete this chat?",
                                message: deleting?.isGroup == true
                                    ? "The messages are removed from this device. You stay in the group, and the chat comes back if someone writes in it. To leave the group, open it and choose Leave."
                                    : "The messages are removed from this device. The other person keeps their copy.",
                                confirmTitle: "Delete")) {
            if let chat = deleting {
                if router.path.contains(.chat(chat.id)) { router.popToRoot() }
                model.deleteChat(chat.id)
            }
            deleting = nil
        }
    }

    private func isSelected(_ chat: Chat) -> Bool {
        router.isSplit && router.path.first == .chat(chat.id)
    }
}

private extension View {
    /// A list row that looks like the rows did before: full width, no lines, no background.
    func plainRow() -> some View {
        self
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// A message request in the chat list. The message itself stays hidden until it is opened.
struct RequestRow: View {
    let request: MessageRequest
    var selected = false

    var body: some View {
        HStack(spacing: 14) {
            Avatar(name: request.name, tone: request.tone, size: .medium,
                   icon: request.group == nil ? nil : .users, iconSize: 30)
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(request.name).wdFont(20, .semibold).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(request.time).wdFont(14).foregroundStyle(WD.text2)
                }
                HStack(spacing: 8) {
                    Text(request.group == nil ? "Message request" : "Group invite")
                        .wdFont(17, .semibold)
                        .foregroundStyle(WD.blue)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if !selected { UnreadBadge(count: 1) }
                }
            }
        }
        .padding(.horizontal, selected ? 10 : 20)
        .padding(.vertical, 12)
        .background(selected ? WD.card : .clear, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, selected ? 10 : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Message request from \(request.name)")
    }
}

struct ChatRow: View {
    let chat: Chat
    var selected = false

    var body: some View {
        HStack(spacing: 14) {
            Avatar(name: chat.shownName, tone: chat.tone, size: .medium,
                   icon: chat.isNotes ? .edit : (chat.isGroup ? .users : nil), iconSize: 30,
                   photoOf: chat.isNotes ? nil : (chat.groupID.map(AppModel.groupPhotoKey) ?? chat.contact?.accountID))
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(chat.shownName).wdFont(20, .semibold).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(chat.time).wdFont(14).foregroundStyle(WD.text2)
                }
                HStack(spacing: 8) {
                    Text(chat.preview).wdFont(17).foregroundStyle(WD.text2).lineLimit(1)
                    Spacer(minLength: 0)
                    if chat.muted { WDIcon(.mute, 16, label: "Muted").foregroundStyle(WD.text2) }
                    if chat.pinned { WDIcon(.pin, 16, label: "Pinned").foregroundStyle(WD.text2) }
                    if chat.unread > 0 && !selected {
                        UnreadBadge(count: chat.unread)
                    } else if chat.markedUnread && !selected {
                        // Marked unread by hand: a dot, since nothing new came.
                        Circle().fill(WD.blue).frame(width: 14, height: 14).accessibilityLabel("Marked unread")
                    }
                    // If the last message is ours, how far it got. At the right edge, under the time.
                    if let status = chat.lastSentStatus, !chat.isNotes { StatusChecks(status: status) }
                }
            }
        }
        .padding(.horizontal, selected ? 10 : 20)
        .padding(.vertical, 12)
        .background(selected ? WD.card : .clear, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, selected ? 10 : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Choosing how long to mute a chat for, or turning the mute off.
struct MuteSheet: View {
    @Environment(AppModel.self) private var model
    let chatID: Chat.ID
    var onClose: () -> Void

    var body: some View {
        let chat = model.chat(chatID)
        SheetPanel(bottom: 12) {
            Text("Mute \(chat?.shownName ?? "this chat")").wdFont(18, .bold)
                .padding(.horizontal, 12).padding(.bottom, 6)
            ListGroup(margin: 0) {
                if chat?.muted == true {
                    NavRow(title: "Unmute", accessory: nil, minHeight: 56) { model.unmute(chatID); onClose() }
                }
                ForEach(MuteLength.allCases) { length in
                    NavRow(title: length.label, accessory: nil, minHeight: 56) { model.mute(chatID, for: length); onClose() }
                }
            }
            ListGroup(margin: 0) {
                NavRow(title: "Cancel", accessory: nil, minHeight: 56) { onClose() }
            }
            .padding(.top, 6)
        }
    }
}

/// A request we sent that has not been answered yet.
struct SentRequestRow: View {
    let request: AppModel.SentRequest

    var body: some View {
        HStack(spacing: 14) {
            Avatar(name: request.name, tone: request.tone, size: .medium)
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(request.handle).wdMono(17, .semibold).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(request.time).wdFont(14).foregroundStyle(WD.text2)
                }
                HStack(spacing: 6) {
                    Image(systemName: "paperplane").font(.system(size: 14))
                    Text(request.waitingLabel()).wdFont(17)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(WD.text2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Request sent to \(request.handle), waiting for a reply. \(request.waitingLabel())")
    }
}

struct ChatListSkeleton: View {
    private let widths: [(CGFloat, CGFloat)] = [(150, 230), (110, 200), (170, 250), (130, 190), (140, 220), (100, 210)]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                HStack(spacing: 12) {
                    Skeleton(width: 64, height: 64, radius: 32)
                    VStack(alignment: .leading, spacing: 9) {
                        Skeleton(width: width.0, height: 14)
                        Skeleton(width: width.1, height: 12)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement()
        .accessibilityLabel("Loading chats")
    }
}

// MARK: - 08 New chat sheet

struct NewChatSheet: View {
    var onClose: () -> Void
    var onEnterHandle: () -> Void
    var onNewGroup: () -> Void
    var onScan: () -> Void
    var onShareLink: () -> Void
    /// Opens the person's own notes chat. Nil where it isn't offered.
    var onNotes: (() -> Void)? = nil
    /// People whose chat was deleted: offered again, so they can be written to without looking them up.
    var earlier: [(id: String, name: String)] = []
    var onOpenEarlier: (String) -> Void = { _ in }

    var body: some View {
        SheetPanel(bottom: 40) {
            HStack {
                Text("New chat").wdFont(22, .bold)
                Spacer()
                NavIconButton(icon: .close, label: "Close", size: 22, color: WD.text2, action: onClose)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)

            ListGroup(margin: 0) {
                row(.user, "Enter a handle", onEnterHandle)
                row(.users, "New group", onNewGroup)
                row(.qr, "Scan QR code", onScan)
                row(.link, "Share my invite link", onShareLink)
                if let onNotes { row(.edit, "My Notes", onNotes) }
            }
            if !earlier.isEmpty {
                Text("Earlier chats").wdFont(14, .semibold).foregroundStyle(WD.text2)
                    .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
                ListGroup(margin: 0) {
                    ForEach(earlier.prefix(6), id: \.id) { person in
                        NavRow(icon: .user, title: person.name, minHeight: 56) { onOpenEarlier(person.id) }
                    }
                }
            }
        }
        .foregroundStyle(.white)
    }

    private func row(_ icon: Icon, _ title: String, _ action: @escaping () -> Void) -> some View {
        NavRow(icon: icon, title: title, minHeight: 56, action: action)
    }
}

// MARK: - 09 Enter a handle

struct EnterHandleScreen: View {
    enum Lookup: Equatable {
        case idle, checking, notFound
        case failed(String)
        case found(HandleLookup)
    }

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    @State private var input: String
    @State private var lookup: Lookup
    /// The input that `lookup` belongs to.
    @State private var checkedInput: String
    @State private var unavailable = false
    /// Return was pressed: only then does the field say anything is wrong with what is typed. Typing again clears it.
    @State private var submitted: Bool
    @State private var message = ""
    @State private var sending = false
    @State private var failure = ""
    @State private var showFailure = false
    @FocusState private var focused: Bool
    /// Whether the request's message box has the cursor (it is a text view of its own, not a SwiftUI field).
    @State private var messageFocused = false

    private static let messageLimit = 500

    init(input: String = "", lookup: Lookup = .idle) {
        _input = State(initialValue: input)
        _lookup = State(initialValue: lookup)
        _checkedInput = State(initialValue: lookup == .idle ? "" : input)
        // A screen opened with a handle already in it says what is wrong with it at once.
        _submitted = State(initialValue: !input.isEmpty)
    }

    private var isValid: Bool { Handle.isValid(input) }
    private var progress: Handle.Progress { Handle.progress(input) }
    /// Nothing is said while someone types. After Return, a handle that is not one is called wrong, and why.
    private var isInvalid: Bool { submitted && progress != .valid }

    private var problemText: String {
        switch progress {
        case .empty: return "Enter a handle."
        case .valid: return ""
        case .typing: return "That doesn't look like a handle. It looks like name.abcd1234."
        case .wrong(let problem):
            switch problem {
            case .character: return "Before the dot, a handle uses only letters, numbers and underscores. Check for a space or symbol."
            case .vowel: return "The 4 letters after the dot never include a, e, i, o or u. Check the spelling with your friend."
            case .tooLong: return "That's longer than a handle. It looks like name.abcd1234."
            case .shortName: return "The name before the dot has at least 3 characters."
            case .format: return "That doesn't look like a handle. It looks like name.abcd1234."
            }
        }
    }

    private var fieldState: FieldState {
        if isInvalid || lookup == .notFound { return .invalid }
        if case .found = lookup { return .valid }
        return .focused
    }

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Enter a handle", backTitle: "Back", onBack: router.backAction)
            FillScroll {
                VStack(alignment: .leading, spacing: 16) {
                    field
                    result
                    // Tapping empty space closes the keyboard.
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .contentShape(Rectangle())
                        .onTapGesture { dismissKeyboard() }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            // Dragging the screen closes the keyboard.
            .scrollDismissesKeyboard(.interactively)
        }
        .wdScreen()
        // The message bar rides on top of the keyboard, and the screen scrolls on its own.
        // On an iPad or Mac the bar runs to the bottom edge, 68 points tall like the chat's own message bar, so its top border
        // meets the tab bar's at the divider. (Inside the bottom safe area it sat about 12 points higher.)
        .safeAreaInset(edge: .bottom, spacing: 0) { messageBar.ignoresSafeArea(.container, edges: router.isSplit ? .bottom : []) }
        .onAppear { focused = input.isEmpty }
        .task(id: input) { await check() }
        // Typing again takes the error away.
        .onChange(of: input) { submitted = false }
        // Once the handle is found, the keyboard gets out of the way.
        .onChange(of: lookup) { _, new in
            if case .found = new { focused = false }
        }
        .onChange(of: message) { _, new in
            if new.count > Self.messageLimit { message = String(new.prefix(Self.messageLimit)) }
        }
        .wdAlert(isPresented: $unavailable,
                 WDAlertContent(logID: "requests-unavailable", title: "Not available yet",
                                message: "Requests can't be delivered in this build yet. Your account and this handle are real.",
                                confirmTitle: "OK", cancelTitle: nil))
        .wdAlert(isPresented: $showFailure,
                 WDAlertContent(logID: "request-failed", title: "Couldn't send the request", message: failure,
                                confirmTitle: "OK", cancelTitle: nil))
    }

    private var field: some View {
        HStack(spacing: 10) {
            TextField("Handle", text: $input, prompt: Text("name.abcd1234").foregroundStyle(WD.text2))
                .wdMono(17)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.go)
                .onSubmit { submitted = true }
                .focused($focused)
            if case .found = lookup {
                WDIcon(.checkCircle, 22).foregroundStyle(WD.green)
            } else if isInvalid || lookup == .notFound {
                WDIcon(.warning, 22).foregroundStyle(WD.redText)
            } else if lookup == .checking {
                SpinningIcon(icon: .retry).foregroundStyle(WD.text2)
            }
        }
        .wdField(fieldState, minHeight: 54)
    }

    @ViewBuilder private var result: some View {
        if isInvalid {
            Text(problemText)
                .wdFont(13)
                .foregroundStyle(WD.redText)
        } else {
            switch lookup {
            case .idle:
                EmptyView()
            case .checking:
                Text("Looking up this handle...").wdFont(13).foregroundStyle(WD.text2)
            case .notFound:
                Banner(kind: .error, text: "No one has this handle. Check the spelling with your friend.")
            case .failed(let message):
                Banner(kind: .error, text: message)
            case .found(let found):
                foundCard(found)
            }
        }
    }

    /// Someone already in your chats opens their chat. Everyone else gets the request.
    @ViewBuilder private func foundCard(_ found: HandleLookup) -> some View {
        if let chat = model.existingChat(for: found.accountID) {
            existingCard(chat)
        } else {
            requestCard(found)
        }
    }

    private func existingCard(_ chat: Chat) -> some View {
        VStack(spacing: 18) {
            VStack(spacing: 12) {
                Avatar(name: chat.shownName, tone: chat.tone, size: .large)
                Text(chat.shownName).wdFont(24, .bold)
                Text("You already chat with \(chat.shownName).")
                    .wdFont(15, .medium)
                    .foregroundStyle(WD.textSoft)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
            Button("Open chat") {
                router.tab = .chats
                router.show(.chat(chat.id))
            }
            .buttonStyle(.wdPrimary)
        }
        .padding(.top, 6)
    }

    private func requestCard(_ found: HandleLookup) -> some View {
        VStack(spacing: 22) {
            VStack(spacing: 12) {
                Avatar(name: found.name, tone: found.tone, size: .large)
                Text(found.name).wdFont(24, .bold)
                AgeBadge(age: found.age)
                Text(ageNote(found.age))
                    .wdFont(14)
                    .lineSpacing(3)
                    .foregroundStyle(WD.text2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 270)
                    // Always as tall as its words need, never cut short with "...".
                    .fixedSize(horizontal: false, vertical: true)
                // The step that is easy to miss: the request is the message below.
                Text("Write a message below and send it to ask \(found.name) to chat. They choose whether to accept.")
                    .wdFont(15, .medium)
                    .lineSpacing(3)
                    .foregroundStyle(WD.textSoft)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture { dismissKeyboard() }
        }
        .padding(.top, 6)
    }

    private func ageNote(_ age: AccountAge) -> String {
        if age.needsCare { return "Brand new accounts are an increased risk. Only request if you know them." }
        return age == .underAYear ? "This account is less than a year old."
                                  : "This account has been around for a long time."
    }

    /// Once a handle is found: a message box that grows with what is typed, and a send button,
    /// like the chat screen. A request needs a message.
    @ViewBuilder private var messageBar: some View {
        if case .found(let found) = lookup, model.existingChat(for: found.accountID) == nil {
            HStack(alignment: .bottom, spacing: 8) {
                // The same box as the chat's: Return sends on a keyboard with real keys, Shift+Return starts a new line.
                MessageTextView(text: $message, focused: $messageFocused, panel: nil, placeholder: "Send a message to request",
                                onTapWhilePanelUp: {},
                                onReturn: {
                                    guard !sending, !trimmedMessage.isEmpty, Limits.fits(message) else { return }
                                    dismissKeyboard()
                                    Task { await send(found) }
                                })
                    .frame(minHeight: 44)
                    .background(WD.secondary, in: RoundedRectangle(cornerRadius: 22))
                Button {
                    dismissKeyboard()
                    Task { await send(found) }
                } label: {
                    Group {
                        if sending {
                            ProgressView().tint(.white)
                        } else {
                            WDIcon(.send, 24, weight: .semibold).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .background(WD.primaryGradient, in: Circle())
                }
                .disabled(sending || trimmedMessage.isEmpty || !Limits.fits(message))
                .opacity(trimmedMessage.isEmpty || !Limits.fits(message) ? 0.4 : 1)
                .accessibilityLabel("Send request")
            }
            .padding(.horizontal, 10)
            .padding(.top, router.isSplit ? 10 : 8)
            .padding(.bottom, router.isSplit ? 14 : 8)
            .background(WD.bg)
            .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
        }
    }

    private func dismissKeyboard() {
        focused = false
        messageFocused = false
    }

    private var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(_ found: HandleLookup) async {
        guard !trimmedMessage.isEmpty else { return }
        // Already a contact: no request, just their chat.
        if let chat = model.existingChat(for: found.accountID) {
            router.tab = .chats
            router.show(.chat(chat.id))
            return
        }
        guard model.backend.canSendMessages else {
            unavailable = true
            return
        }
        sending = true
        defer { sending = false }
        do {
            try await model.sendRequest(to: found, handle: Handle.normalize(input),
                                        text: trimmedMessage)
            // Back to Chats, where the request now shows as "Requested".
            router.tab = .chats
            router.popToRoot()
        } catch {
            AppLog.error("chat", "Request not sent: \(error)")
            failure = error.localizedDescription
            showFailure = true
        }
    }

    private func check() async {
        guard isValid else {
            lookup = .idle
            checkedInput = ""
            return
        }
        // A state passed in for the gallery is kept as is.
        guard input != checkedInput else { return }
        lookup = .checking
        do {
            let found = try await model.backend.lookUp(handle: Handle.normalize(input))
            guard !Task.isCancelled else { return }
            lookup = found.map(Lookup.found) ?? .notFound
        } catch {
            guard !Task.isCancelled else { return }
            lookup = .failed(error.localizedDescription)
        }
        checkedInput = input
    }
}

/// A message found by search: which chat, when, and the words around the match with the match in colour.
struct MessageHitRow: View {
    let hit: MessageHit

    private var snippet: AttributedString {
        var text = AttributedString(hit.snippet)
        if let range = Range(hit.matchRange, in: text) {
            text[range].foregroundColor = WD.blue
            text[range].font = Font.system(size: 15, weight: .semibold)
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(hit.chatName).wdFont(16, .semibold).lineLimit(1)
                Spacer(minLength: 0)
                Text(hit.time).wdFont(13).foregroundStyle(WD.text2)
            }
            Text(snippet).wdFont(15).foregroundStyle(WD.textSoft).lineLimit(2)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
