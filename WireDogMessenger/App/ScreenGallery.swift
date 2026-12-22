#if DEMO_DATA
import SwiftUI

/// Launch argument `-screen 11` opens one design screen directly,
/// for screenshots and comparison with the designs.
enum LaunchOptions {
    static var screen: String? { UserDefaults.standard.string(forKey: "screen") }
}

struct GalleryEntry: Identifiable {
    /// Design number, with a suffix for a state ("07-empty").
    let id: String
    let title: String
    var setup: @MainActor (AppModel, Router) -> Void = { _, _ in }
    let view: @MainActor (AppModel) -> AnyView
}

/// Every design screen and its states, driven by sample data.
struct ScreenGallery: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?

    var body: some View {
        NavigationStack {
            List(GalleryCatalog.entries) { entry in
                Button {
                    selected = entry.id
                } label: {
                    HStack {
                        Text(entry.id).font(.system(.footnote, design: .monospaced)).frame(width: 110, alignment: .leading)
                        Text(entry.title)
                    }
                }
                .foregroundStyle(.white)
            }
            .navigationTitle("Screen gallery")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .fullScreenCover(item: Binding(get: { selected.map(Selection.init) },
                                       set: { selected = $0?.id })) { selection in
            GalleryScreen(id: selection.id)
                // The close button sits over the status bar so it covers no part of the screen.
                .overlay(alignment: .topLeading) {
                    Button { selected = nil } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 22))
                    }
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.leading, 16)
                    .padding(.top, 14)
                    .ignoresSafeArea()
                    .accessibilityLabel("Close preview")
                }
        }
    }

    private struct Selection: Identifiable {
        let id: String
    }
}

/// One entry with its own throwaway model, so previews never change real settings.
struct GalleryScreen: View {
    let id: String

    var body: some View {
        if let entry = GalleryCatalog.entries.first(where: { $0.id == id }) {
            GalleryHost(entry: entry)
        } else {
            Text("No screen \(id)").foregroundStyle(.white)
        }
    }
}

private struct GalleryHost: View {
    let entry: GalleryEntry
    @State private var model: AppModel
    @State private var router: Router

    init(entry: GalleryEntry) {
        self.entry = entry
        let suite = "gallery"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let model = AppModel(backend: DemoBackend(),
                             recovery: LocalRecovery(key: RecoveryKey(entropy: Data(repeating: 7, count: 32))),
                             defaults: defaults)
        model.profile = Profile(displayName: "PurpleCow", handle: "purplecow.kmtp4827")
        model.lastBackup = "Today, 3:12 AM"
        model.backupsOn = true
        let router = Router()
        // A path entry makes back buttons show on pushed screens.
        router.path = [.requests]
        entry.setup(model, router)
        _model = State(initialValue: model)
        _router = State(initialValue: router)
    }

    var body: some View {
        entry.view(model)
            .environment(model)
            .environment(router)
            .environment(VoicePlayer())
    }
}

/// Wraps a tab screen with the tab bar.
private struct TabPreview<Content: View>: View {
    let tab: MainTab
    var badges: [MainTab: Int] = [:]
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxHeight: .infinity, alignment: .top)
            BottomTabBar(selection: .constant(tab), badges: badges)
        }
        .wdScreen()
    }
}

@MainActor
enum GalleryCatalog {
    private static func entry<V: View>(_ id: String, _ title: String,
                                       setup: @escaping @MainActor (AppModel, Router) -> Void = { _, _ in },
                                       @ViewBuilder view: @escaping @MainActor (AppModel) -> V) -> GalleryEntry {
        GalleryEntry(id: id, title: title, setup: setup, view: { AnyView(view($0)) })
    }

    private static func chatList(_ model: AppModel) -> some View {
        TabPreview(tab: .chats) { ChatListScreen {} }
    }

    private static func chatID(_ model: AppModel, _ title: String) -> Chat.ID {
        model.chats.first { $0.title == title }?.id ?? Chat.ID()
    }

    private static func call(_ phase: CallSession.Phase, video: Bool) -> @MainActor (AppModel, Router) -> Void {
        { model, _ in
            model.callManager.preview(CallSession(name: "QuietRiver", tone: .ocean, isVideo: video, phase: phase,
                                     connectedAt: Date().addingTimeInterval(-252)))
        }
    }

