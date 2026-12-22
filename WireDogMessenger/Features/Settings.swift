import PhotosUI
import SwiftUI
import UserNotifications

// MARK: - 21 Settings home

struct SettingsHomeScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router
    var onGallery: (() -> Void)? = nil
    @State private var inviting = false

    var body: some View {
        VStack(spacing: 0) {
            LargeTitle(title: "Settings", top: router.isSplit ? 22 : 10)
            ScrollView {
                VStack(spacing: 14) {
                    UpdateAvailableBanner()
                    profileCard
                    ListGroup {
                        NavRow(icon: .user, title: "Account") { open(.account, "Open your account settings") }
                        NavRow(icon: .lock, title: "Privacy") { router.show(.privacy) }
                        NavRow(icon: .devices, title: "Devices") { open(.devices, "Open your devices") }
                        NavRow(icon: .key, title: "Recovery Key") { router.show(.recoveryKey) }
                        NavRow(icon: .backup, title: "Backups") { router.show(.backups) }
                        NavRow(icon: .bell, title: "Notifications") { router.show(.notificationSettings) }
                        NavRow(icon: .image, title: "Appearance") { router.show(.appearance) }
                        NavRow(icon: .help, title: "Help") { router.show(.help) }
                    }
                    ListGroup {
                        NavRow(icon: .shield, title: "More from WireDog") { router.show(.moreFromWireDog) }
                        if AppConfig.inviteURL != nil {
                            NavRow(icon: .share, title: "Invite Your Friends", accessory: nil) { inviting = true }
                        }
                    }
                    if let onGallery {
                        ListGroup {
                            NavRow(icon: .eye, title: "Screen gallery (test builds)", action: onGallery)
                        }
                    }
                }
                .padding(.bottom, 14)
            }
        }
        // The system share sheet: Messages, Mail and any other app, with this app's store link.
        .sheet(isPresented: $inviting) {
            if let url = AppConfig.inviteURL {
                ShareSheet(items: ["I'm using WireDog Private Messenger: private, encrypted chat with no phone number or email needed.", url])
            }
        }
    }

    /// Account and Devices open freely. What is sensitive inside them asks at the moment of the action,
    /// not at the door: showing or replacing the Recovery Key, linking a device, deleting, exporting.
    private func open(_ route: Route, _ reason: String) {
        router.show(route)
    }

    private var profileCard: some View {
        Button { router.show(.profile) } label: {
            HStack(spacing: 14) {
                Avatar(name: model.profile.displayName, tone: .violet, size: .medium, photoOf: AppModel.ownPhotoKey)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.profile.displayName).wdFont(20, .bold)
                    Text(model.profile.handle).wdMono(13).foregroundStyle(WD.text2)
                }
                Spacer(minLength: 0)
                WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
            }
            .padding(14)
            .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }
}

/// Standard chrome for a pushed settings screen.
struct SettingsPage<Content: View>: View {
    @Environment(Router.self) var router
    let title: String
    var spacing: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: title, backTitle: "Settings", onBack: router.backAction)
            ScrollView {
                VStack(spacing: spacing) { content }
                    .padding(.top, 18)
                    .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }
}

// MARK: - 22 Profile

struct ProfileScreen: View {
    @Environment(AppModel.self) private var model

    @State private var confirmNewHandle: Bool
    @State private var editingName = false
    @State private var name = ""
    @State private var sharing = false
    @State private var showQR = false
    @State private var failure = ""
    @State private var showFailure = false
    @State private var photoMenu = false
    @State private var pickingPhoto = false
    @State private var takingPhoto = false
    @State private var picked: PhotosPickerItem?
    @State private var cropping: CropRequest?

    init(confirmNewHandle: Bool = false) {
        _confirmNewHandle = State(initialValue: confirmNewHandle)
    }

