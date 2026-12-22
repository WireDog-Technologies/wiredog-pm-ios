import SwiftUI

/// Signed-in app: tabs on iPhone, two columns on iPad and Mac.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var router = Router()
    @State private var newChatOpen = false
    @State private var scanning = false
    @State private var sharing = false
    @State private var galleryOpen = false

    /// Goes to the conversation a tapped alert was about, if this phone has it.
    private func openPendingThread() {
        guard let thread = AppDelegate.pendingThread, model.phase == .main else { return }
        guard let chat = model.chats.first(where: { ($0.groupID ?? $0.contact?.accountID) == thread && !$0.removed }) else {
            // Not loaded yet, or not a chat here: give up once the list is there.
            if !model.chats.isEmpty { AppDelegate.pendingThread = nil }
            return
        }
        AppDelegate.pendingThread = nil
        router.tab = .chats
        router.popToRoot()
        router.show(.chat(chat.id))
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                splitLayout
            } else {
                stackLayout
            }
        }
        .environment(router)
        .fullScreenCover(item: Bindable(model).signInFix) { SignInFixScreen(fix: $0).environment(model).environment(router) }
        .alert("Couldn't call", isPresented: Binding(get: { model.callProblem != nil }, set: { if !$0 { model.callProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.callProblem ?? "") }
        // Disappearing messages go the moment their time is up.
        .task {
            while !Task.isCancelled {
                model.removeExpired()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        // Looks for new messages while the app is open.
        .task(id: scenePhase) {
            if scenePhase == .active {
                // First, what was already read while the app was closed: it shows at once, before any network.
                model.applyWaiting()
                Notifications.clearDelivered()
                model.startPush()
                await model.runInbox()
            }
        }
        .onAppear {
            router.isSplit = sizeClass == .regular
            // A tap on a message alert opens that conversation (also when the tap is what launched the app).
            AppDelegate.onOpenThread = { openPendingThread() }
            openPendingThread()
        }
        .onChange(of: model.chats.count) { openPendingThread() }
        .onChange(of: sizeClass) { _, newValue in
            router.isSplit = newValue == .regular
        }
        .onChange(of: router.tab) {
            if !router.isSplit { router.popToRoot() }
            if router.tab == .calls { model.missedCallsUnseen = 0 }
        }
        // A call missed while the Calls tab is open is seen at once.
        .onChange(of: model.missedCallsUnseen) { _, count in
            if count > 0 && router.tab == .calls { model.missedCallsUnseen = 0 }
        }
        .bottomSheet(isPresented: $newChatOpen) { newChatSheet }
        .fullScreenCover(isPresented: $scanning) {
            AddByQRScreen { handle in
                scanning = false
                router.show(.addHandle(handle))
            }
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(items: [Handle.inviteLink(for: model.profile.handle)])
        }
        #if DEMO_DATA
        .fullScreenCover(isPresented: $galleryOpen) { ScreenGallery() }
        #endif
    }

    // MARK: iPhone

    private var stackLayout: some View {
        @Bindable var router = router

        return NavigationStack(path: $router.path) {
            tabs(barHeight: 84)
                .wdScreen(wide: true)
                .navigationDestination(for: Route.self) { destination($0) }
        }
    }

    // MARK: iPad and Mac

    private var splitLayout: some View {
        @Bindable var router = router

        return GeometryReader { proxy in
            HStack(spacing: 0) {
                tabs(barHeight: 68)
                    .wdScreen(wide: true)
                    .frame(width: min(380, max(300, proxy.size.width * 0.38)))
                Rectangle().fill(WD.divider).frame(width: 1).ignoresSafeArea()
                NavigationStack(path: $router.path) {
                    PickAChatView()
                        .navigationDestination(for: Route.self) { destination($0) }
                }
            }
        }
        .background(WD.bg.ignoresSafeArea())
    }

    // MARK: Shared

    private func tabs(barHeight: CGFloat) -> some View {
        @Bindable var router = router

        return VStack(spacing: 0) {
            Group {
                switch router.tab {
                case .chats:
                    ChatListScreen { newChatOpen = true }
                case .calls:
                    CallsScreen()
                case .settings:
                    SettingsHomeScreen(onGallery: galleryAction)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            BottomTabBar(selection: $router.tab, badges: [.chats: model.unreadChatsCount, .calls: model.missedCallsUnseen], height: barHeight)
        }
    }

    private var galleryAction: (() -> Void)? {
        #if DEMO_DATA
        return { galleryOpen = true }
        #else
        return nil
        #endif
    }

    private var newChatSheet: some View {
        NewChatSheet(
            onClose: { newChatOpen = false },
            onEnterHandle: {
                newChatOpen = false
                router.show(.enterHandle)
            },
            onNewGroup: {
                newChatOpen = false
                router.show(.newGroup)
            },
            onScan: {
                newChatOpen = false
                scanning = true
            },
            onShareLink: {
                newChatOpen = false
                sharing = true
            },
            onNotes: {
                newChatOpen = false
                if let id = model.openNotes() { router.show(.chat(id)) }
            },
            earlier: model.earlierContacts,
            onOpenEarlier: { accountID in
                newChatOpen = false
                if let id = model.chatAgain(with: accountID) { router.show(.chat(id)) }
            })
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        switch route {
        case .chat(let id): ConversationScreen(chatID: id).id(id)
        case .chatInfo(let id): ChatInfoScreen(chatID: id)
        case .safetyNumber(let id): SafetyNumberScreen(chatID: id)
        case .keyCheck(let id): SafetyNumberScreen(chatID: id, fromKeyCheck: true)
        case .memberSafetyNumber(let id, let member): SafetyNumberScreen(chatID: id, memberID: member)
        case .messageInfo(let chat, let message): MessageInfoScreen(chatID: chat, messageID: message)
        case .chatMedia(let id): ChatMediaScreen(chatID: id)
        case .groupInfo(let id): GroupInfoScreen(chatID: id)
        case .newGroup: NewGroupScreen()
        case .enterHandle: EnterHandleScreen()
        case .addHandle(let handle): EnterHandleScreen(input: handle)
        case .sentRequest(let id): SentRequestScreen(id: id)
        case .timer(let target): DisappearingMessagesScreen(target: target)
        case .requests: RequestListScreen()
        case .request(let id): requestDestination(id)
        case .profile: ProfileScreen()
        case .privacy: PrivacyScreen()
        case .account: AccountScreen()
        case .accountData: AccountDataScreen()
        case .devices: DevicesScreen()
        case .recoveryKey: RecoveryKeyScreen()
        case .backups: BackupsScreen()
        case .appearance: AppearanceScreen()
        case .appIcon: AppIconScreen()
        case .chatColor: ChatColorScreen()
        case .recipientChatColor: ChatColorScreen(incoming: true)
        case .wallpaper: WallpaperScreen()
        case .notificationSettings: NotificationSettingsScreen()
        case .notificationShow: NotificationShowScreen()
        case .notificationMuted: NotificationMutedScreen()
        case .help: HelpScreen()
        case .faq: FAQScreen()
        case .contactUs: ContactUsScreen()
        case .supportChat: SupportChatScreen()
        case .debugLog: DebugLogScreen()
        case .moreFromWireDog: MoreFromWireDogScreen()
        case .blocked: BlockedScreen()
        case .appLock: AppLockScreen()
        case .licenses: LicensesScreen()
        }
    }

    @ViewBuilder private func requestDestination(_ id: MessageRequest.ID) -> some View {
        if let request = model.requests.first(where: { $0.id == id }) {
            RequestScreen(request: request)
        } else {
            Color.clear.wdScreen()
        }
    }
}

/// Right column with nothing selected.
struct PickAChatView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image("LogoMessenger").resizable().scaledToFit().frame(width: 88, height: 88).opacity(0.5)
                .accessibilityHidden(true)
            Text("Pick a chat").wdFont(24, .bold)
            Text("Choose someone from the list, or tap the new chat button.")
                .wdFont(16)
                .foregroundStyle(WD.text2)
                .frame(maxWidth: 300)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 40)
        .frame(maxHeight: .infinity)
        .wdScreen()
    }
}