    static var entries: [GalleryEntry] {
        [tools, store, onboarding, chats, conversation, groups, calls, settings, linking, restore].flatMap { $0 }
    }

    /// App Store screenshots (see StoreData).
    private static var store: [GalleryEntry] {
        [
            entry("store-chats", "Store: chat list", setup: { model, _ in StoreData.load(into: model) }) { model in
                TabPreview(tab: .chats, badges: [.chats: model.unreadChatsCount]) { ChatListScreen {} }
            },
            entry("store-chat", "Store: conversation", setup: { model, _ in StoreData.load(into: model) }) { _ in
                ConversationScreen(chatID: StoreData.noraChatID)
            },
        ]
    }

    private static var tools: [GalleryEntry] {
        [
            entry("server", "Server check") { _ in ServerCheckScreen() },
        ]
    }

    private static var onboarding: [GalleryEntry] {
        [
            entry("01", "Welcome") { _ in WelcomeScreen(onStart: {}, onExisting: {}) },
            entry("01b", "I already have an account") { _ in ExistingAccountScreen(onBack: {}, onReplace: {}, onKeepBoth: {}, onRecoveryKey: {}) },
            entry("02", "Your name") { _ in NameScreen {} },
            entry("02-editing", "Your name, typing") { _ in NameScreen(editing: true) {} },
            entry("03", "Your handle") { _ in HandleScreen {} },
            entry("04", "Recovery Key") { _ in RecoveryKeySetupScreen {} },
            entry("04-saved", "Recovery Key, copied and checked") { _ in
                RecoveryKeySetupScreen(words: RecoveryKey(entropy: Data(repeating: 7, count: 32)).words(), copied: true, saved: true) {}
            },
            entry("05", "Notifications") { _ in NotificationsSetupScreen {} },
            entry("06", "App lock") { _ in AppLockSetupScreen {} },
        ]
    }

    private static var chats: [GalleryEntry] {
        [
            entry("07", "Chat list") { chatList($0) },
            entry("07-empty", "Chat list, empty",
                  setup: { model, _ in model.chats = []; model.requests = [] }) { chatList($0) },
            entry("07-loading", "Chat list, loading",
                  setup: { model, _ in model.chatListState = .loading }) { chatList($0) },
            entry("07-error", "Chat list, error",
                  setup: { model, _ in model.chatListState = .failed }) { chatList($0) },
            entry("08", "New chat sheet") { model in
                chatList(model).overlay {
                    ZStack(alignment: .bottom) {
                        Color.black.opacity(0.6)
                        NewChatSheet(onClose: {}, onEnterHandle: {}, onNewGroup: {}, onScan: {}, onShareLink: {})
                    }
                    .ignoresSafeArea()
                }
            },
            entry("09", "Enter a handle, new account") { _ in
                EnterHandleScreen(input: "quietriver.hbxd2051",
                                  lookup: .found(HandleLookup(name: "QuietRiver", tone: .ocean, age: .new)))
            },
            entry("09-old", "Enter a handle, over a year") { _ in
                EnterHandleScreen(input: "quietriver.hbxd2051",
                                  lookup: .found(HandleLookup(name: "QuietRiver", tone: .ocean, age: .overAYear)))
            },
            entry("09-checking", "Enter a handle, checking") { _ in
                EnterHandleScreen(input: "quietriver.hbxd2051", lookup: .checking)
            },
            entry("09-notfound", "Enter a handle, not found") { _ in
                EnterHandleScreen(input: "quietriver.hbxd2051", lookup: .notFound)
            },
            entry("09-invalid", "Enter a handle, invalid") { _ in EnterHandleScreen(input: "not.ahandle") },
            entry("10a", "Message requests") { _ in RequestListScreen() },
            entry("10a-empty", "Message requests, empty",
                  setup: { model, _ in model.requests = [] }) { _ in RequestListScreen() },
            entry("10b", "Single request") { _ in RequestScreen(request: SampleData.requests[0]) },
            entry("16", "Group invite request") { _ in RequestScreen(request: SampleData.requests[1]) },
        ]
    }