    var body: some View {
        SettingsPage(title: "Profile") {
            VStack(spacing: 8) {
                Avatar(name: model.profile.displayName, tone: .violet, size: .large, photoOf: AppModel.ownPhotoKey)
                LinkButton(title: model.profilePhoto == nil ? "Add photo" : "Edit photo") { photoMenu = true }
            }
            .confirmationDialog("Profile photo", isPresented: $photoMenu) {
                Button("Choose from library") { pickingPhoto = true }
                Button("Take a photo") { takingPhoto = true }
                if model.profilePhoto != nil { Button("Remove photo", role: .destructive) { model.setProfilePhoto(nil) } }
                Button("Cancel", role: .cancel) {}
            }
            .photosPicker(isPresented: $pickingPhoto, selection: $picked, matching: .images)
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        cropping = CropRequest(image: image)
                    } else { failure = "Couldn't use that photo."; showFailure = true }
                }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker { image in cropping = CropRequest(image: image) }
                    .ignoresSafeArea()
            }
            // Choosing the part of the picture that becomes the photo.
            .fullScreenCover(item: $cropping) { request in
                AvatarCropper(image: request.image) { result in
                    cropping = nil
                    guard let result else { return }
                    if let photo = MediaPrep.avatar(from: result) { model.setProfilePhoto(photo) }
                    else { failure = "Couldn't use that photo."; showFailure = true }
                }
            }
            VStack(spacing: 8) {
                ListGroup {
                    Button {
                        name = model.profile.displayName
                        editingName = true
                    } label: {
                        HStack(spacing: 12) {
                            Text("Name").wdFont(14).foregroundStyle(WD.text2).frame(minWidth: 60, alignment: .leading)
                            Text(model.profile.displayName).wdFont(17)
                            Spacer(minLength: 0)
                        }
                        .listRow(minHeight: 56)
                    }
                    .buttonStyle(.plain)
                }
                Footnote(text: "This is your display name. Change it any time.")
            }
            SectionHeader(title: "Your handle", top: 4, bottom: 0)
            handleCard
            VStack(spacing: 8) {
                ListGroup {
                    DestructiveRow(icon: .retry, title: "Get a new handle") { confirmNewHandle = true }
                }
                Footnote(text: "If your handle gets out, you can reset it. Your existing chats and contacts aren't affected.")
            }
        }
        .wdAlert(isPresented: $confirmNewHandle,
                 WDAlertContent(logID: "new-handle", title: "Get a new handle?",
                                message: "Your old handle stops working right away. Your chats aren't affected.",
                                confirmTitle: "Get a new handle")) {
            Task {
                do {
                    try await model.replaceHandle()
                } catch {
                    failure = error.localizedDescription
                    showFailure = true
                }
            }
        }
        .wdAlert(isPresented: $showFailure,
                 WDAlertContent(logID: "new-handle-failed", title: "Couldn't get a new handle", message: failure,
                                confirmTitle: "OK", cancelTitle: nil))
        .alert("Display name", isPresented: $editingName) {
            TextField("Name", text: $name)
            Button("Save") {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { model.profile.displayName = trimmed }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(items: [Handle.inviteLink(for: model.profile.handle)])
        }
        .sheet(isPresented: $showQR) { HandleQRSheet(profile: model.profile) }
    }

    private var handleCard: some View {
        VStack(spacing: 12) {
            Text(model.profile.handle)
                .wdMono(22, .bold)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                action("Copy", .copy) { Clipboard.copy(model.profile.handle) }
                action("Share", .share) { sharing = true }
                action("QR", .qr) { showQR = true }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private func action(_ title: String, _ icon: Icon, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { IconLabel(title: title, icon: icon, size: 18) }
            .buttonStyle(WDButtonStyle(kind: .tonal, height: 40))
    }
}

// MARK: - 23 Privacy

struct PrivacyScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var model = model

        SettingsPage(title: "Privacy", spacing: 6) {
            ListGroup {
                ToggleRow(title: "Read receipts", isOn: $model.readReceipts)
                ToggleRow(title: "Typing indicators", isOn: $model.typingIndicators)
            }
            Footnote(text: "If you turn these off, you won't see other people's either.")

            ListGroup {
                ToggleRow(title: "Link previews", isOn: $model.linkPreviewsOn)
            }
            .padding(.top, 8)
            Footnote(text: "When you type a web address, your device asks that website for its title and picture, the same way the system does for its own link cards. The website can see your device's internet address and language (hide the address with a VPN). The people you send it to never contact the website, and they see the card whatever their own setting is. Off by default.")

            ListGroup {
                NavRow(title: "Disappearing messages for new chats", value: model.defaultTimer.title,
                       minHeight: 56) { router.push(.timer(.newChats)) }
            }
            .padding(.top, 8)
            Footnote(text: "Applies to new chats only. Each chat can set its own.")

            ListGroup {
                NavRow(title: "App lock", value: model.appLock ? (model.appLockUsesPIN ? "PIN" : AuthMethod.device().lockChoice) : "Off",
                       minHeight: 56) { router.push(.appLock) }
                ToggleRow(title: "Hide the app in the app switcher", isOn: $model.hideInSwitcher)
            }
            .padding(.top, 8)

            CallRelayRows()
                .padding(.top, 8)

            MaximumPrivacyRows()
                .padding(.top, 8)

            ListGroup {
                NavRow(title: "Blocked people",
                       value: model.blockedPeople.isEmpty ? "None" : "\(model.blockedPeople.count)",
                       minHeight: 56) { router.push(.blocked) }
            }
            .padding(.top, 8)
        }
    }

}

// MARK: - Other screens
// Plain versions in the same components, until they are designed.