    private static var conversation: [GalleryEntry] {
        [
            entry("11", "Conversation") { ConversationScreen(chatID: chatID($0, "QuietRiver")) },
            entry("11-typing", "Conversation, composing") {
                ConversationScreen(chatID: chatID($0, "QuietRiver"), draft: "Sounds good, bring the photos")
            },
            entry("11-recording", "Conversation, recording") {
                ConversationScreen(chatID: chatID($0, "QuietRiver"), mode: .recording)
            },
            entry("11-attach", "Conversation, attach sheet") {
                ConversationScreen(chatID: chatID($0, "QuietRiver"), attachOpen: true)
            },
            entry("11-safety", "Conversation, safety number changed", setup: { model, _ in
                let id = chatID(model, "QuietRiver")
                model.updateContact(in: id) { $0.safetyNumberChanged = true }
                model.update(id) {
                    $0.messages.append(Message(body: .safetyNumberChanged))
                    $0.disappearing = .day
                }
            }) { ConversationScreen(chatID: chatID($0, "QuietRiver")) },
            entry("11-keyline", "Conversation, automatic check unfinished", setup: { model, _ in
                model.keyCheckLines.insert(chatID(model, "QuietRiver"))
            }) { ConversationScreen(chatID: chatID($0, "QuietRiver")) },
            entry("p-linked", "Welcome back on a linked device") { _ in
                PreviousAccountScreen(account: .found(PreviousAccount(name: "QuietRiver", handle: "quietriver.k4p9wm2x")),
                                      role: .linked, onContinue: {}, onStartOver: {})
            },
            entry("p-main", "Welcome back on the main device") { _ in
                PreviousAccountScreen(account: .found(PreviousAccount(name: "QuietRiver", handle: "quietriver.k4p9wm2x")),
                                      onContinue: {}, onStartOver: {})
            },
            entry("p-continue", "Continue here, the question") { _ in
                AlertPanel(content: WDAlertContent(logID: "gallery", title: "Continue here?",
                                                   message: "This makes this device your main one. Your main device is signed out and its messages are erased.",
                                                   confirmTitle: "Continue here"), onCancel: {}, onConfirm: {})
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(WD.bg)
            },
            entry("p-clear", "Start over on this device, the question") { _ in
                AlertPanel(content: WDAlertContent(logID: "gallery", title: "Start over?", message: "This only clears this device. Your account stays.",
                                                   confirmTitle: "Start over"), onCancel: {}, onConfirm: {})
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(WD.bg)
            },
            entry("p-restored", "Welcome back after a restore") { _ in
                var tablet = LinkedDevice(name: "Living room iPad", kind: .ipad); tablet.number = 2
                var mac = LinkedDevice(name: "Work Mac", kind: .mac); mac.number = 3
                return WelcomeBackScreen(name: "QuietRiver", restoredMessages: true, onOpen: {}, sampleDevices: [tablet, mac])
            },
            entry("p-replaced", "Recovery Key, words replaced") { _ in RecoveryKeyScreen(unlocked: true, promptsOnAppear: false, replaced: true) },
            entry("p-newkey", "Create a new key, devices linked") { _ in
                AlertPanel(content: WDAlertContent(logID: "gallery", title: "Create a new Recovery Key?",
                                                   message: "Your old Recovery Key stops working. These devices stay signed in and get the new one: Living room iPad, Work Mac. If one isn't yours, remove it first.",
                                                   confirmTitle: "Create new key", otherTitle: "Review devices"), onCancel: {}, onConfirm: {})
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(WD.bg)
            },
            entry("p-signedout", "Welcome back on a replaced or removed main device") { _ in
                PreviousAccountScreen(account: .found(PreviousAccount(name: "QuietRiver", handle: "quietriver.k4p9wm2x")),
                                      role: .signedOut, onContinue: {}, onStartOver: {})
            },
            entry("p-continue-refused", "Continue, words replaced") { _ in
                ContinueAsFlow(onBack: {}, onFinish: {}, sampleFailure: AccountError.wordsReplaced.localizedDescription)
            },
            entry("p-remove", "Remove the main device, the question") { _ in
                AlertPanel(content: WDAlertContent(logID: "gallery", title: "Remove QuietRiver's iPhone?",
                                                   message: "This signs your main device out and erases its messages. Use it if it is lost or stolen.",
                                                   confirmTitle: "Remove"), onCancel: {}, onConfirm: {})
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(WD.bg)
            },
            entry("p-unusable", "Welcome back, the saved words no longer work") { _ in
                PreviousAccountScreen(account: .unusable(nil), onContinue: {}, onStartOver: {})
            },
            entry("p-unusable-linked", "Welcome back, words no longer work, linked device") { _ in
                PreviousAccountScreen(account: .unusable(nil), role: .linked, onContinue: {}, onStartOver: {})
            },
            entry("p-devices", "Devices, with the main device", setup: { model, _ in
                var main = LinkedDevice(name: "QuietRiver's iPhone", kind: .iphone); main.number = 1; main.activeMonth = "2026-12"
                var me = LinkedDevice(name: "Living room iPad", kind: .ipad); me.number = 2; me.thisDevice = true
                model.devices = [main, me]
            }) { _ in DevicesScreen() },
            entry("11-refused", "Conversation, a message was refused", setup: { model, _ in
                let id = chatID(model, "QuietRiver")
                model.update(id) {
                    $0.typing = false
                    $0.messages.append(Message.notice("A message from QuietRiver couldn't be opened. They've been asked to send it again."))
                }
            }) { ConversationScreen(chatID: chatID($0, "QuietRiver")) },
            entry("12b-keycheck", "Safety number, from the unfinished check") {
                SafetyNumberScreen(chatID: chatID($0, "QuietRiver"),
                                   sampleDigits: ["37204", "81935", "60418", "22759", "94106", "53872",
                                                  "10647", "78321", "45093", "86214", "39580", "61727"],
                                   fromKeyCheck: true)
            },
            entry("12", "Chat info") { ChatInfoScreen(chatID: chatID($0, "QuietRiver")) },
            entry("12b", "Safety number") {
                SafetyNumberScreen(chatID: chatID($0, "QuietRiver"),
                                   sampleDigits: ["37204", "81935", "60418", "22759", "94106", "53872",
                                                  "10647", "78321", "45093", "86214", "39580", "61727"])
            },
        ]
    }