struct BlockedScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(title: "Blocked people") {
            if model.blockedPeople.isEmpty {
                Footnote(text: "You haven't blocked anyone.", centered: true)
            } else {
                ListGroup {
                    ForEach(model.blockedPeople) { person in
                        HStack(spacing: 12) {
                            Avatar(name: person.name, tone: person.tone, size: .small, photoOf: person.id)
                            Text(person.name).wdFont(17).lineLimit(1)
                            Spacer()
                            Button("Unblock") { model.unblock(person.id) }
                                .wdFont(15, .semibold)
                                .foregroundStyle(WD.blue)
                        }
                        .listRow()
                    }
                }
                Footnote(text: "Blocked people aren't told. Anything they send while blocked is dropped, and unblocking doesn't bring it back. Unblocking puts them back in your chats, empty, so you can write to them again.")
            }
        }
    }
}

/// Whether calls go through WireDog's relay servers. On keeps the other person from seeing this phone's internet address.
struct CallRelayRows: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 8) {
            ListGroup {
                ToggleRow(title: "Use WireDog relay for calls", isOn: binding)
            }
            Footnote(text: "Calls go through WireDog's relay servers, so the people on a call never see your internet address. Turn this off to connect directly, which can improve call speed and quality, but the people on the call will be able to see your internet address.")
        }
        .wdAlert(isPresented: $confirming,
                 WDAlertContent(logID: "relay-off", title: "Turn off the relay?",
                                message: "Calls will connect directly. The people on your calls will be able to see your internet address, which can show roughly where you are. Calls may connect faster and sound better.",
                                confirmTitle: "Turn off")) {
            model.useRelayForCalls = false
        }
    }

    /// Turning it off asks first, because it shows the person's address; turning it on is immediate.
    private var binding: Binding<Bool> {
        Binding(get: { model.useRelayForCalls }, set: { on in
            if on { model.useRelayForCalls = true } else { confirming = true }
        })
    }
}

/// The Maximum privacy mode switch, with its warning. It is on both Privacy and Notifications and reads and writes the
/// same setting, so the two always agree.
struct MaximumPrivacyRows: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 8) {
            ListGroup {
                ToggleRow(title: "Maximum privacy mode", isOn: binding)
            }
            Footnote(text: "Apple isn't involved in your notifications. You won't get message alerts, and calls won't ring unless the app is open. Check the app regularly. Messages wait for 45 days.")
            if model.maximumPrivacy {
                Banner(kind: .warning, text: "Message alerts and incoming calls are off.")
                    .padding(.top, 8)
            }
        }
        .wdAlert(isPresented: $confirming,
                 WDAlertContent(logID: "maximum-privacy", title: "Turn on maximum privacy?",
                                message: "You won't get message alerts, and calls won't ring unless the app is open. This applies to all your linked devices.",
                                confirmTitle: "Turn on")) {
            model.maximumPrivacy = true
            Notifications.unregisterFromApplePush()
        }
    }

    /// Turning it on asks first; turning it off is immediate.
    private var binding: Binding<Bool> {
        Binding(get: { model.maximumPrivacy }, set: { enabled in
            if enabled {
                confirming = true
            } else {
                model.maximumPrivacy = false
            }
        })
    }
}