    private static var groups: [GalleryEntry] {
        [
            entry("13", "New group") { _ in
                NewGroupScreen(name: "Book Club",
                               selected: [SampleData.quietRiver, SampleData.braveEagle, SampleData.mapleFox])
            },
            entry("14", "Group conversation") { ConversationScreen(chatID: chatID($0, "Book Club")) },
            entry("14-menu", "Group, long-press") { model in
                let id = chatID(model, "Book Club")
                return ConversationScreen(chatID: id, menuMessageID: model.chat(id)?.messages.last?.id)
            },
            entry("15", "Group info") { GroupInfoScreen(chatID: chatID($0, "Book Club")) },
            entry("14-safety", "Group, a member's safety number did not match", setup: { model, _ in
                let id = chatID(model, "Book Club")
                var warning = Message(body: .safetyNumberChanged)
                warning.senderID = "sample:member"
                warning.sender = Message.Sender(name: "MapleFox", tone: .amber)
                model.update(id) { $0.messages.append(warning) }
            }) { ConversationScreen(chatID: chatID($0, "Book Club")) },
        ]
    }

    private static var calls: [GalleryEntry] {
        [
            entry("17b", "Incoming call", setup: call(.incoming, video: false)) { _ in CallScreen() },
            entry("18", "Audio call", setup: call(.connected, video: false)) { _ in CallScreen() },
            entry("19", "Video call", setup: call(.connected, video: true)) { _ in CallScreen() },
            entry("20", "Calls tab") { _ in TabPreview(tab: .calls) { CallsScreen() } },
            entry("20-missed", "Calls, missed only") { _ in
                TabPreview(tab: .calls) { CallsScreen(missedOnly: true) }
            },
            entry("20-loading", "Calls, loading") { _ in
                TabPreview(tab: .calls) { CallsScreen(isLoading: true) }
            },
            entry("20-empty", "Calls, empty", setup: { model, _ in model.calls = [] }) { _ in
                TabPreview(tab: .calls) { CallsScreen() }
            },
        ]
    }