struct NotificationSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmingReset = false
    /// What iOS says about alerts for this app. Starts as "fine" so nothing flashes before it is read.
    @State private var permission: UNAuthorizationStatus = .authorized

    /// "Calls, Mentions, Replies", or only the ones that are on.
    private var mutedSummary: String {
        let on = [(model.ringsWhenMuted, "Calls"), (model.mentionsWhenMuted, "Mentions"), (model.repliesWhenMuted, "Replies")]
            .filter(\.0).map(\.1)
        return on.isEmpty ? "Nothing" : on.joined(separator: ", ")
    }

    var body: some View {
        @Bindable var model = model

        SettingsPage(title: "Notifications", spacing: 8) {
            if !model.maximumPrivacy {
                switch Notifications.offer(for: permission) {
                case .turnOn:
                    // Said "Not now" at signup (or never asked): the app can still ask. iOS lists an app in its own
                    // settings only after the app has asked, so without this there would be no way to turn alerts on.
                    ListGroup {
                        NavRow(icon: .bell, title: "Turn on notifications", accessory: nil) {
                            Task {
                                await Notifications.requestPermission()
                                permission = await Notifications.currentStatus()
                            }
                        }
                    }
                    Footnote(text: "Without notifications you only see new messages when the app is open.")
                case .openSettings:
                    Footnote(text: "Notifications are turned off for this app in iOS Settings. Open them there to get alerts.")
                case .nothing:
                    EmptyView()
                }
                ListGroup {
                    NavRow(icon: .bell, title: "Open notification settings", accessory: .arrowUpRight) {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
                ListGroup {
                    NavRow(title: "Show", value: model.notificationPreview.title) { router.push(.notificationShow) }
                    NavRow(title: "While Muted", value: mutedSummary) { router.push(.notificationMuted) }
                }
                .padding(.top, 8)
                Footnote(text: "Choose what an alert shows, and what still gets through from chats you have muted.")

                ListGroup {
                    ToggleRow(title: "Reaction Notifications", isOn: $model.reactionAlerts)
                }
                .padding(.top, 8)
                Footnote(text: "Get an alert when someone reacts to your message.")
            }
            MaximumPrivacyRows()
                .padding(.top, 8)

            ListGroup {
                Button { confirmingReset = true } label: {
                    HStack {
                        Text("Reset Notification Settings").wdFont(17).foregroundStyle(WD.redText)
                        Spacer(minLength: 0)
                    }
                    .listRow(minHeight: 56)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 8)
        }
        .task { permission = await Notifications.currentStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { permission = await Notifications.currentStatus() } }
        }
        .wdAlert(isPresented: $confirmingReset,
                 WDAlertContent(logID: "reset-notifications", title: "Reset notification settings?",
                                message: "Alerts go back to showing the name and message, the \u{201C}While Muted\u{201D} choices and reaction alerts turn back on, and maximum privacy mode turns off.",
                                confirmTitle: "Reset")) {
            model.resetNotificationSettings()
        }
    }
}

/// Settings, Notifications, Show: how much an alert says.
struct NotificationShowScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(title: "Show", spacing: 8) {
            ListGroup {
                ForEach(NotificationPreview.allCases, id: \.self) { option in
                    Button { model.notificationPreview = option } label: {
                        HStack {
                            Text(option.title).wdFont(17)
                            Spacer(minLength: 0)
                            if model.notificationPreview == option {
                                WDIcon(.check, 18).foregroundStyle(WD.blue)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Footnote(text: model.notificationPreview.explanation)
        }
    }
}

/// Settings, Notifications, While Muted: what still alerts from a muted chat.
struct NotificationMutedScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        SettingsPage(title: "While Muted", spacing: 8) {
            ListGroup { ToggleRow(title: "Calls", icon: .phone, isOn: $model.ringsWhenMuted) }
            Footnote(text: "Still ring when someone calls you in a muted chat.")
            ListGroup { ToggleRow(title: "Mentions", icon: .at, isOn: $model.mentionsWhenMuted) }
                .padding(.top, 8)
            Footnote(text: "Still alert when someone mentions you in a muted chat.")
            ListGroup { ToggleRow(title: "Replies", icon: .reply, isOn: $model.repliesWhenMuted) }
                .padding(.top, 8)
            Footnote(text: "Still alert when someone answers one of your messages in a muted chat.")
        }
    }
}

/// What Help says. Plain facts about what the app does now; nothing here promises what isn't built.
enum HelpContent {
    struct Topic: Identifiable {
        var id: String { question }
        let question: String
        let answer: String
    }

    static let topics: [Topic] = [
        Topic(question: "How do I start a chat?",
              answer: "Tap the new chat button. Enter someone's handle, scan their QR code, or share yours. They get a message request and choose whether to accept. Nothing is delivered to a chat until they accept."),
        Topic(question: "What is my handle?",
              answer: "A name plus a few letters and numbers, like purplecow.kmtp4827. It is how people find you. There is no phone number or email. If you want a different handle, generate a new one in your profile. Your old handle will become unusable without affecting any of your current chats."),
        Topic(question: "What is the Recovery Key?",
              answer: "24 words that get your account back if you lose your device. You are shown them when you create your account, and it is the only way back: WireDog can't recover it for you. Keep it somewhere safe and private, and never share it. Backups are locked with it too. You can see it, or make a new one (the old one then stops working), in Settings under Recovery Key."),
        Topic(question: "I got a new device",
              answer: "If you still have your old device, open Settings, Devices on it and choose Transfer data to new device, then scan the code from the new device. Your account, chats and settings move over and the old device is signed out. If the old device is gone, install the app, choose I already have an account, and enter your Recovery Key. Your account, contacts and settings come back, and your messages come back too if you had backups on."),
        Topic(question: "I lost my device or my Recovery Key",
              answer: "Lost device: install the app on a new one and enter your Recovery Key. The lost device is signed out. Lost key but you still have your device: open Settings, Recovery Key and make a new one, then save it. If you lost both, then the account is lost forever. It cannot be recovered by anyone, including WireDog."),
        Topic(question: "Can I use WireDog on more than one device?",
              answer: "Yes. In Settings, Devices, choose Link a new device to add another device, such as a tablet or computer. You can have up to 5 linked devices, and a 6th signs out the oldest. Each linked device has its own keys. You can sign any of them out from the Devices list."),
        Topic(question: "Can I use more than one account?",
              answer: "Yes, but one at a time on each device. To switch, open Settings, Account and choose Sign Out. That erases this device and leaves your account safe on WireDog's servers. Then create a new account, or choose I already have an account and enter the Recovery Key of the one you want. Turn on backups first if you want your chats back."),
        Topic(question: "How do backups work?",
              answer: "Backups are off until you turn them on in Settings, Backups. They need your Recovery Key, which locks them so only you can read them. A backup is sent about once a day while you use the app, and it is deleted after 90 days without a new one. Photos and files come back only if they are under 45 days old, and messages set to disappear within a day are not included. You can also save a backup file of your own to Files or iCloud Drive. If you only change devices and still have the old one, you don't need backups: use Transfer data to new device."),
        Topic(question: "What is a safety number?",
              answer: "A number that belongs to just you and one other person. If you both see the same one (compare it, or scan each other's code), you know nobody is in the middle. If it changes, they may have a new device or reinstalled the app. Check it with them before you trust it."),
        Topic(question: "Who can see my messages?",
              answer: "Messages are encrypted on your device and can only be opened on the device they are sent to. WireDog's server holds a message until it arrives and can't read it. It is not told who sent it: it only sees which random account the message is for."),
        Topic(question: "What do alerts show?",
              answer: "Your device opens the message itself and builds the alert, so Apple and WireDog never see it. In Settings, under Notifications, choose name and message, name only, or nothing."),
        Topic(question: "What does Maximum privacy mode do?",
              answer: "It turns Apple alerts off completely, so Apple is never involved in delivering anything to your device. The trade-off is that you only see new messages when you open the app. It is in Settings under Privacy and under Notifications, and the two switches always match."),
        Topic(question: "How do muted chats, replies and reactions notify me?",
              answer: "A muted chat is quiet, with two exceptions you can change in Settings, Notifications, While Muted: calls still ring, and a reply to one of your messages still alerts you. Reaction Notifications, on the same screen, controls whether someone reacting to your message alerts you. When an alert is turned off, you still get a quiet New message so nothing goes missing."),
        Topic(question: "What are the App PIN and the duress PIN?",
              answer: "App lock, in Settings under Privacy, asks for Face ID or Touch ID, your device passcode or your Mac's password, or an App PIN, once the app has been away for the time you choose. A duress PIN is a second PIN: typing it anywhere the app asks for your PIN erases everything on this device at once, with no warning and no way back from this device. Your account stays on the server, and your Recovery Key can bring it back on another device. It only protects you if you open the app with the PIN, so choose App PIN as your lock."),
        Topic(question: "How do groups work?",
              answer: "Pick people you already chat with and name the group. They get an invitation and join when they say yes. A group is kept only on its members' devices: WireDog's server has no record of it. Everyone in a group can see the other members' display names (never handles) and can send a message request to you, which you can block or ignore. Admins can remove people and make others admins; by default any member can add people and change the name. A group holds up to 100 people."),
        Topic(question: "How do disappearing messages work?",
              answer: "Open a chat, tap the name, and choose Disappearing messages. A message disappears from both devices a set time after it is read. Anyone in the chat can change it, and a note shows when they do. You can also set the default for new chats in Settings, Privacy."),
        Topic(question: "How do calls work?",
              answer: "Calls are encrypted on your device before they leave it, and only people you have chatted with can ring you. By default a call goes through WireDog's relay servers, so other people on the call never see your internet address. In Settings, Privacy, you can turn off Use WireDog relay for calls to connect directly, which can improve call speed and quality but lets the others on the call see your internet address. Calls ring through your device's normal call screen and don't appear in the Device app's recents."),
        Topic(question: "How do I block or report someone?",
              answer: "Open the chat, tap their name, then Block or Report. Blocking stays on your device: they aren't told, and nothing from them reaches you. A report sends only what you choose to WireDog for review."),
        Topic(question: "Can I export my data?",
              answer: "Yes, in Settings, Account. Your Account Data gives you a readable TXT or JSON file of your account details, without any message content. Export Chats gives you a JSON copy of your chats, with or without photos and files, and it isn't encrypted, so keep it safe. Disappearing messages are not included. WireDog doesn't keep either file."),
        Topic(question: "How do I send a bug report?",
              answer: "In Settings, Help, choose Contact Us to write to WireDog. Under Debug Log you can email the log of what the app has been doing. The log stays on your device and is only sent if you choose to send it. It is erased if the app is wiped."),
        Topic(question: "How long are photos and files kept?",
              answer: "Files you send are kept on WireDog's servers, encrypted, for 45 days so the people you sent them to can download them, then they are removed. After that, a chat still shows the message but the file says No longer available, unless it was already saved on the other person's device."),
        Topic(question: "How do I delete my account?",
              answer: "Settings, Account, then Delete account. It removes your account, handle, backup and the files you sent from the server, and erases every chat on this device. Your Recovery Key stops working and your handle can never be used again. This can't be undone. If you only want to leave this device, use Sign Out instead."),
    ]
}

struct HelpScreen: View {
    @Environment(Router.self) private var router
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsPage(title: "Help", spacing: 8) {
            ListGroup {
                NavRow(title: "FAQ") { router.push(.faq) }
                NavRow(title: "Help Center", accessory: .arrowUpRight) { openURL(AppConfig.helpCenterURL) }
                NavRow(title: "Contact Us") { router.push(.contactUs) }
            }

            SectionTitle(text: "Logging")
            ListGroup {
                NavRow(title: "Debug Logs") { router.push(.debugLog) }
            }
            Footnote(text: "Debug logs can help WireDog identify and fix issues.")

            SectionTitle(text: "About WireDog Private Messenger")
            ListGroup {
                HStack {
                    Text("Version").wdFont(17)
                    Spacer(minLength: 0)
                    Text(AppConfig.versionLabel.replacingOccurrences(of: "Version ", with: "")).wdFont(17).foregroundStyle(WD.text2)
                }
                .listRow()
                if let url = AppConfig.openSourceURL { NavRow(title: "Open source", accessory: .arrowUpRight) { openURL(url) } }
                NavRow(title: "Licenses") { router.push(.licenses) }
                if let url = AppConfig.privacyPolicyURL { NavRow(title: "Privacy policy", accessory: .arrowUpRight) { openURL(url) } }
                if let url = AppConfig.termsURL { NavRow(title: "Terms", accessory: .arrowUpRight) { openURL(url) } }
                // Hidden for App Store review.
                // if let url = AppConfig.writeReviewURL { NavRow(title: "Rate WireDog Messenger", accessory: .arrowUpRight) { openURL(url) } }
            }
            Footnote(text: "Made by WireDog Technologies", centered: true)
        }
    }
}

struct FAQScreen: View {
    /// One answer open at a time: opening another closes the first.
    @State private var open: String?

    var body: some View {
        SettingsPage(title: "FAQ", spacing: 8) {
            ListGroup {
                ForEach(HelpContent.topics) { topic in
                    let isOpen = open == topic.id
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { open = isOpen ? nil : topic.id }
                        } label: {
                            HStack(spacing: 12) {
                                Text(topic.question).wdFont(17, .semibold).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                WDIcon(isOpen ? .minus : .plus, 18).foregroundStyle(WD.text2)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(isOpen ? "Hide the answer" : "Show the answer")
                        FAQReveal(isOpen: isOpen) {
                            Text(topic.answer).wdFont(15).lineSpacing(3).foregroundStyle(WD.textSoft)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WD.card)
                }
            }
        }
    }
}

/// The answer slides open and shut: its height runs between nothing and its full size in 0.2 seconds, easing out,
/// the same motion as the FAQ on wiredogvpn.com.
private struct FAQReveal<Content: View>: View {
    let isOpen: Bool
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        content
            .background(GeometryReader { proxy in
                Color.clear.preference(key: FAQHeightKey.self, value: proxy.size.height)
            })
            .onPreferenceChange(FAQHeightKey.self) { height = $0 }
            .frame(height: isOpen ? height : 0, alignment: .top)
            .clipped()
            .opacity(isOpen ? 1 : 0)
            .accessibilityHidden(!isOpen)
    }
}

private struct FAQHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Why someone is writing. The choice goes in the email's subject, so support can sort it.
enum ContactReason: String, CaseIterable, Identifiable {
    case notWorking = "Something isn't working"
    case question = "A question"
    case feature = "A feature request"
    case feedback = "App feedback"
    case other = "Something else"
    var id: String { rawValue }
}

/// What goes into a support email: the person's words, the device, and optionally the debug log.
enum SupportMail {
    static func body(message: String, topic: String? = nil) -> String {
        let device = UIDevice.current
        return """
        \(message)

        ---
        \(topic.map { "Topic: \($0)\n" } ?? "")\(AppConfig.versionLabel)
        \(device.systemName) \(device.systemVersion), \(device.model)
        """
    }
}

struct ContactUsScreen: View {
    @Environment(Router.self) private var router
    @State private var reason: ContactReason?
    @State private var message = ""
    @State private var includeLog = false
    @State private var shareAccount = false
    @State private var sendingToWireDog = false
    @State private var failure = ""
    @State private var showFailure = false
    @State private var explainLog = false
    @State private var explainShare = false
    @State private var composing = false
    @State private var sharing: [Any] = []
    @State private var showShare = false
    @FocusState private var typing: Bool

    private var ready: Bool { reason != nil && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        SettingsPage(title: "Contact Us", spacing: 8) {
            ListGroup {
                HStack {
                    Text("What is this about?").wdFont(17)
                    Spacer(minLength: 12)
                    Menu {
                        ForEach(ContactReason.allCases) { item in
                            Button(item.rawValue) { reason = item }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(reason?.rawValue ?? "Choose one").wdFont(16).foregroundStyle(WD.text2)
                                .multilineTextAlignment(.trailing)
                            WDIcon(.chevronRight, 14).foregroundStyle(WD.text2).rotationEffect(.degrees(90))
                        }
                    }
                }
                .listRow(minHeight: 56)
                ZStack(alignment: .topLeading) {
                    if message.isEmpty {
                        Text("Describe what happened or what you need").wdFont(17).foregroundStyle(WD.text2)
                            .padding(.horizontal, 5).padding(.vertical, 8)
                    }
                    TextEditor(text: $message)
                        .scrollContentBackground(.hidden)
                        .focused($typing)
                        .frame(minHeight: 150)
                        .accessibilityLabel("Describe what happened or what you need")
                }
                .padding(.horizontal, 11).padding(.vertical, 8)
                InfoToggleRow(title: "Include debug log", isOn: $includeLog, infoLabel: "What is in the debug log?") { explainLog = true }
                InfoToggleRow(title: "Share account details", isOn: $shareAccount, infoLabel: "What does sharing account details do?") { explainShare = true }
                NavRow(title: "Your answer might already be in the FAQ", accessory: nil) { router.push(.faq) }
                    .foregroundStyle(WD.blue)
            }
            Button(sendingToWireDog ? "Sending..." : "Send") { Task { await sendToWireDog() } }
                .buttonStyle(.wdPrimary)
                .disabled(!ready || sendingToWireDog)
                .frame(maxWidth: 420)
                .padding(.horizontal, 16)
                .padding(.top, 4)
            LinkButton(title: "Send by email instead") { send() }
                .disabled(!ready)
                .padding(.top, 4)
            Footnote(text: "Please don't include your Recovery Key or anything private. Email opens a message to WireDog support that you can read and change before it is sent, and it shows your email address.")
        }
        .onTapGesture { typing = false }
        .alert("The debug log", isPresented: $explainLog) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("A short list of what the app did and any errors, with no messages, names or handles. Switch this on to attach it to your message, so we can see what went wrong. You can read it first under Help, Debug Log.")
        }
        .alert("Share account details", isPresented: $explainShare) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Off, your message carries no name, handle or account. On, WireDog support also sees your account's random ID, when it was made and how many devices it has, to help fix the problem. They still can't read your chats. This applies to this conversation. Replies appear in a WireDog Support chat in your chat list.")
        }
        .sheet(isPresented: $composing) {
            MailComposer(to: AppConfig.supportAddress, subject: "WireDog Messenger: \(reason?.rawValue ?? "Help")",
                         body: SupportMail.body(message: message, topic: reason?.rawValue),
                         attachment: includeLog ? try? LogStore.shared.export() : nil) { composing = false }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showShare) { ShareSheet(items: sharing) }
        .alert("Couldn't send", isPresented: $showFailure) { Button("OK", role: .cancel) {} } message: { Text(failure) }
    }

    private func sendToWireDog() async {
        typing = false
        sendingToWireDog = true
        defer { sendingToWireDog = false }
        do {
            try await SupportDesk.shared.send(message.trimmingCharacters(in: .whitespacesAndNewlines), topic: (reason ?? .other).serverValue,
                                              shareAccount: shareAccount, log: includeLog ? LogStore.shared.supportText() : nil)
            // Back to the chat list, where the WireDog Support chat now is.
            router.popToRoot()
            router.tab = .chats
        } catch let error as SupportError {
            failure = error.message; showFailure = true
        } catch {
            failure = SupportError.offline.message; showFailure = true
        }
    }

    private func send() {
        typing = false
        if MailComposer.available {
            composing = true
        } else {
            // No Mail account on this device: hand the text and the log to the share sheet instead.
            var items: [Any] = [SupportMail.body(message: message, topic: reason?.rawValue)]
            if includeLog, let log = try? LogStore.shared.export() { items.append(log) }
            sharing = items
            showShare = true
        }
    }
}

/// A copy of the log, made at the moment someone chooses to send or share it, and handed to the sheet that opens.
private struct LogCopy: Identifiable {
    let id = UUID()
    let url: URL
}

struct DebugLogScreen: View {
    @State private var lines: [String] = []
    @State private var mailing: LogCopy?
    @State private var sharing: LogCopy?
    @State private var confirmClear = false
    @State private var failed = false
    @State private var sendingToWireDog = false
    @State private var sendFailure = ""
    @State private var sendFailed = false
    @Environment(Router.self) private var router

    var body: some View {
        SettingsPage(title: "Debug Log", spacing: 8) {
            ListGroup {
                NavRow(icon: .help, title: sendingToWireDog ? "Sending..." : "Send to WireDog", accessory: .arrowUpRight) { Task { await sendToWireDog() } }
                    .disabled(sendingToWireDog)
                NavRow(icon: .help, title: "Email to support", accessory: .arrowUpRight) { send(byMail: true) }
                NavRow(icon: .help, title: "Share", accessory: .arrowUpRight) { send(byMail: false) }
                NavRow(icon: .help, title: "Clear log", accessory: nil) { confirmClear = true }
            }
            Footnote(text: "The debug log is a short list of what the app did and any errors, kept only on this device. It holds no messages, names or handles. It is never sent anywhere unless you email or share it here, and you can read it below first.")
            SectionHeader(title: "\(lines.count) entries")
            ListGroup {
                ForEach(Array(lines.suffix(200).enumerated().reversed()), id: \.offset) { _, line in
                    Text(line).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 6)
                        .background(WD.card)
                }
            }
        }
        .onAppear { lines = LogStore.shared.lines() }
        .sheet(item: $mailing) { copy in
            MailComposer(to: AppConfig.supportAddress, subject: "WireDog Messenger debug log",
                         body: SupportMail.body(message: "Debug log attached.", topic: "Debug log"), attachment: copy.url) { mailing = nil }
                .ignoresSafeArea()
        }
        .sheet(item: $sharing) { copy in ShareSheet(items: [copy.url]) }
        .alert("Couldn't prepare the log", isPresented: $failed) { Button("OK", role: .cancel) {} }
        .alert("Couldn't send", isPresented: $sendFailed) { Button("OK", role: .cancel) {} } message: { Text(sendFailure) }
        .wdAlert(isPresented: $confirmClear,
                 WDAlertContent(logID: "clear-log", title: "Clear the debug log?",
                                message: "This deletes the log on this device. It can't be undone.",
                                confirmTitle: "Clear")) {
            LogStore.shared.clear()
            lines = []
        }
    }

    /// Straight to WireDog with no account attached. The reply, if any, comes to the WireDog Support chat.
    private func sendToWireDog() async {
        sendingToWireDog = true
        defer { sendingToWireDog = false }
        do {
            try await SupportDesk.shared.send("Debug log attached.", topic: "not_working", shareAccount: false, log: LogStore.shared.supportText())
            // Back to the chat list, where the WireDog Support chat now is.
            router.popToRoot()
            router.tab = .chats
        } catch let error as SupportError {
            sendFailure = error.message; sendFailed = true
        } catch {
            sendFailure = SupportError.offline.message; sendFailed = true
        }
    }

    /// Mail when the phone has an account set up for it, otherwise the share sheet.
    private func send(byMail: Bool) {
        guard let url = try? LogStore.shared.export() else { failed = true; return }
        if byMail && MailComposer.available { mailing = LogCopy(url: url) } else { sharing = LogCopy(url: url) }
    }
}