    private static var settings: [GalleryEntry] {
        [
            entry("21", "Settings") { _ in TabPreview(tab: .settings) { SettingsHomeScreen() } },
            entry("22", "Profile") { _ in ProfileScreen() },
            entry("22-confirm", "Profile, new handle") { _ in ProfileScreen(confirmNewHandle: true) },
            entry("23", "Privacy", setup: { model, _ in model.appLock = true }) { _ in PrivacyScreen() },
            entry("24", "Devices") { _ in DevicesScreen() },
            entry("24-full", "Devices, five linked",
                  setup: { model, _ in model.devices = SampleData.devices }) { _ in DevicesScreen() },
            entry("25-locked", "Recovery Key, locked") { _ in RecoveryKeyScreen(promptsOnAppear: false) },
            entry("25", "Recovery Key") { _ in RecoveryKeyScreen(unlocked: true) },
            entry("25-confirm", "Recovery Key, new key") { _ in
                RecoveryKeyScreen(unlocked: true, confirmNewKey: true)
            },
            entry("appearance", "Appearance") { _ in AppearanceScreen() },
            entry("app-icon", "App icon") { _ in AppIconScreen() },
            entry("26", "Backups") { _ in BackupsScreen() },
            entry("26-off", "Backups off", setup: { model, _ in model.backupsOn = false }) { _ in BackupsScreen() },
            entry("report", "Report") { model in ReportSheet(target: .chat(chatID(model, "QuietRiver"))) {} },
            entry("timer", "Disappearing messages") { DisappearingMessagesScreen(target: .chat(chatID($0, "QuietRiver"))) },
            entry("notifications", "Notification settings") { _ in NotificationSettingsScreen() },
            entry("notifications-max", "Maximum privacy mode",
                  setup: { model, _ in model.maximumPrivacy = true }) { _ in NotificationSettingsScreen() },
            entry("28", "More from WireDog") { _ in MoreFromWireDogScreen() },
        ]
    }

    private static var linking: [GalleryEntry] {
        [
            entry("30", "Link this device") { _ in LinkThisDeviceScreen(deviceName: "Alex's iPad") {} },
            entry("31a", "Approve: scan") { _ in
                ScannerScreen(title: "Link a new device",
                              message: "Point your camera at the code on your iPad or Mac.",
                              sample: true, onClose: {}, onScanned: { _ in })
            },
            entry("31b", "Approve: confirm") { _ in
                LinkConfirmScreen(deviceName: "Alex's iPad", onApprove: {}, onCancel: {})
            },
            entry("31c", "Approve: transfer") { _ in
                TransferProgressScreen(icon: .tablet, percent: 62,
                                       message: "Keep the app open on both devices until this finishes.",
                                       onCancel: {})
            },
            entry("32", "Alert: new device",
                  setup: { model, _ in model.deviceAlert = .newDeviceLinked(kind: "iPad") }) { chatList($0) },
            entry("32-oldest", "Alert: oldest signed out",
                  setup: { model, _ in model.deviceAlert = .oldestSignedOut(name: "Alex's old Mac") }) { chatList($0) },
            entry("33", "Signed out") { _ in SignedOutScreen(onLinkAgain: {}, onRecoveryKey: {}) },
        ]
    }

    private static var restore: [GalleryEntry] {
        let words = SampleData.recoveryWords
        var wrong = words
        wrong[8] = "velvit"
        return [
            entry("34a-empty", "Restore, empty") { _ in RestoreEntryScreen(onBack: {}, onRestore: { _ in }) },
            entry("34a-typing", "Restore, typing") { _ in
                RestoreEntryScreen(initialText: words.prefix(9).joined(separator: " ") + " ma",
                                   onBack: {}, onRestore: { _ in })
            },
            entry("34a", "Restore, mistake") { _ in
                RestoreEntryScreen(initialText: wrong.joined(separator: " "), onBack: {}, onRestore: { _ in })
            },
            entry("34a-complete", "Restore, complete") { _ in
                RestoreEntryScreen(initialText: words.joined(separator: " "), onBack: {}, onRestore: { _ in })
            },
            entry("34b", "Restoring") { _ in RestoringScreen(percent: 55) },
            entry("34c", "Welcome back") { _ in WelcomeBackScreen(name: "PurpleCow", onOpen: {}) },
            entry("35a", "Move: show code") { _ in MoveShowCodeScreen(code: "wiredog-move:sample", onBack: {}, onScanned: {}) },
            entry("35b", "Move: old device scans") { _ in
                ScannerScreen(title: "Move to a new device", message: "Scan the code on your new device.",
                              sample: true, onClose: {}, onScanned: { _ in })
            },
            entry("35c", "Move: progress") { _ in
                TransferProgressScreen(
                    icon: .iphone, percent: 38,
                    message: "Keep both devices nearby. When this finishes, the app on this device signs out.",
                    onCancel: {})
            },
        ]
    }
}
#endif