/// The software this app is built from. Each entry names its license and links to it.
enum LicenseContent {
    struct Entry: Identifiable {
        var id: String { name }
        let name: String
        let what: String
        let license: String
        let source: URL
        let licenseText: URL
    }

    static let entries: [Entry] = [
        Entry(name: "libsignal", what: "The encryption library behind every message.",
              license: "GNU Affero General Public License v3.0",
              source: URL(string: "https://github.com/signalapp/libsignal")!,
              licenseText: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!),
        Entry(name: "WebRTC", what: "Carries voice and video calls. Copyright (c) 2011, The WebRTC project authors.",
              license: "BSD 3-Clause License",
              source: URL(string: "https://webrtc.googlesource.com/src")!,
              licenseText: URL(string: "https://webrtc.googlesource.com/src/+/refs/heads/main/LICENSE")!),
        Entry(name: "webrtc-xcframework", what: "The packaged build of WebRTC. Copyright (c) 2021 WebRTC SDKs.",
              license: "MIT License",
              source: URL(string: "https://github.com/livekit/webrtc-xcframework")!,
              licenseText: URL(string: "https://github.com/livekit/webrtc-xcframework/blob/main/LICENSE")!),
        Entry(name: "BIP-39 word list", what: "The 2,048 words a Recovery Key is made from.",
              license: "BSD 2-Clause License",
              source: URL(string: "https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt")!,
              licenseText: URL(string: "https://opensource.org/license/bsd-2-clause")!),
        Entry(name: "Iosevka Term", what: "The typeface used for handles and codes. Copyright (c) 2015-2025, Renzhi Li (aka. Belleve Invis).",
              license: "SIL Open Font License 1.1",
              source: URL(string: "https://github.com/be5invis/Iosevka")!,
              licenseText: URL(string: "https://openfontlicense.org")!),
    ]
}

struct LicensesScreen: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsPage(title: "Licenses", spacing: 12) {
            ForEach(LicenseContent.entries) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.name).wdFont(17, .semibold)
                    Text(entry.what).wdFont(14).foregroundStyle(WD.textSoft)
                    Text(entry.license).wdFont(14, .semibold)
                    HStack(spacing: 16) {
                        LinkButton(title: "Source", size: 15, minHeight: 36) { openURL(entry.source) }
                        LinkButton(title: "License text", size: 15, minHeight: 36) { openURL(entry.licenseText) }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
            }
            Footnote(text: "WireDog Private Messenger's own source code is published under the GNU Affero General Public License v3.0.")
        }
    }
}
