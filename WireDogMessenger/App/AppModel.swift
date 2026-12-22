import CryptoKit
import Observation
import SwiftUI

/// One other person on a call.
struct CallParticipant: Identifiable, Equatable {
    enum State: Equatable { case ringing, connecting, connected }

    var id: String
    var name: String
    var tone: AvatarTone
    var state: State
    var cameraOff = false
    var muted = false
}

struct CallSession: Identifiable, Equatable {
    enum Phase: Equatable { case incoming, calling, connecting, connected, ended }
    /// A request to switch an audio call to video: from the other person, or from this one.
    enum VideoRequest: Equatable { case fromThem, toThem }

    var id = UUID()
    var name: String
    var tone: AvatarTone
    var isVideo: Bool
    var phase: Phase
    var isGroup = false
    /// The other people on the call, and whether each is ringing, connecting or connected.
    var participants: [CallParticipant] = []
    /// A connection dropped and is looking for a new route.
    var reconnecting = false
    var videoRequest: VideoRequest? = nil
    /// The other person said no to switching to video.
    var videoDeclined = false
    /// For a group call that is ringing: who called.
    var invitedBy: String? = nil
    var muted = false
    var speaker = false
    var cameraOff = false
    var connectedAt: Date? = nil
    /// Where the sound is going.
    enum AudioRoute: Equatable { case ear, speaker, external }
    var route: AudioRoute = .ear
    /// Earbuds, Bluetooth, a car or a wired headset is connected: the speaker button then shows where the sound goes and
    /// opens the system's list of places to send it.
    var externalAudio = false
    /// The name of the connected device when the sound is going to it ("AirPods").
    var routeName: String? = nil
}

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case onboarding, main, signedOut }

    private enum Key {
        static let onboarded = "onboarded"
        static let profile = "profile"
        static let readReceipts = "readReceipts"
        static let typing = "typingIndicators"
        static let timer = "defaultTimer"
        static let appLock = "appLock"
        static let hideSwitcher = "hideInSwitcher"
        static let backups = "backupsOn"
        static let linkPreviews = "linkPreviewsOn"
        static let voipUploaded = "voipTokenUploaded.2"
        static let callsRelay = "callsUseRelay"
        static let remoteConfig = "remoteAppConfig"
        static let acceptedPrivacy = "acceptedPrivacyVersion"
        static let acceptedTerms = "acceptedTermsVersion"
        static let lastBackup = "lastBackupAt"
        static let maximumPrivacy = "maximumPrivacy"
        static let mutedCalls = "whileMuted.calls"
        static let mutedMentions = "whileMuted.mentions"
        static let mutedReplies = "whileMuted.replies"
        static let reactionAlerts = "reactionAlerts"
        // Renamed once (2026-12-20) so every install sends its alert and ring tokens again after the update: some had been left
        // on the account by a device that was replaced.
        static let pushUploaded = "pushTokenUploaded.2"
        static let refusedSince = "signInRefusedSince"
        static let restorePending = "restorePending"
        static let recordSaved = "recoveryRecordSavedAt"
        static let announceKey = "deliveryKeyToAnnounce"
        static let lastKeyChange = "lastDeliveryKeyChange"
    }

    let backend: MessengerBackend
    @ObservationIgnored private let accounts: AccountService
    @ObservationIgnored private let messenger: Messenger
    @ObservationIgnored private let recovery: RecoveryService
    @ObservationIgnored let backups: BackupService
    @ObservationIgnored let avatars: AvatarStoring
    @ObservationIgnored let transfer: DeviceTransfer
    /// Problems the public key list showed. Shown until the person has seen them.
    var transparencyAlerts: [TransparencyAlert] = []
    /// Chats that should say the automatic check did not finish.
    var keyCheckLines: Set<Chat.ID> = []
    @ObservationIgnored private var lastKeyRecheck = Date.distantPast
    @ObservationIgnored private var toldVerified: Set<String> = []
    @ObservationIgnored private var lastTransparencyCheck = Date.distantPast
    /// While the account is being moved to another phone, this phone neither collects nor sends: the other phone is
    /// about to carry on from exactly this point, and two phones using one set of sessions would break them.
    var transferInProgress = false {
        didSet { sharedDefaults?.set(transferInProgress, forKey: AppGroup.transferKey) }
    }
    /// On-phone counts that decide when the app may ask for a rating. Never sent anywhere.
    @ObservationIgnored var reviewGate: ReviewGate
    /// The app is covered by the lock screen, so nothing should pop up.
    var appIsLocked = false
    /// Set when it is a good moment for the system's rating prompt; the chat list shows it and clears this.
    var reviewRequestPending = false
    /// Goes up whenever a profile photo changes, so every picture of a person redraws.
    var photoVersion = 0
    @ObservationIgnored private var imageCache: [String: UIImage] = [:]
    static let ownPhotoKey = "me"
    /// Where a group's picture is kept: with the people's photos, under a name no account can have.
    static func groupPhotoKey(_ groupID: String) -> String { "group:\(groupID)" }
    @ObservationIgnored private let reporter: ReportService
    /// What the stored recovery record last held, to upload only when something changed.
    @ObservationIgnored private var lastRecord: AccountRecord.Content?
    @ObservationIgnored private var recordTask: Task<Void, Never>?
    /// Set when the "I have a Recovery Key" choice should open the restore screen first.
    @ObservationIgnored var opensRestore = false
    /// First launch on a phone that already holds an account's Recovery Key (the app was deleted and installed again):
    /// who that was, so the person can carry on as them or start over. `.none` on a first install.
    var previousAccount: PreviousAccountLookup = .none
    /// What this device was, when setup finds an account from before.
    var previousRole: PreviousRole = .main
    @ObservationIgnored private var lastWordsRetry = Date.distantPast
    /// Whether this phone holds a Recovery Key from before, so onboarding knows to look before it shows anything.
    var recoveryKeyOnPhone: Bool { recovery.hasKey }
    @ObservationIgnored var opensLink = false
    @ObservationIgnored private let archive: Archive
    /// People we sent a request to, until they say yes. Keyed by account ID.
    private var pending: [String: ArchivedPerson] = [:] { didSet { persist() } }
    /// People we have chatted with, even after the chat is deleted. Keyed by account ID.
    @ObservationIgnored private var contacts: [String: ArchivedPerson] = [:]
    @ObservationIgnored private var loading = true
    @ObservationIgnored private var inboxFailing = false
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private var lastTypingSent: [Chat.ID: Date] = [:]
    @ObservationIgnored private var typingExpiry: [String: Date] = [:]
    /// In groups: who is typing, by group, with when each notice runs out.
    @ObservationIgnored var typingMembers: [String: [String: Date]] = [:]
    /// The chat on screen, if any. The inbox is checked more often while one is open.
    @ObservationIgnored var openChatID: Chat.ID?
    /// Whether the app is on screen. A chat left open when the app goes to the background is not being read.
    @ObservationIgnored var appIsActive = true { didSet { if appIsActive && !oldValue { retrySignInNow() } } }
    /// The chat someone is looking at right now: open, with the app in front and unlocked.
    var chatInView: Chat.ID? { appIsActive && !appIsLocked ? openChatID : nil }
    /// The id the alerts use for the chat on screen: the group, or the person's account.
    var conversationInView: String? {
        guard let id = chatInView, let chat = chats.first(where: { $0.id == id }) else { return nil }
        return chat.groupID ?? chat.contact?.accountID
    }
    @ObservationIgnored private let defaults: UserDefaults

    // MARK: Sign-in trouble

    /// Since when the server has been refusing this device's sign-in without saying it was signed out. Nil when it works.
    var signInRefusedSince: Date?
    var signInRefused: Bool { signInRefusedSince != nil }
    /// Refused for a day with no success between: the person is offered ways out.
    var signInStuck = false
    /// The way out the person chose, shown over the app.
    var signInFix: SignInFix?
    @ObservationIgnored private var signInRetryDelay: TimeInterval = 0
    @ObservationIgnored private var nextSignInTry = Date.distantPast
    /// A restore or a link is replacing this device's sign-in, so nothing is collected meanwhile.
    @ObservationIgnored private var replacingSignIn = false
    /// Goes up with every restore, so a check that started before one can't speak for what happened after it.
    @ObservationIgnored private var restoreAttempts = 0
    /// Text messages waiting for sign-in to work again. See `ArchiveData.waiting`.
    @ObservationIgnored private var waiting: [String: [String]] = [:] { didSet { if waiting != oldValue { persist() } } }
    @ObservationIgnored private var sendingWaiting = false

    var phase: Phase
    var profile: Profile {
        didSet {
            saveProfile(); recordChanged()
            if !applyingPreferences { nameChanged(from: oldValue.displayName) }
            if oldValue.displayName != profile.displayName { notePreference("name", profile.displayName) }
        }
    }

    var chats: [Chat] = [] { didSet { persist() } }
    var requests: [MessageRequest] = [] { didSet { persist() } }
    var calls: [CallRecord] = []
    var devices: [LinkedDevice] = []
    /// People blocked on this phone. Anything they send is dropped without a trace.
    var blockedPeople: [BlockedPerson] = [] {
        didSet {
            persist()
            let before = Dictionary(uniqueKeysWithValues: oldValue.map { ($0.id, $0) })
            let now = Dictionary(uniqueKeysWithValues: blockedPeople.map { ($0.id, $0) })
            for (id, person) in now where before[id] == nil { notePreference("block:\(id)", "1:\(person.name)") }
            for id in before.keys where now[id] == nil { notePreference("block:\(id)", "0") }
        }
    }
    /// Where files go to and come from. Nil when the build has no storage (previews, tests that don't need it).
    @ObservationIgnored var attachmentService: AttachmentService?
    /// The account's devices: the list, removing one, joining as a new one.
    @ObservationIgnored var deviceRegistry: DeviceRegistry = NoDeviceRegistry()
    @ObservationIgnored var lastDeviceRefresh = Date.distantPast
    /// The app PIN and the duress PIN. Tests give it a memory store.
    @ObservationIgnored var pin = AppPIN()
    /// For tests only: the wait after wrong PINs is counted on the model's clock, which they move. Otherwise it is counted in
    /// the phone's running time.
    @ObservationIgnored var pinUsesModelClock = false
    /// Face ID, Touch ID or the phone's passcode. Tests replace it, since a simulator would wait for a person.
    /// When a check last passed, for the short "recently verified" window.
    @ObservationIgnored var lastAuthorized: Date?
    @ObservationIgnored var deviceAuthenticator: (String) async -> Bool = { await DeviceAuth.authenticate(reason: $0) }
    /// What seals the files on this device. Its key is destroyed by the duress wipe, so nothing left on disk can be read.
    @ObservationIgnored var vault: LocalVault = .shared
    /// The PIN being asked for right now, if any. Shown over everything by `pinPresenter`.
    var pinChallenge: PINChallenge?
    @ObservationIgnored var pinWaiting: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var pinPresenter: (@MainActor (AppModel) -> Void)?
    @ObservationIgnored var pinDismisser: (@MainActor () -> Void)?
    /// Everything was erased with the duress PIN (set so tests and the screen can tell).
    var wiped = false
    /// True while a change that came from the person's other device is being applied, so it is not sent back.
    @ObservationIgnored var applyingPreferences = false
    /// Files to take out of storage once a message has vanished for everyone. Kept so they survive a restart.
    var fileDeletes: [PendingFileDelete] = [] { didSet { persist() } }
    @ObservationIgnored var lastFileDeleteRun = Date.distantPast
    /// The photo or video to show full screen, by its attachment id. Nil when none is open.
    var viewing: String?
    /// After a restore: whether the messages came back (true), the backup couldn't be read (false), or there was none (nil).
    var restoredMessages: Bool?
    /// A backup file the person chose on the restore screen, used instead of the stored one.
    @ObservationIgnored var restoreBackupFile: URL?
    /// A message found by search, to scroll to and mark when its chat opens.
    var jumpTo: Message.ID?
    /// Set when a file couldn't be sent, so the screen can say so.
    var attachmentProblem: String? { didSet { if attachmentProblem != nil { reviewGate.noteProblem(now()) } } }
    /// Groups, by group ID. A group is kept only on its members' phones: the server has no record of it.
    var groups: [String: GroupRecord] = [:] { didSet { persist() } }
    /// People we have invited to a group who have not said yes yet, by group ID.
    @ObservationIgnored var invitesSent: [String: Set<String>] = [:]
    /// People whose acceptance is being taken in right now, so the group's note says they accepted rather than that they were added.
    @ObservationIgnored private var acceptedInvites: Set<String> = []
    /// When we last asked each group's members to fill in what we missed, so we don't ask over and over.
    @ObservationIgnored var syncAsked: [String: Date] = [:]
    /// When this phone asked someone it doesn't know for a group (kept to a few an hour, so a stranger can't make it write to
    /// people by naming groups).
    @ObservationIgnored var rejoinAsks: [Date] = []
    var chatListState: ListLoadState = .loaded
    var deviceAlert: DeviceAlert? = nil
    /// What the server says about allowed versions and the policies. Kept between launches.
    var remoteConfig: RemoteAppConfig?
    @ObservationIgnored var appConfigService: AppConfigFetching?
    @ObservationIgnored private var lastConfigCheck = Date.distantPast
    /// "A new version is out" is closed for this launch of the app.
    var updateBannerClosed = false
    /// Goes up when the policies are accepted, so a screen that reads the saved versions redraws.
    var legalVersionAccepted = 0
    @ObservationIgnored private lazy var lastHandleRefresh: Date = defaults.object(forKey: "handleRefreshedAt") as? Date ?? .distantPast
    /// Missed calls since the Calls tab was last looked at, for the number on the tab.
    var missedCallsUnseen = 0
    /// Whether the account is in good standing, suspended or banned.
    var standing: AccountStanding = .ok
    /// Set once the account is banned, and kept after the server deletes it, until the person erases this phone.
    var ban: BanNote?
    /// This device was marked by a ban, so it can't make an account.
    var deviceBlocked = false
    @ObservationIgnored var standingService: StandingFetching?
    @ObservationIgnored var banStore: SecretStore = KeychainStore(service: "com.wiredog.messenger.ban")
    /// The call on screen, if any. Set by the call manager.
    var call: CallSession? { callManager.session }
    @ObservationIgnored private(set) var callManager: CallManager!
    /// Calls need a relay so neither person sees the other's address. Until one is set up, a person can choose to allow
    /// direct calls, which show their internet address to the other person.
    /// Calls that skip the relay, so the other person could see this phone's internet address. Never offered to people: it
    /// exists only so tests can make calls without a relay server, and it is not saved.
    @ObservationIgnored var allowDirectCalls = false
    /// Calls go through WireDog's relay servers, so neither person sees the other's internet address. Turning it off connects
    /// phones directly, which can be faster and shows each person's address to the other. Per device, never synced.
    var useRelayForCalls = true { didSet { defaults.set(useRelayForCalls, forKey: Key.callsRelay) } }
    /// What to tell the person when a call couldn't start.
    var callProblem: String?
    @ObservationIgnored var voipToken: Data?

    var readReceipts: Bool { didSet { defaults.set(readReceipts, forKey: Key.readReceipts); recordChanged(); notePreference("set.readReceipts", readReceipts ? "1" : "0") } }
    var typingIndicators: Bool { didSet { defaults.set(typingIndicators, forKey: Key.typing); recordChanged(); notePreference("set.typing", typingIndicators ? "1" : "0") } }
    var defaultTimer: DisappearingTimer { didSet { defaults.set(defaultTimer.stored, forKey: Key.timer); recordChanged(); notePreference("set.timer", defaultTimer.stored) } }
    var appLock: Bool { didSet { defaults.set(appLock, forKey: Key.appLock); recordChanged(); publishShareDirectory() } }
    /// How long the app may be away before the app lock asks again, in seconds (0 asks every time). Per device.
    var appLockTimeout: TimeInterval { didSet { defaults.set(appLockTimeout, forKey: "appLockTimeoutSeconds") } }
    /// The app lock asks for the app PIN instead of Face ID or the phone's passcode. Per device: never synced or transferred.
    var appLockUsesPIN: Bool { didSet { defaults.set(appLockUsesPIN, forKey: "appLockUsesPIN"); publishShareDirectory() } }
    var hideInSwitcher: Bool { didSet { defaults.set(hideInSwitcher, forKey: Key.hideSwitcher); recordChanged() } }
    /// Whether this phone makes a card for a web address you type. Off until chosen: making one means this phone
    /// contacts the website, which can see its address.
    var linkPreviewsOn: Bool { didSet { defaults.set(linkPreviewsOn, forKey: Key.linkPreviews); notePreference("set.previews", linkPreviewsOn ? "1" : "0"); publishShareDirectory() } }
    /// Whether photos and videos are sent in High quality (bigger files) instead of Standard. This phone only, not synced.
    /// Kept in the shared settings, where the picking and sharing code reads it.
    var sendHighQuality: Bool { didSet { AppGroup.defaults.set(sendHighQuality ? SendQuality.high.rawValue : nil, forKey: SendQuality.key) } }
    @ObservationIgnored var previewFetcher: LinkPreviewFetching = WebLinkPreviews()
    var backupsOn: Bool {
        didSet {
            guard backupsOn != oldValue else { return }
            defaults.set(backupsOn, forKey: Key.backups)
            if backupsOn { Task { await backUpNow() } } else { Task { await stopBackups() } }
        }
    }
    /// For the Backups screen: "Today, 3:12 AM", or "Never".
    var lastBackup = "Never"
    @ObservationIgnored var lastBackupAt: Date?
    var backupState: BackupState = .idle
    @ObservationIgnored private var lastBackupAttempt = Date.distantPast
    @ObservationIgnored private var lastBackupDigest: Data?
    /// No Apple push: no message alerts, and calls ring only while the app is open.
    /// When push is built, turning this on must also delete the token from the server
    /// and apply to every linked device.
    var maximumPrivacy: Bool {
        didSet {
            defaults.set(maximumPrivacy, forKey: Key.maximumPrivacy)
            recordChanged()
            if oldValue != maximumPrivacy { maximumPrivacyChanged() }
        }
    }

    // MARK: Notifications

    /// What still alerts from a muted chat. All on unless changed, in Settings, Notifications, While muted.
    var ringsWhenMuted = true {
        didSet { defaults.set(ringsWhenMuted, forKey: Key.mutedCalls); callManager.ringsWhenMuted = ringsWhenMuted; mutedChanged("set.muted.calls", ringsWhenMuted) }
    }
    var mentionsWhenMuted = true {
        didSet { defaults.set(mentionsWhenMuted, forKey: Key.mutedMentions); mutedChanged("set.muted.mentions", mentionsWhenMuted) }
    }
    var repliesWhenMuted = true {
        didSet { defaults.set(repliesWhenMuted, forKey: Key.mutedReplies); mutedChanged("set.muted.replies", repliesWhenMuted) }
    }

    /// Whether a reaction to one of your messages alerts. On unless turned off.
    var reactionAlerts = true {
        didSet { defaults.set(reactionAlerts, forKey: Key.reactionAlerts); mutedChanged("set.reactions", reactionAlerts) }
    }

    private func mutedChanged(_ key: String, _ on: Bool) {
        notePreference(key, on ? "1" : "0")
        if !loading { directoryStore?.save(notificationDirectory) }
    }

    /// Settings, Notifications, Reset: every notification choice back to how the app starts.
    func resetNotificationSettings() {
        notificationPreview = .full
        ringsWhenMuted = true
        mentionsWhenMuted = true
        repliesWhenMuted = true
        reactionAlerts = true
        if maximumPrivacy { maximumPrivacy = false }
    }

    /// Ask Apple for a push token, and stop receiving one. Set by the app; tests leave them empty.
    @ObservationIgnored var registerForPush: () -> Void = {}
    @ObservationIgnored var unregisterFromPush: () -> Void = {}
    @ObservationIgnored private var pushToken: Data?
    /// Builds run or installed from Xcode get tokens for Apple's test service; TestFlight and the App Store get the real one.
    /// Read from how the build is signed, not from its configuration: a Release build installed from Xcode is still a test build.
    @ObservationIgnored var pushSandbox: Bool = BuildEnvironment.usesAppleTestServices

    /// Called when the app opens: asks Apple for a token unless maximum privacy is on.
    func startPush() {
        guard phase == .main, messenger.isLive, !maximumPrivacy else { return }
        registerForPush()
        Task { await syncPush(); await syncVoip() }
    }

    func pushTokenArrived(_ token: Data) {
        pushToken = token
        Task { await syncPush() }
    }

    /// Tells the server the token, once. The token can change, so it is sent again when it does.
    func syncPush() async {
        guard phase == .main, messenger.isLive, !maximumPrivacy, let token = pushToken else { return }
        let tag = "\(pushSandbox ? "s" : "p")\(token.base64EncodedString())"
        guard defaults.string(forKey: Key.pushUploaded) != tag else { return }
        do {
            try await messenger.setPushToken(token, sandbox: pushSandbox)
            defaults.set(tag, forKey: Key.pushUploaded)
        } catch {
            AppLog.error("notifications", "Couldn't send the push token: \(error)")
        }
    }

    /// Maximum privacy means Apple is not involved: the token is deleted here and on the server.
    private func maximumPrivacyChanged() {
        if maximumPrivacy {
            unregisterFromPush()
            defaults.removeObject(forKey: Key.pushUploaded)
            defaults.removeObject(forKey: Key.voipUploaded)
            guard phase == .main, messenger.isLive else { return }
            Task {
                try? await messenger.setVoipToken(nil, sandbox: pushSandbox)
                do { try await messenger.setPushToken(nil, sandbox: pushSandbox) } catch {
                    AppLog.error("notifications", "Couldn't turn off push on the server: \(error)")
                }
            }
        } else {
            startPush()
        }
    }

    /// The time, replaceable so tests can move it.
    @ObservationIgnored private let now: () -> Date

    init(backend: MessengerBackend, accounts: AccountService = LocalAccounts(),
         messenger: Messenger = NoMessenger(), archive: Archive = NoArchive(),
         recovery: RecoveryService = LocalRecovery(), reports: ReportService = LocalReports(),
         backups: BackupService = LocalBackups(), avatars: AvatarStoring = MemoryAvatars(),
         transfer: DeviceTransfer = NoDeviceTransfer(),
         defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.now = now
        self.avatars = avatars
        self.transfer = transfer
        reviewGate = ReviewGate(defaults: defaults)
        reviewGate.noteLaunch(now())
        self.recovery = recovery
        self.backups = backups
        self.reporter = reports
        self.backend = backend
        self.accounts = accounts
        self.messenger = messenger
        self.archive = archive
        self.defaults = defaults
        defaults.register(defaults: [Key.readReceipts: true, Key.typing: true, Key.backups: false])

        phase = defaults.bool(forKey: Key.onboarded) && backend.isAvailable ? .main : .onboarding
        if let saved = Self.savedProfile(in: defaults) {
            profile = saved
        } else {
            let name = NameGenerator.suggest()
            profile = Profile(displayName: name, handle: Handle.generate(displayName: name))
        }
        readReceipts = defaults.bool(forKey: Key.readReceipts)
        typingIndicators = defaults.bool(forKey: Key.typing)
        defaultTimer = DisappearingTimer(stored: defaults.string(forKey: Key.timer))
        appLock = defaults.bool(forKey: Key.appLock)
        appLockTimeout = defaults.object(forKey: "appLockTimeoutSeconds") as? Double ?? AuthPolicy.lockTimeout
        appLockUsesPIN = defaults.bool(forKey: "appLockUsesPIN")
        hideInSwitcher = defaults.bool(forKey: Key.hideSwitcher)
        backupsOn = defaults.bool(forKey: Key.backups)
        linkPreviewsOn = defaults.bool(forKey: Key.linkPreviews)
        sendHighQuality = SendQuality.current == .high
        lastBackupAt = defaults.object(forKey: Key.lastBackup) as? Date
        lastBackup = lastBackupAt.map { Self.describe(backup: $0, now: now()) } ?? "Never"
        maximumPrivacy = defaults.bool(forKey: Key.maximumPrivacy)
        notificationPreview = defaults.string(forKey: NotificationPreview.key).flatMap(NotificationPreview.init(rawValue:)) ?? .full
        useRelayForCalls = defaults.object(forKey: Key.callsRelay) as? Bool ?? true
        ban = BanNote.load(from: banStore)
        remoteConfig = defaults.data(forKey: Key.remoteConfig).flatMap { try? JSONDecoder().decode(RemoteAppConfig.self, from: $0) }
        makeCallManager()
        ringsWhenMuted = defaults.object(forKey: Key.mutedCalls) as? Bool ?? true
        mentionsWhenMuted = defaults.object(forKey: Key.mutedMentions) as? Bool ?? true
        repliesWhenMuted = defaults.object(forKey: Key.mutedReplies) as? Bool ?? true
        reactionAlerts = defaults.object(forKey: Key.reactionAlerts) as? Bool ?? true
        callManager.ringsWhenMuted = ringsWhenMuted
        signInRefusedSince = defaults.object(forKey: Key.refusedSince) as? Date
        signInStuck = signInRefusedSince.map { now().timeIntervalSince($0) >= Self.stuckAfter } ?? false
        load()
    }

    /// People who know you: chats and earlier chats, not blocked, and not someone you only sent a request to.
    var peopleWhoKnowYouList: [String] { peopleWhoKnowYou }

    private var peopleWhoKnowYou: [String] {
        let ids = Set(chats.compactMap { $0.contact?.accountID } + contacts.keys)
        return ids.filter { !isBlocked($0) }.sorted()
    }

    /// Tells everyone you know your new name. A nickname they gave you stays theirs.
    private func nameChanged(from old: String) {
        guard old != profile.displayName, phase == .main, messenger.isLive else { return }
        // Groups carry each member's name themselves, so people there who aren't contacts hear it too.
        if let me = myAccountID, let new = Clean.name(profile.displayName) {
            for (id, record) in groups where record.state.contains(me) && record.state.member(me)?.name != new {
                change(id) { $0.refreshing(me, name: new, deliveryKey: nil) }
            }
        }
        let payload = Payload(kind: .profile, name: profile.displayName)
        let people = peopleWhoKnowYou
        Task {
            for accountID in people { try? await messenger.send(payload, to: accountID) }
        }
    }

    /// The name and handle are sealed with a key that never leaves this phone, because the preferences they sit in go into
    /// device backups. A key of their own: the one for chats is destroyed on resets that keep the profile.
    private static let profileVault = LocalVault(keyStore: KeychainStore(service: "com.wiredog.messenger.profile"))

    private func saveProfile() {
        Self.save(profile, in: defaults)
    }

    private static func save(_ profile: Profile, in defaults: UserDefaults) {
        guard let plain = try? JSONEncoder().encode([profile.displayName, profile.handle]),
              let sealed = try? profileVault.seal(plain, purpose: Key.profile) else { return }
        defaults.set(sealed, forKey: Key.profile)
    }

    private static func savedProfile(in defaults: UserDefaults) -> Profile? {
        // Test builds before this saved both in the clear: seal them and remove the old entries.
        if let name = defaults.string(forKey: "displayName"), let handle = defaults.string(forKey: "handle") {
            let old = Profile(displayName: name, handle: handle)
            save(old, in: defaults)
            if defaults.data(forKey: Key.profile) != nil {
                defaults.removeObject(forKey: "displayName")
                defaults.removeObject(forKey: "handle")
            }
            return old
        }
        guard let sealed = defaults.data(forKey: Key.profile),
              let plain = try? profileVault.open(sealed, purpose: Key.profile),
              let parts = try? JSONDecoder().decode([String].self, from: plain), parts.count == 2 else { return nil }
        return Profile(displayName: parts[0], handle: parts[1])
    }

    func load() {
        // Nothing is saved while the chats are being read in: assigning them empty first would overwrite the
        // saved ones before they are read.
        loading = true
        let snapshot = backend.snapshot()
        chats = snapshot.chats
        requests = snapshot.requests
        calls = snapshot.calls
        devices = snapshot.devices
        blockedPeople = snapshot.blockedNames.map { BlockedPerson(id: "sample:\($0)", name: $0, tone: .slate, date: now()) }
        chatListState = .loaded
        loading = true
        pending = [:]
        contacts = [:]
        if let saved = archive.load() {
            apply(saved)
        } else {
            groups = [:]
            invitesSent = [:]
            fileDeletes = []
            waiting = [:]
        }
        loading = false
        resumeDownloads()
        // Anything that ran out while the app was closed goes now.
        removeExpired()
    }

    /// Takes saved chats, groups and people as this phone's own. Used when starting and when restoring a backup.
    /// A chat with this person's own account is the My Notes chat. A restore from an older record once made it as an ordinary
    /// empty chat (showing an initial, not the pencil): it is marked as notes again, or dropped if the real one exists.
    private func healNotesChat() {
        guard let me = myAccountID else { return }
        let own = chats.indices.filter { chats[$0].groupID == nil && !chats[$0].isNotes && chats[$0].contact?.accountID == me }
        guard !own.isEmpty else { return }
        if chats.contains(where: \.isNotes) {
            let drop = Set(own.filter { chats[$0].messages.isEmpty })
            chats = chats.indices.filter { !drop.contains($0) }.map { chats[$0] }
        } else if let first = own.first {
            chats[first].isNotes = true
        }
    }

    private func apply(_ saved: ArchiveData) {
        chats = saved.chats.map(Self.chat)
        requests = saved.requests.map(Self.request)
        pending = saved.pending
        contacts = saved.contacts ?? [:]
        blockedPeople = saved.blocked ?? blockedPeople
        groups = [:]
        for saved in saved.groupChats ?? [] {
            groups[saved.record.state.id] = saved.record
            chats.append(Self.groupChat(saved))
        }
        invitesSent = (saved.invitesSent ?? [:]).mapValues(Set.init)
        fileDeletes = saved.fileDeletes ?? []
        waiting = saved.waiting ?? [:]
        calls = (saved.calls ?? []).compactMap(Self.call)
        // Names and the like are rebuilt from the group.
        for index in chats.indices where chats[index].groupID != nil { refreshGroupChat(at: index) }
        healNotesChat()
    }

    // MARK: Saved chats

    /// Where the notification extension finds names, and the setting for what an alert shows.
    /// Set by the app; tests leave them empty.
    @ObservationIgnored var directoryStore: NotificationDirectoryStore?
    /// What the app and the Share sheet hand each other.
    @ObservationIgnored var shareStore: ShareStore?
    /// Messages the notification extension already receipted as delivered.
    @ObservationIgnored var receiptedStore: ReceiptedStore?
    @ObservationIgnored var sharedDefaults: UserDefaults?

    /// How much a message alert shows. Read by the notification extension, so it is kept in the shared defaults.
    var notificationPreview: NotificationPreview = .full {
        didSet {
            defaults.set(notificationPreview.rawValue, forKey: NotificationPreview.key)
            publishNotificationSettings()
        }
    }

    func publishNotificationSettings() {
        sharedDefaults?.set(notificationPreview.rawValue, forKey: NotificationPreview.key)
    }

    /// What the extension may know, from the current chats: who you chat with, and their names unless alerts
    /// are set to show nothing.
    var notificationDirectory: NotificationDirectory {
        var directory = NotificationDirectory()
        let showNames = notificationPreview != .none
        for (id, person) in contacts {
            directory.known.insert(id)
            if showNames { directory.names[id] = person.name }
        }
        for chat in chats {
            guard let id = chat.contact?.accountID else { continue }
            directory.known.insert(id)
            if showNames { directory.names[id] = chat.shownName }
        }
        directory.requesters = Set(requests.compactMap(\.accountID))
        directory.blocked = Set(blockedPeople.map(\.id))
        directory.muted = Set(chats.filter(\.muted).compactMap { $0.contact?.accountID })
        directory.me = myAccountID
        var until: [String: Date] = [:]
        for chat in chats where chat.muted {
            if let when = chat.mutedUntil, let key = chat.contact?.accountID ?? chat.groupID { until[key] = when }
        }
        directory.mutedUntil = until.isEmpty ? nil : until
        directory.whileMuted = WhileMuted(calls: ringsWhenMuted, mentions: mentionsWhenMuted, replies: repliesWhenMuted)
        directory.reactionAlerts = reactionAlerts
        // Groups: who is in them is known, so a member's message can be told "delivered" and shown with their name.
        var labels: [String: GroupLabel] = [:]
        for chat in chats {
            guard let id = chat.groupID, let state = groups[id]?.state else { continue }
            for person in state.members where person.accountID != myAccountID { directory.known.insert(person.accountID) }
            labels[id] = GroupLabel(title: state.title, names: showNames ? Dictionary(uniqueKeysWithValues: state.members.map { ($0.accountID, $0.name) }) : [:],
                                    muted: chat.muted)
        }
        directory.groups = labels
        return directory
    }

    /// The number on the app's icon, from the unread messages in chats that are not muted and the requests waiting. Also kept
    /// where the notification extension can add to it while the app is closed.
    @ObservationIgnored var setBadge: (Int) -> Void = { _ in }
    @ObservationIgnored private var lastBadge = -1

    func updateBadge() {
        let count = phase == .main ? unreadChatsCount : 0
        guard count != lastBadge else { return }
        lastBadge = count
        sharedDefaults?.set(count, forKey: AppGroup.badgeKey)
        setBadge(count)
    }

    private func persist() {
        guard !loading else { return }
        updateBadge()
        directoryStore?.save(notificationDirectory)
        publishShareDirectory()
        archive.save(archiveData)
        recordChanged()
    }

    /// Everything kept on this phone, as it is saved and as it is backed up.
    var archiveData: ArchiveData {
        ArchiveData(
            chats: chats.compactMap(Self.archived),
            requests: requests.compactMap(Self.archived),
            pending: pending, contacts: contacts, blocked: blockedPeople,
            groupChats: chats.compactMap { chat in
                guard let id = chat.groupID, let record = groups[id] else { return nil }
                return ArchivedGroupChat(id: chat.id, record: record, preview: chat.preview, time: chat.time,
                                         unread: chat.unread, pinned: chat.pinned, muted: chat.muted,
                                         removed: chat.removed ? true : nil,
                                         messages: chat.messages.compactMap(Self.saved),
                                         draft: chat.draft.isEmpty ? nil : chat.draft,
                                         mutedUntil: chat.mutedUntil, markedUnread: chat.markedUnread ? true : nil,
                                         hidden: chat.hidden ? true : nil)
            },
            invitesSent: invitesSent.mapValues { Array($0) }.filter { !$0.value.isEmpty },
            fileDeletes: fileDeletes.isEmpty ? nil : fileDeletes,
            calls: calls.isEmpty ? nil : calls.map(Self.saved),
            waiting: waiting.isEmpty ? nil : waiting)
    }

    // MARK: Recovery Key

    /// What the encrypted record on the server holds, from this phone's current state.
    private var recordContent: AccountRecord.Content {
        var people: [String: AccountRecord.Contact] = [:]
        for (id, person) in contacts {
            people[id] = AccountRecord.Contact(accountID: id, name: person.name, nickname: nil, tone: person.tone,
                                               age: person.age)
        }
        for chat in chats where !chat.isNotes {
            guard let contact = chat.contact, let id = contact.accountID else { continue }
            people[id] = AccountRecord.Contact(accountID: id, name: contact.name,
                                               nickname: contact.nickname.isEmpty ? nil : contact.nickname,
                                               tone: contact.tone, age: contact.age)
        }
        if let own = myAccountID { people[own] = nil }
        let keys = messenger.identityKeys()
        for id in people.keys { people[id]?.identityKey = keys[id]; people[id]?.deliveryKey = messenger.deliveryKey(for: id) }
        return AccountRecord.Content(
            displayName: profile.displayName, handle: profile.handle,
            contacts: people.values.sorted { $0.accountID < $1.accountID },
            settings: AccountRecord.Settings(readReceipts: readReceipts, typingIndicators: typingIndicators,
                                             defaultTimer: defaultTimer.stored, hideInSwitcher: hideInSwitcher,
                                             appLock: appLock, maximumPrivacy: maximumPrivacy),
            blocked: blockedPeople.filter { !$0.id.hasPrefix("sample:") }
                .map { AccountRecord.Blocked(accountID: $0.id, name: $0.name, tone: $0.tone) },
            avatar: profilePhoto)
    }

    /// Keeps the server's record current a few seconds after contacts or settings change.
    private func recordChanged() {
        guard !loading, phase == .main, recovery.hasKey else { return }
        let content = recordContent
        guard content != lastRecord else { return }
        recordTask?.cancel()
        recordTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            do {
                try await recovery.update(content)
                lastRecord = content
                defaults.set(now(), forKey: Key.recordSaved)
            } catch {
                AppLog.error("recovery", "Couldn't update the recovery record: \(error)")
            }
        }
    }

    @ObservationIgnored private var refreshingRecord = false

    /// The record is saved again at least once a month, even when nothing changed. The server cannot tell whose a record is,
    /// so a record nobody has touched for a long time is the only sign that it is no longer wanted.
    func refreshRecordMonthly() {
        let saved = defaults.object(forKey: Key.recordSaved) as? Date
        guard !refreshingRecord, !loading, phase == .main, recovery.hasKey, messenger.isLive,
              saved.map({ now().timeIntervalSince($0) > 30 * 86_400 }) ?? true else { return }
        refreshingRecord = true
        Task {
            defer { refreshingRecord = false }
            let content = recordContent
            do {
                try await recovery.update(content)
                lastRecord = content
                defaults.set(now(), forKey: Key.recordSaved)
            } catch {
                AppLog.error("recovery", "Couldn't save the recovery record again: \(error)")
            }
        }
    }

    /// Makes the Recovery Key, stores its record on the server, and gives the words to show.
    func prepareRecoveryKey() async throws -> [String] {
        let content = recordContent
        let words = try await recovery.createKey(content)
        lastRecord = content
        return words
    }

    /// The words again, for the Settings screen.
    func currentRecoveryWords() -> [String]? { recovery.words() }

    /// A new key replaces the old one. The old words keep working until `finishNewRecoveryKey`, which is called once the
    /// new ones have been shown.
    func rotateRecoveryKey() async throws -> [String] {
        let content = recordContent
        let words = try await recovery.rotateKey(content)
        lastRecord = content
        return words
    }

    /// Call once the words are on screen. Safe to call when nothing is new.
    @discardableResult
    func finishNewRecoveryKey() async -> WordsState {
        guard recovery.hasPendingKey else { return .good }
        let state = await recovery.finishNewKey()
        if state == .good { await wordsChanged() }
        return state
    }

    /// Before showing the words: collects anything on its way (another device may have made new ones), then asks.
    func checkRecoveryWords() async -> WordsState {
        await checkInbox()
        return await recovery.checkWords()
    }

    /// A backup still stored under the words before goes too. Kept to try again if the server did not confirm.
    private func removeBackupUnderEarlierWords() async {
        guard let before = recovery.previousKeyWords, await backups.delete(words: before) else { return }
        recovery.forgetPreviousKey()
    }

    /// New words are the only ones now: the person's other devices are told, and the backup moves to them.
    private func wordsChanged() async {
        await shareRecoveryKey()
        lastBackupAt = nil
        lastBackupDigest = nil
        if backupsOn && !isLinkedDevice { await backUpNow() }
    }

    /// To this person's own devices only, sealed like any message. It also carries this device's delivery key, which the
    /// others take from the main device.
    private func shareRecoveryKey() async {
        guard let secret = recovery.currentSecret else { return }
        await messenger.refreshOwnDevices()
        await messenger.syncToOtherDevices(Payload(kind: .recoveryKey, recoveryKey: secret))
    }

    /// Words shown but not yet confirmed with the server (no connection at the time): tried again while the app is open.
    private func retryNewWordsIfDue() {
        guard phase == .main, !transferInProgress, recovery.pendingKeyWasShown || recovery.hasRecordsToRemove,
              now().timeIntervalSince(lastWordsRetry) >= 60 else { return }
        lastWordsRetry = now()
        Task {
            await finishNewRecoveryKey()
            await recovery.removeReplacedRecords()
        }
    }

    /// Looks for an account this phone already has the key to. Called when setup starts.
    func checkForPreviousAccount() async {
        guard phase == .onboarding, recovery.hasKey else { previousAccount = .none; return }
        let found = await recovery.previousAccount()
        // Once the server has said the saved words are no good, a later silence does not take that back.
        if case .unusable = previousAccount, found == .unknown {} else { previousAccount = found }
        previousRole = await roleHere()
        AppLog.info("account", "Earlier account on this phone: \(previousAccount == .none ? "none" : "found")")
    }

    /// "Start over" deletes the account only from a main device whose saved words the server has not called useless.
    var startOverDeletesAccount: Bool {
        if case .unusable = previousAccount { return false }
        return previousRole == .main
    }

    /// Only a main device the server still accepts may delete the account. Without a connection it is taken to be one:
    /// deleting then fails and says so, and nothing is removed.
    private func roleHere() async -> PreviousRole {
        if isLinkedDevice { return .linked }
        do {
            try await accounts.checkSignIn()
        } catch let error as AccountError where error == .signedOut || error == .unauthorized {
            return .signedOut
        } catch {}
        return .main
    }

    /// "Start over" on a device that is not the main one: only this device is cleared. The account, its record and its
    /// backup stay as they are.
    func startOverOnThisDevice() {
        AppLog.info("account", "Starting over on this device only")
        recordTask?.cancel()
        lastRecord = nil
        directoryStore?.clear()
        receiptedStore?.clear()
        shareStore?.clear()
        messenger.reset()
        archive.clear()
        accounts.forget()
        recovery.forgetKey()
        blockedPeople = []
        previousAccount = .none
        for key in [Key.onboarded, Key.profile] { defaults.removeObject(forKey: key) }
        let name = NameGenerator.suggest()
        profile = Profile(displayName: name, handle: Handle.generate(displayName: name))
        load()
        phase = .onboarding
    }

    /// The other devices still signed in, for the list after a restore.
    func devicesStillSignedIn() async -> [LinkedDevice] {
        ((try? await deviceRegistry.list()) ?? []).filter { !$0.thisDevice }
    }

    /// "Continue as ...": the existing restore, with the key this phone already holds, so nobody has to type it.
    func continueAsPreviousAccount(progress: @escaping (Int) -> Void) async throws {
        guard let words = recovery.words() else { throw AccountError.noAccountForKey }
        try await restoreAccount(words: words, progress: progress)
        previousAccount = .none
    }

    /// Takes the account over on this phone. The old phone is signed out. When the words are for the account this device
    /// already holds and its chats are here, they stay.
    func restoreAccount(words: [String], progress: @escaping (Int) -> Void) async throws {
        replacingSignIn = true
        defer { replacingSignIn = false }
        restoreAttempts += 1
        var sameAccount = false
        // Already set means an earlier attempt may have moved the account and lost the reply.
        let wasPending = defaults.bool(forKey: Key.restorePending)
        var sent = false
        var content: AccountRecord.Content
        do {
            content = try await recovery.restore(words: words, committing: { same in
                sameAccount = same
                sent = true
                // If the server's answer is lost after it has moved the account, this device's old sign-in reads as signed
                // out. This keeps that from erasing anything.
                if same { self.defaults.set(true, forKey: Key.restorePending) }
            }, progress: { value in
                Task { @MainActor in progress(value) }
            })
        } catch {
            // The server said no to this attempt, so this one moved nothing.
            if sent && !wasPending && Self.isClearRefusal(error) { defaults.removeObject(forKey: Key.restorePending) }
            throw error
        }
        // Older records listed the My Notes chat as a contact: this account is not its own contact.
        if let own = accounts.accountID { content.contacts.removeAll { $0.accountID == own } }
        defaults.removeObject(forKey: Key.restorePending)
        clearSignInTrouble()
        if sameAccount && phase == .main {
            messenger.resetSessions()
            defaults.removeObject(forKey: Key.pushUploaded)
            defaults.removeObject(forKey: Key.voipUploaded)
            restoreBackupFile = nil
            restoredMessages = true
            startPush()
            persist()
            AppLog.info("recovery", "Signed in again with the Recovery Key, chats kept")
            // A restore makes a new delivery key, so contacts are told it.
            defaults.set(true, forKey: Key.announceKey)
            Task { await shareRecoveryKey() }
            return
        }
        messenger.reset()
        archive.clear()
        waiting = [:]

        profile = Profile(displayName: content.displayName, handle: content.handle)
        avatars.clear()
        imageCache = [:]
        if let own = Clean.avatar(content.avatar) { avatars.save(own, for: Self.ownPhotoKey) }
        photoVersion += 1
        readReceipts = content.settings.readReceipts
        typingIndicators = content.settings.typingIndicators
        defaultTimer = DisappearingTimer(stored: content.settings.defaultTimer)
        hideInSwitcher = content.settings.hideInSwitcher
        appLock = content.settings.appLock
        maximumPrivacy = content.settings.maximumPrivacy

        // The people come back from the account record; their messages come back from a backup, if there is one.
        loading = true
        pending = [:]
        requests = []
        contacts = [:]
        blockedPeople = (content.blocked ?? []).map {
            BlockedPerson(id: $0.accountID, name: $0.name, tone: $0.tone, date: now())
        }
        for person in content.contacts {
            contacts[person.accountID] = ArchivedPerson(name: person.name, tone: person.tone, age: person.age)
        }
        // Their keys come back too, so a restored device refuses a different one from the start.
        messenger.adoptContactKeys(content.contacts.reduce(into: [:]) { $0[$1.accountID] = $1.identityKey })
        messenger.adoptDeliveryKeys(content.contacts.reduce(into: [:]) { if let key = $1.deliveryKey { $0[$1.accountID] = key } })
        chats = content.contacts.map { person in
            Chat(kind: .direct(Contact(accountID: person.accountID, name: person.name,
                                       nickname: person.nickname ?? "", tone: person.tone, age: person.age)),
                 title: person.name, tone: person.tone, disappearing: defaultTimer)
        }
        // The messages, if there is a backup, replace the empty chats. People who joined after it came back too.
        restoredMessages = nil
        do {
            let file = restoreBackupFile
            restoreBackupFile = nil
            let saved: ArchiveData?
            if let file {
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                saved = try backups.open(try Data(contentsOf: file), words: words)
            } else {
                var found = try await backups.fetch(words: words)
                // The words may have been changed by a device that does not make the backups: the last one is still
                // under the words before.
                if found == nil, let before = recovery.previousKeyWords { found = try await backups.fetch(words: before) }
                saved = found
            }
            if let saved {
                let fromRecord = chats, blocked = blockedPeople
                apply(saved)
                for (id, photo) in saved.avatars ?? [:] where Clean.avatar(photo) != nil { avatars.save(photo, for: id) }
                photoVersion += 1
                blockedPeople = blocked
                for person in content.contacts {
                    contacts[person.accountID] = contacts[person.accountID] ?? ArchivedPerson(name: person.name, tone: person.tone, age: person.age)
                }
                for chat in fromRecord where !chats.contains(where: { $0.contact?.accountID == chat.contact?.accountID && $0.groupID == nil }) {
                    chats.append(chat)
                }
                for index in chats.indices { chats[index].preview = Self.lastPreview(chats[index]) }
                restoredMessages = true
                backupsOn = true
            }
        } catch {
            AppLog.error("backup", "The backup could not be restored: \(error)")
            restoredMessages = false
        }
        keepVerifiedOnlyWithKey(content.contacts.reduce(into: [:]) { $0[$1.accountID] = $1.identityKey })
        loading = false
        persist()
        lastRecord = content
        resumeDownloads()
        AppLog.info("recovery", "Restored with \(content.contacts.count) contacts")
        // Devices still linked learn this device's new delivery key, so they can carry on, and so do the contacts.
        defaults.set(true, forKey: Key.announceKey)
        Task { await shareRecoveryKey() }
    }

    /// Another phone took this account over, so this one is signed out and its data erased.
    func signedOutByServer() {
        // A banned account is deleted after a week; the ban screen stays until the person erases this phone.
        guard phase == .main, ban == nil else { return }
        AppLog.info("account", "Signed out: another device took over")
        messenger.reset()
        signOut()
        // After signing out, which saves an empty list: the file itself goes.
        archive.clear()
    }

    private static func chat(_ saved: ArchivedChat) -> Chat {
        var contact = Contact(accountID: saved.accountID, name: saved.person.name,
                              nickname: saved.person.nickname ?? "", tone: saved.person.tone, age: saved.person.age)
        contact.verified = saved.verified ?? false
        contact.safetyNumberChanged = saved.safetyNumberChanged ?? false
        // Chats saved before this was kept: the first message is the earliest the phone can say it knew the key.
        contact.keySince = saved.keySince ?? saved.messages.compactMap(\.sentAt).min() ?? Date()
        var chat = Chat(id: saved.id, kind: .direct(contact), title: saved.person.name, tone: saved.person.tone,
                        preview: saved.preview, time: saved.time, unread: saved.unread,
                        pinned: saved.pinned ?? false, muted: saved.muted ?? false,
                        disappearing: DisappearingTimer(stored: saved.disappearing),
                        messages: saved.messages.map { Self.message($0) })
        chat.draft = saved.draft ?? ""
        chat.mutedUntil = saved.mutedUntil
        chat.markedUnread = saved.markedUnread ?? false
        chat.isNotes = saved.notes ?? false
        return chat
    }

    /// One message as it was saved.
    static func message(_ saved: ArchivedMessage, names: [String: GroupPerson] = [:]) -> Message {
        var message = Message(id: saved.id,
                              body: saved.notice.map { .notice($0) } ?? .text(saved.text),
                              outgoing: saved.outgoing, time: saved.time, status: saved.status)
        message.expiresIn = saved.expiresIn
        message.expiresAt = saved.expiresAt
        message.sentAt = saved.sentAt
        message.reactions = saved.reactions ?? []
        message.editCount = saved.editCount ?? 0
        message.edited = saved.edited ?? false
        message.quote = saved.quote.map { Message.Quote(author: $0.author, text: $0.text, id: $0.id) }
        message.mentions = saved.mentions ?? []
        if saved.deleted == true { message.body = .deleted }
        if saved.memberWarning == true { message.body = .safetyNumberChanged }
        message.senderID = saved.senderID
        message.receipts = saved.receipts ?? [:]
        message.linkPreview = saved.linkPreview
        message.attachments = (saved.attachments ?? []).map {
            // Whether it is on this phone is checked when it is next needed.
            Attachment(pointer: $0.pointer, state: $0.state == .expired ? .expired : .waiting, deleteToken: $0.deleteToken)
        }
        // In a group: who wrote it, by the name the group has for them.
        if let id = saved.senderID, !saved.outgoing {
            message.sender = Message.Sender(name: names[id]?.name ?? "Former member", tone: Handle.tone(for: id))
        }
        return message
    }

    /// One message, to be saved. Photos and voice notes are not saved yet.
    static func saved(_ message: Message) -> ArchivedMessage? {
        var saved: ArchivedMessage
        switch message.body {
        case .text(let text):
            saved = ArchivedMessage(id: message.id, text: text, outgoing: message.outgoing,
                                    time: message.time, status: message.status,
                                    expiresIn: message.expiresIn, expiresAt: message.expiresAt,
                                    sentAt: message.sentAt, reactions: message.reactions.isEmpty ? nil : message.reactions,
                                    editCount: message.editCount == 0 ? nil : message.editCount,
                                    edited: message.edited ? true : nil,
                                    quote: message.quote.map { ArchivedQuote(author: $0.author, text: $0.text, id: $0.id) },
                                    deleted: nil, notice: nil)
        case .deleted:
            saved = ArchivedMessage(id: message.id, text: "", outgoing: message.outgoing, time: message.time,
                                    status: message.status, expiresIn: nil, expiresAt: nil,
                                    sentAt: message.sentAt, deleted: true, notice: nil)
        case .safetyNumberChanged where message.senderID != nil:
            var warning = ArchivedMessage(id: message.id, text: "", outgoing: false, time: message.time,
                                          status: .sent, expiresIn: nil, expiresAt: nil,
                                          sentAt: message.sentAt, deleted: nil, notice: nil)
            warning.senderID = message.senderID
            warning.memberWarning = true
            return warning
        case .notice(let notice):
            return ArchivedMessage(id: message.id, text: "", outgoing: false, time: message.time,
                                   status: .sent, expiresIn: nil, expiresAt: nil,
                                   sentAt: message.sentAt, deleted: nil, notice: notice)
        default:
            return nil
        }
        saved.senderID = message.senderID
        saved.mentions = message.mentions.isEmpty ? nil : message.mentions
        saved.receipts = message.receipts.isEmpty ? nil : message.receipts
        saved.linkPreview = message.linkPreview
        // A file still going up is not kept: it would come back with no way to finish.
        if message.attachments.contains(where: { $0.state == .uploading }) { return nil }
        saved.attachments = message.attachments.isEmpty ? nil : message.attachments.map {
            ArchivedAttachment(pointer: $0.pointer, deleteToken: $0.deleteToken, state: $0.state == .expired ? .expired : nil)
        }
        return saved
    }

    /// A saved group chat, as a chat.
    static func groupChat(_ saved: ArchivedGroupChat) -> Chat {
        let state = saved.record.state
        let names = Dictionary(uniqueKeysWithValues: state.members.map { ($0.accountID, $0) })
        var chat = Chat(id: saved.id, kind: .group(members: [], memberCount: state.members.count), title: state.title,
                        tone: .pine, preview: saved.preview, time: saved.time, unread: saved.unread,
                        pinned: saved.pinned ?? false, muted: saved.muted ?? false,
                        disappearing: DisappearingTimer(seconds: state.timer),
                        messages: saved.messages.map { Self.message($0, names: names) })
        chat.groupID = state.id
        chat.removed = saved.removed ?? false
        chat.draft = saved.draft ?? ""
        chat.mutedUntil = saved.mutedUntil
        chat.markedUnread = saved.markedUnread ?? false
        chat.hidden = saved.hidden ?? false
        return chat
    }

    private static func archived(_ chat: Chat) -> ArchivedChat? {
        guard let contact = chat.contact, let accountID = contact.accountID else { return nil }
        return ArchivedChat(
            id: chat.id, accountID: accountID,
            person: ArchivedPerson(name: contact.name, tone: contact.tone, age: contact.age,
                                   nickname: contact.nickname.isEmpty ? nil : contact.nickname),
            preview: chat.preview, time: chat.time, unread: chat.unread,
            pinned: chat.pinned, muted: chat.muted, disappearing: chat.disappearing.stored,
            verified: contact.verified, safetyNumberChanged: contact.safetyNumberChanged, keySince: contact.keySince,
            messages: chat.messages.compactMap(Self.saved), draft: chat.draft.isEmpty ? nil : chat.draft,
            mutedUntil: chat.mutedUntil, markedUnread: chat.markedUnread ? true : nil, notes: chat.isNotes ? true : nil)
    }

    private static func request(_ saved: ArchivedRequest) -> MessageRequest {
        MessageRequest(accountID: saved.accountID, id: saved.id, name: saved.person.name, tone: saved.person.tone,
                       age: saved.person.age, time: saved.time, preview: saved.firstMessage,
                       firstMessage: saved.firstMessage,
                       group: saved.groupState.map { .init(memberCount: $0.members.count, invitedBy: $0.member(saved.accountID)?.name ?? "A contact") },
                       groupState: saved.groupState)
    }

    private static func archived(_ request: MessageRequest) -> ArchivedRequest? {
        guard let accountID = request.accountID else { return nil }
        return ArchivedRequest(id: request.id, accountID: accountID,
                               person: ArchivedPerson(name: request.name, tone: request.tone, age: request.age),
                               time: request.time, firstMessage: request.firstMessage, groupState: request.groupState)
    }

    // MARK: Account

    func finishOnboarding() {
        saveProfile()
        // "By continuing you agree" was on the welcome screen: what was current then is what they accepted.
        if let legal = remoteConfig?.legal {
            defaults.set(legal.privacyVersion, forKey: Key.acceptedPrivacy)
            defaults.set(legal.termsVersion, forKey: Key.acceptedTerms)
        }
        defaults.set(true, forKey: Key.onboarded)
        phase = .main
        AppLog.info("account", "Setup finished")
        // Alerts and rings go to the token the server holds for this sign-in. After a restore or a link that may be another
        // device's, so this one's are always sent again.
        defaults.removeObject(forKey: Key.pushUploaded)
        defaults.removeObject(forKey: Key.voipUploaded)
        startPush()
    }

    func signOut() {
        AppLog.info("account", "Signed out")
        defaults.removeObject(forKey: Key.pushUploaded)
        defaults.removeObject(forKey: Key.voipUploaded)
        TempFiles.clearAll()
        clearSignInTrouble()
        waiting = [:]
        defaults.removeObject(forKey: Key.restorePending)
        defaults.removeObject(forKey: Key.onboarded)
        chats = []
        requests = []
        calls = []
        devices = []
        phase = .signedOut
    }

    func startOver(restore: Bool = false, link: Bool = false) {
        AppLog.info("account", "Started over")
        opensRestore = restore
        opensLink = link
        load()
        phase = .onboarding
    }

    /// Picks a new handle on this device only. Used before registration.
    func resetHandle() {
        profile.handle = Handle.generate(displayName: profile.displayName)
    }

    /// Registers the handle, choosing another if someone already has it.
    func claimHandle() async throws {
        // A key left on this device belongs to the account it was made for, never to a new one.
        let before = accounts.accountID
        defer {
            if accounts.accountID != before {
                recovery.forgetKey()
                // A different account is on this device now, so an earlier restore has nothing left to protect.
                defaults.removeObject(forKey: Key.restorePending)
            }
        }
        for attempt in 1...3 {
            do {
                return try await claimReplacingAnEndedAccount(profile.handle)
            } catch AccountError.handleTaken where attempt < 3 {
                resetHandle()
            } catch AccountError.deviceBanned {
                // Not a handle problem: the whole device is refused. The person is told why on a screen of its own.
                deviceBlocked = true
                throw AccountError.deviceBanned
            }
        }
    }

    /// The saved sign-in can outlive deleting the app. During setup, with no chats here, a refused one is replaced when the
    /// server says it was ended on purpose, or has no recovery record for any key on this device.
    private func claimReplacingAnEndedAccount(_ handle: String) async throws {
        do {
            try await accounts.claim(handle: handle)
        } catch let error as AccountError where error == .signedOut || error == .unauthorized {
            guard phase == .onboarding, chats.isEmpty, requests.isEmpty, contacts.isEmpty else {
                signInWasRefused(error)
                throw error
            }
            if error == .unauthorized {
                let gone: Bool
                do { gone = try await recovery.hasNoRecord() } catch { throw AccountError.unreachable }
                guard gone else { throw error }
            }
            accounts.forget()
            try await accounts.claim(handle: handle)
        }
    }

    /// The old handle stays until the server has the new one.
    func replaceHandle() async throws {
        let handle = Handle.generate(displayName: profile.displayName)
        do {
            try await accounts.claim(handle: handle)
        } catch let error as AccountError where error == .signedOut || error == .unauthorized {
            signInWasRefused(error)
            throw error
        }
        profile.handle = handle
        AppLog.info("account", "Handle reset")
    }

    /// Deletes the account from the server and everything on this phone, then starts setup again.
    func resetAccount() async throws {
        // Nothing is removed until the server has accepted this device's sign-in, and only the main device may delete.
        guard !isLinkedDevice else { throw AccountError.server(403) }
        do {
            try await accounts.checkSignIn()
        } catch AccountError.signedOut {
            // Signed out on purpose: the account may live on elsewhere, so nothing on the server is touched.
            if phase == .main {
                let waitingOnRestore = defaults.bool(forKey: Key.restorePending)
                signInWasRefused(.signedOut)
                // While a restore is unfinished nothing is erased, so the person has to be told nothing was deleted.
                if waitingOnRestore { throw AccountError.unauthorized }
                return
            }
            accounts.forget()
            recovery.forgetKey()
        } catch AccountError.unauthorized {
            signInWasRefused(.unauthorized)
            throw AccountError.unauthorized
        }
        // Files we put in storage come out first, while this phone still has their delete secrets.
        await removeAllOwnFiles()
        await backups.delete()
        await removeBackupUnderEarlierWords()
        // The record goes in the same step as the account, so if this fails the words still work.
        do {
            try await accounts.deleteAccount(removing: recovery.recordReferences)
        } catch {
            // The backup is made again at the next chance.
            lastBackupAt = nil
            lastBackupDigest = nil
            throw error
        }
        await recovery.delete()
        avatars.clear()
        imageCache = [:]
        photoVersion += 1
        defaults.removeObject(forKey: Key.lastBackup)
        lastBackupAt = nil
        lastBackup = "Never"
        backupsOn = false
        ChatAppearance.shared.reset()
        SupportDesk.shared.reset()
        messenger.reset()
        archive.clear()
        for key in [Key.onboarded, Key.profile] { defaults.removeObject(forKey: key) }
        let name = NameGenerator.suggest()
        profile = Profile(displayName: name, handle: Handle.generate(displayName: name))
        load()
        phase = .onboarding
    }

    // MARK: Chats

    func chat(_ id: Chat.ID) -> Chat? { chats.first { $0.id == id } }

    func update(_ id: Chat.ID, _ change: (inout Chat) -> Void) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        let before = (pinned: chats[index].pinned, muted: chats[index].muted, mutedUntil: chats[index].mutedUntil,
                      nickname: chats[index].contact?.nickname)
        change(&chats[index])
        // Pinning, muting and a nickname follow the person to their other devices.
        let chat = chats[index]
        guard let reference = chat.contact?.accountID ?? chat.groupID else { return }
        if chat.pinned != before.pinned { notePreference("pin:\(reference)", chat.pinned ? "1" : "0") }
        if chat.muted != before.muted || chat.mutedUntil != before.mutedUntil {
            // "1" muted with no end, "t" and a time for a timed mute, "0" not muted.
            let value = chat.muted ? (chat.mutedUntil.map { "t\(Int($0.timeIntervalSince1970))" } ?? "1") : "0"
            notePreference("mute:\(reference)", value)
        }
        if chat.contact != nil, chat.contact?.nickname != before.nickname { notePreference("nick:\(reference)", chat.contact?.nickname ?? "") }
    }

    /// The person's own notes: a chat with no one else in it, kept on this phone. Made the first time it is opened.
    func openNotes() -> Chat.ID? {
        healNotesChat()
        if let existing = chats.first(where: \.isNotes) { return existing.id }
        guard let me = myAccountID else { return nil }
        let contact = Contact(accountID: me, name: "My Notes", tone: .pine)
        var notes = Chat(kind: .direct(contact), title: "My Notes", tone: .pine)
        notes.isNotes = true
        chats.insert(notes, at: 0)
        return notes.id
    }

    /// The people in a group who can be named in a message: everyone but this person and anyone blocked. `name` is what the group
    /// calls them, and is what goes into the message (everyone reads it). `label` is what this person calls them, a nickname
    /// that stays private, shown only in the list to pick from.
    func mentionCandidates(in chat: Chat) -> [(id: String, name: String, label: String)] {
        guard let groupID = chat.groupID, let state = groups[groupID]?.state, let me = myAccountID else { return [] }
        return state.members.filter { $0.accountID != me && !isBlocked($0.accountID) }.map { person in
            let known = chats.first(where: { $0.contact?.accountID == person.accountID && $0.groupID == nil })?.shownName
            return (person.accountID, person.name, known ?? person.name)
        }.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    /// Mutes a chat for a while, or until it is turned off.
    func mute(_ id: Chat.ID, for length: MuteLength) {
        update(id) { chat in
            chat.muted = true
            chat.mutedUntil = length.seconds.map { now().addingTimeInterval($0) }
        }
    }

    func unmute(_ id: Chat.ID) {
        update(id) { chat in
            chat.muted = false
            chat.mutedUntil = nil
        }
    }

    /// A timed mute whose time has come ends by itself.
    private func unmuteExpired() {
        let current = now()
        for chat in chats where chat.muted {
            if let until = chat.mutedUntil, until <= current { unmute(chat.id) }
        }
    }

    /// Marks a chat unread (a dot on its row, though nothing new came) or read again.
    func setMarkedUnread(_ id: Chat.ID, _ unread: Bool) {
        update(id) { chat in
            if unread { chat.markedUnread = true } else { chat.markedUnread = false; chat.unread = 0 }
        }
    }

    /// Whether a chat shows as unread on its row: new messages, or marked so by hand.
    func showsUnread(_ chat: Chat) -> Bool { chat.unread > 0 || chat.markedUnread }

    /// Keeps what was typed in a chat and not sent, so it is there when the person comes back.
    func setDraft(_ text: String, for id: Chat.ID) {
        guard let current = chat(id)?.draft, current != text else { return }
        update(id) { $0.draft = text }
    }

    func updateContact(in id: Chat.ID, _ change: (inout Contact) -> Void) {
        update(id) { chat in
            guard var contact = chat.contact else { return }
            change(&contact)
            chat.kind = .direct(contact)
        }
    }

    /// Pinned chats stay on top.
    /// The number on the Chats tab: unread messages in chats that are not muted, and message requests waiting.
    var unreadChatsCount: Int {
        chats.filter { !$0.muted }.reduce(0) { $0 + $1.unread } + requests.count
    }

    /// The chat list: pinned chats first, then the rest, each with the most recent activity on top. Chats with the same time
    /// (or none yet) keep the order they have.
    var sortedChats: [Chat] { Self.byRecentActivity(chats) }

    /// Pinned chats first, then the rest, each with the most recent activity on top.
    static func byRecentActivity(_ chats: [Chat]) -> [Chat] {
        func byActivity(_ list: [Chat]) -> [Chat] {
            list.enumerated().sorted { a, b in
                let x = a.element.lastActivity, y = b.element.lastActivity
                return x != y ? x > y : a.offset < b.offset
            }.map(\.element)
        }
        // A group the person deleted from the list stays out of it until someone writes in it.
        let shown = chats.filter { !$0.hidden }
        return byActivity(shown.filter(\.pinned)) + byActivity(shown.filter { !$0.pinned })
    }

    func send(_ text: String, to id: Chat.ID, replyingTo replied: Message.ID? = nil, preview: LinkPreview? = nil,
              mentions: [Mention] = []) {
        // The composer stops this earlier; this is the last check.
        guard Limits.fits(text) else {
            AppLog.error("chat", "A message over the size limit was not sent")
            return
        }
        if let groupID = chat(id)?.groupID {
            sendGroupMessage(text, to: id, groupID: groupID, replyingTo: replied, preview: preview, mentions: mentions)
            return
        }
        let time = Date().formatted(date: .omitted, time: .shortened)
        let live = messenger.isLive
        let notes = chat(id)?.isNotes == true
        var message = Message(body: .text(text), outgoing: true, time: time, status: live && !notes ? .sending : .sent)
        message.linkPreview = usable(preview, in: text)
        // A reply carries a short copy of what it answers, so the other phone can show it.
        var quoted: (id: String, text: String, mine: Bool)?
        if let replied, let chat = chat(id), let original = chat.messages.first(where: { $0.id == replied }),
           case .text(let originalText) = original.body {
            let excerpt = String(originalText.prefix(Self.quoteLength))
            message.quote = Message.Quote(author: original.outgoing ? "You" : chat.shownName, text: excerpt, id: original.id)
            quoted = (replied.uuidString, excerpt, original.outgoing)
        }
        message.expiresIn = chat(id)?.disappearing.seconds
        message.sentAt = now()
        // Its clock starts when it is sent; without a server that is now.
        if !live { startClock(&message) }
        update(id) { chat in
            chat.messages.append(message)
            reviewGate.noteMessage(now())
            chat.preview = text
            chat.time = time
        }
        // Notes are for the person alone: nothing is sent anywhere.
        guard live, !notes, let accountID = chat(id)?.contact?.accountID else { return }
        Task {
            do {
                try await messenger.send(Payload(kind: .text, text: text, id: message.id.uuidString,
                                                 quoteID: quoted?.id, quoteText: quoted?.text, quoteMine: quoted?.mine,
                                                 expires: message.expiresIn, linkPreview: message.linkPreview), to: accountID)
                AppLog.info("chat", "Message sent")
                setStatus(.sent, of: message.id, in: id)
            } catch {
                AppLog.error("chat", "Message not sent: \(error)")
                if waitForSignIn(error, message.id) { return }
                update(id) { chat in
                    guard let index = chat.messages.firstIndex(where: { $0.id == message.id }) else { return }
                    chat.messages[index].status = .failed
                    reviewGate.noteProblem(now())
                }
                if case AccountError.safetyNumberChanged = error { flagSafetyNumberChanged(in: id) }
            }
        }
    }

    // MARK: Messages that never arrived

    /// The server holds a message for someone who is away for 45 days. A day past that, it will never arrive.
    static let deliveryWindow: TimeInterval = 46 * 86_400

    /// Sent more than 45 days ago and never confirmed as delivered: the server has let it go.
    func neverArrived(_ message: Message) -> Bool {
        guard message.outgoing, case .text = message.body, message.status == .sent, let sent = message.sentAt else { return false }
        return now().timeIntervalSince(sent) > Self.deliveryWindow
    }

    /// A message that didn't go, or that the server has let go of: offer to send it again.
    func needsResend(_ message: Message) -> Bool {
        message.outgoing && (message.status == .failed && message.body != .deleted || neverArrived(message))
    }

    /// Sends the same message again, to the person or to the members who haven't confirmed it. It keeps its identity, so
    /// someone who did get it shows it once, and the 45 days start over.
    func resend(_ messageID: Message.ID, in chatID: Chat.ID) {
        guard messenger.isLive, let chat = chat(chatID), let message = chat.messages.first(where: { $0.id == messageID }),
              case .text(let text) = message.body, needsResend(message) else { return }
        update(chatID) { chat in
            guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
            chat.messages[index].status = .sending
            chat.messages[index].sentAt = now()
        }
        var payload = Payload(kind: .text, text: text, id: messageID.uuidString, expires: message.expiresIn)
        // Its files are already in storage: without their pointers only the words would go.
        if !message.attachments.isEmpty { payload.attachments = message.attachments.map(\.pointer) }
        if let groupID = chat.groupID, let state = groups[groupID]?.state, let me = myAccountID {
            payload.group = state.reference
            let missing = state.members.filter {
                $0.accountID != me && !isBlocked($0.accountID) && (message.receipts[$0.accountID]?.rank ?? 0) < MessageStatus.delivered.rank
            }
            for member in missing {
                Task {
                    var outcome: MessageStatus = .sent
                    do { try await messenger.send(payload, to: member.accountID, spread: Self.groupSpread, deliveryKey: member.deliveryKey) }
                    catch {
                        if waitForSignIn(error, messageID, member: member.accountID) { return }
                        outcome = .failed
                    }
                    recordReceipt(outcome, from: member.accountID, messageID: messageID, in: chatID)
                }
            }
            return
        }
        guard let accountID = chat.contact?.accountID else { return }
        Task {
            do {
                try await messenger.send(payload, to: accountID)
                setStatus(.sent, of: messageID, in: chatID)
            } catch {
                if waitForSignIn(error, messageID) { return }
                update(chatID) { chat in
                    guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
                    chat.messages[index].status = .failed
                    reviewGate.noteProblem(now())
                }
            }
        }
    }

    /// Moves a message forward only: sending, sent, delivered, read.
    private func setStatus(_ status: MessageStatus, of messageID: Message.ID, in chatID: Chat.ID) {
        update(chatID) { chat in
            guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
            chat.messages[index].status = chat.messages[index].status.advanced(to: status)
            if chat.messages[index].status.rank >= MessageStatus.sent.rank { startClock(&chat.messages[index]) }
        }
    }

    // MARK: The Share sheet

    /// Longer than the Share sheet can take. A record still "sending" after this was interrupted.
    static let shareSendLimit: TimeInterval = 15 * 60

    /// Where the Share sheet can send, as things stand.
    var shareDirectory: ShareDirectory {
        var directory = ShareDirectory(appLock: appLock, usesPIN: appLockUsesPIN, linkPreviews: linkPreviewsOn)
        directory.available = phase == .main && ban == nil
        if case .required = updateDecision { directory.available = false }
        for chat in sortedChats where !chat.removed && cannotWriteNote(in: chat) == nil {
            var destination = ShareDestination(id: chat.id, kind: .person, name: chat.shownName, tone: chat.tone,
                                               expires: chat.disappearing.seconds)
            if chat.isNotes {
                destination.kind = .notes
            } else if let groupID = chat.groupID {
                guard let state = groups[groupID]?.state else { continue }
                destination.kind = .group
                destination.group = state.reference
                destination.expires = state.timer ?? chat.disappearing.seconds
                destination.members = state.members.filter { $0.accountID != myAccountID && !isBlocked($0.accountID) }
                    .map { ShareDestination.Member(accountID: $0.accountID, deliveryKey: $0.deliveryKey) }
            } else {
                guard let accountID = chat.contact?.accountID, !isBlocked(accountID) else { continue }
                destination.accountID = accountID
            }
            directory.destinations.append(destination)
        }
        return directory
    }

    func publishShareDirectory() {
        guard !loading else { return }
        shareStore?.save(shareDirectory)
    }

    /// The duress PIN was entered in the Share sheet: finish erasing here.
    func finishShareWipe() {
        if shareStore?.wipeRequested == true { duressWipe() }
    }

    /// Adds what was sent from the Share sheet to its chats. One still being sent is left for next time.
    func collectShares() {
        ShareHandoff.clearOld()
        guard phase == .main, let store = shareStore else { return }
        for record in store.records() {
            if record.state == .sending, now().timeIntervalSince(record.at) < Self.shareSendLimit { continue }
            add(record)
            store.remove(record.id)
        }
    }

    private func add(_ record: SentShare) {
        guard let chat = chat(record.chatID), !chat.messages.contains(where: { $0.id == record.id }) else { return }
        let time = record.at.formatted(date: .omitted, time: .shortened)
        var message = Message(body: .text(record.text), outgoing: true, time: time,
                              status: record.state == .sent ? .sent : .failed)
        message.id = record.id
        message.sentAt = record.at
        message.expiresIn = record.expires
        message.linkPreview = record.preview
        message.attachments = record.files.map { file in
            var attachment = Attachment(pointer: file.pointer, state: .ready)
            attachment.deleteToken = file.deleteToken
            return attachment
        }
        if let groupID = chat.groupID, !record.members.isEmpty {
            message.receipts = record.members.mapValues { $0 ? .sent : .failed }
            message.status = Self.groupStatus(of: message, members: groups[groupID]?.state.members ?? [], me: myAccountID)
        }
        // The countdown began when it was sent, not when the app heard of it.
        if message.status != .failed, let seconds = record.expires { message.expiresAt = record.at.addingTimeInterval(seconds) }
        update(chat.id) { chat in
            let index = chat.messages.firstIndex { ($0.sentAt ?? .distantPast) > record.at } ?? chat.messages.endIndex
            if index == chat.messages.endIndex {
                chat.preview = record.files.isEmpty || !record.text.isEmpty
                    ? record.text : AttachmentPointer.summary(of: record.files.map(\.pointer))
                chat.time = time
            }
            chat.messages.insert(message, at: index)
        }
        for accountID in record.keyChanged {
            if chat.groupID == nil { flagSafetyNumberChanged(in: chat.id) } else { warnAboutMember(accountID, in: chat.id) }
        }
    }

    // MARK: Disappearing messages

    /// Starts the countdown, once.
    private func startClock(_ message: inout Message) {
        guard let seconds = message.expiresIn, message.expiresAt == nil else { return }
        message.expiresAt = now().addingTimeInterval(seconds)
    }

    /// Changes how long messages last in a chat, tells the other person, and notes it in the chat.
    func setTimer(_ timer: DisappearingTimer, for id: Chat.ID) {
        guard let chat = chat(id), chat.disappearing != timer else { return }
        if let groupID = chat.groupID {
            // In a group the timer belongs to everyone: it is a change to the group, and only if the group allows it.
            change(groupID) { $0.settingTimer(timer.seconds) }
            return
        }
        update(id) { chat in
            chat.disappearing = timer
            chat.messages.append(Message.notice(Self.timerNotice(timer, by: "You")))
        }
        AppLog.info("chat", "Disappearing messages set to \(timer.stored)")
        guard messenger.isLive, let accountID = chat.contact?.accountID else { return }
        Task { try? await messenger.send(Payload(kind: .timer, expires: timer.seconds ?? 0), to: accountID) }
    }

    static func timerNotice(_ timer: DisappearingTimer, by name: String) -> String {
        timer == .off ? "\(name) turned off disappearing messages"
                      : "\(name) set disappearing messages to \(timer.label)"
    }

    /// Takes the other person's setting into the chat if it differs, with a note.
    private func follow(_ timer: DisappearingTimer, in index: Int) {
        guard timer != chats[index].disappearing else { return }
        chats[index].disappearing = timer
        chats[index].messages.append(Message.notice(Self.timerNotice(timer, by: chats[index].shownName)))
    }

    /// About once a day, shows the server this account's own handle. When the server's handle secret has been changed, this is how
    /// the stored fingerprint moves to the new one. It changes nothing the person can see.
    private func refreshHandleIfDue() {
        guard phase == .main, messenger.isLive, now().timeIntervalSince(lastHandleRefresh) > 86_400 else { return }
        lastHandleRefresh = now()
        defaults.set(lastHandleRefresh, forKey: "handleRefreshedAt")
        let handle = profile.handle
        Task { await accounts.refreshHandle(handle) }
    }

    /// Removes the messages whose time is up. Called every second while the app is open.
    func removeExpired() {
        unmuteExpired()
        refreshHandleIfDue()
        refreshDevicesIfDue()
        runFileDeletes()
        backUpIfDue()
        retryNewWordsIfDue()
        refreshRecordMonthly()
        if defaults.bool(forKey: Key.announceKey) { Task { await announceDeliveryKey() } }
        checkTransparencyIfDue()
        recheckKeysIfDue()
        let current = now()
        func expired(_ message: Message) -> Bool { (message.expiresAt ?? .distantFuture) <= current }
        guard chats.contains(where: { $0.messages.contains(where: expired) }) else { return }
        for index in chats.indices where chats[index].messages.contains(where: expired) {
            forgetFiles(in: chats[index].messages.filter(expired))
            chats[index].messages.removeAll(where: expired)
            chats[index].preview = chats[index].messages.reversed().compactMap { message -> String? in
                if case .text(let text) = message.body { return text }
                return nil
            }.first ?? ""
        }
        AppLog.info("chat", "Disappearing messages removed")
    }

    // MARK: Receipts

    /// People who have sent us messages this round, so one notice covers them all.
    @ObservationIgnored private var toConfirm: [String: (delivered: [String], read: [String])] = [:]

    private func sendReceipt(_ kind: Payload.Kind, ids: [String], to accountID: String) {
        guard messenger.isLive, !ids.isEmpty, !isBlocked(accountID) else { return }
        AppLog.info("chat", "Sent a \(kind.rawValue) notice for \(ids.count) message\(ids.count == 1 ? "" : "s"), app \(appIsActive ? "in front" : "away")")
        // For a fellow group member who is not a contact, the key from the group, so the server isn't told who is writing.
        let key = memberKey(for: accountID)
        Task { try? await messenger.send(Payload(kind: kind, ids: ids), to: accountID, spread: 0, deliveryKey: key) }
    }

    /// Sends the "delivered" and "read" notices gathered while processing the inbox.
    private func flushReceipts() {
        let batch = toConfirm
        toConfirm = [:]
        // What the notification extension already said "delivered" for isn't said again.
        let already = Set(receiptedStore?.load() ?? [])
        for (accountID, ids) in batch {
            sendReceipt(.delivered, ids: ids.delivered.filter { !already.contains($0) }, to: accountID)
            if readReceipts { sendReceipt(.read, ids: ids.read, to: accountID) }
        }
    }

    /// The person has the chat open: what is in it counts as read.
    func markRead(_ chatID: Chat.ID) {
        if let chat = chat(chatID), chat.groupID != nil { markGroupRead(chatID); return }
        guard let chat = chat(chatID), let accountID = chat.contact?.accountID else { return }
        var ids: [String] = []
        update(chatID) { chat in
            for index in chat.messages.indices where !chat.messages[index].outgoing {
                // Seen now, so its countdown starts.
                startClock(&chat.messages[index])
                if chat.messages[index].status != .read, case .text = chat.messages[index].body {
                    ids.append(chat.messages[index].id.uuidString)
                    chat.messages[index].status = .read
                }
            }
        }
        // Turned off: they are marked read here, and nothing is sent.
        if readReceipts { sendReceipt(.read, ids: ids, to: accountID) }
        // Whatever the setting, the person's other devices are told these are read, so the same chat is not "new" there.
        if !ids.isEmpty, messenger.isLive {
            Task { await messenger.syncToOtherDevices(Payload(kind: .read, ids: ids, synced: true, syncedTo: accountID)) }
        }
    }

    // MARK: Messages from the server

    /// Asks someone to chat. Their reply decides whether a chat starts.
    func sendRequest(to person: HandleLookup, handle: String, text: String) async throws {
        guard let accountID = person.accountID else { throw AccountError.noAccount }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AccountError.emptyMessage }
        guard Limits.fits(text) else { throw AccountError.messageTooLong }
        // The server's signed statement of how old our account is, so they can see it before deciding.
        let proof = await messenger.ageProof()
        // Adding someone again after deleting their chat starts fresh, if their key was never confirmed.
        messenger.startFreshIfDeleted(accountID)
        try await messenger.send(Payload(kind: .request, name: profile.displayName, text: text, ageProof: proof,
                                         peer: SyncPeer(name: person.name, handle: handle)), to: accountID)
        pending[accountID] = ArchivedPerson(name: person.name, tone: person.tone, age: person.age,
                                            handle: handle, requestedAt: Date(), message: text)
        AppLog.info("chat", "Request sent")
    }

    // MARK: Messages that could not be opened

    /// The least time between two "send it again" rounds with the same person, so two phones that cannot agree never loop.
    static let retryCooldown: TimeInterval = 600
    /// How many unconfirmed messages are sent again, and how far back.
    static let retryLimit = 20
    static let retryWindow: TimeInterval = 24 * 3600

    @ObservationIgnored private var lastAskedToResend: [String: Date] = [:]
    @ObservationIgnored private var lastAnsweredResend: [String: Date] = [:]

    /// A message from this contact arrived and could not be opened. Start a fresh conversation with them and ask them to send
    /// it again. Their request arrives as a normal first message, which also makes the new conversation on their side.
    private func askForResend(from accountID: String, device: UInt32?) {
        // Only for people we chat with. A stranger's first request that can't be opened gets nothing.
        guard let index = chats.firstIndex(where: { $0.contact?.accountID == accountID && $0.groupID == nil && !$0.removed }) else { return }
        if let last = lastAskedToResend[accountID], now().timeIntervalSince(last) < Self.retryCooldown { return }
        lastAskedToResend[accountID] = now()
        noteUnopened(at: index)
        AppLog.info("chat", "Asked a contact to send a message again")
        Task {
            messenger.resetSession(with: accountID, device: device)
            try? await messenger.send(Payload(kind: .retryRequest), to: accountID)
        }
    }

    /// A first message from this contact repeated a first-message key already seen, and had never been read, so it was
    /// refused. It may have been a real one (a photo, say, which is not sent again), so the chat says so and they are asked
    /// to send it again. The conversation is left as it is. (How often a sender can cause this is limited where the message
    /// is read.)
    private func askAgainAfterRefusal(from accountID: String) {
        guard let index = chats.firstIndex(where: { $0.contact?.accountID == accountID && $0.groupID == nil && !$0.removed }),
              !isBlocked(accountID) else { return }
        noteUnopened(at: index)
        Task { try? await messenger.send(Payload(kind: .retryRequest), to: accountID) }
    }

    private func noteUnopened(at index: Int) {
        chats[index].messages.append(Message.notice("A message from \(chats[index].shownName) couldn't be opened. They've been asked to send it again."))
        persist()
    }

    /// A contact could not open something we sent and has started a fresh conversation. Send again what they have not confirmed.
    private func answerRetryRequest(from accountID: String, device: UInt32?) {
        guard messenger.isLive,
              let chat = chats.first(where: { $0.contact?.accountID == accountID && $0.groupID == nil && !$0.removed && !$0.isNotes }),
              !isBlocked(accountID) else { return }
        if let last = lastAnsweredResend[accountID], now().timeIntervalSince(last) < Self.retryCooldown { return }
        lastAnsweredResend[accountID] = now()
        let cutoff = now().addingTimeInterval(-Self.retryWindow)
        // Plain text only for now; the same identity goes out again, so one that did arrive shows once.
        let again = chat.messages.filter { $0.outgoing && $0.status == .sent && ($0.sentAt ?? .distantPast) >= cutoff }
            .suffix(Self.retryLimit)
        AppLog.info("chat", "Sending \(again.count) message(s) again at a contact's request")
        Task {
            // Starting over on our side too: they may have refused the unfinished conversation we are still in, and
            // sending more of it would be refused again.
            messenger.resetSession(with: accountID, device: device)
            for message in again {
                guard case .text(let text) = message.body else { continue }
                let payload = Payload(kind: .text, text: text, id: message.id.uuidString, expires: message.expiresIn)
                do { try await messenger.send(payload, to: accountID) } catch { break }
            }
        }
    }

    /// The one-to-one chat with this account, if there is one. A removed chat, a group and My Notes don't count.
    func existingChat(for accountID: String?) -> Chat? {
        guard let accountID else { return nil }
        return chats.first { $0.contact?.accountID == accountID && $0.groupID == nil && !$0.removed && !$0.isNotes }
    }

    /// A request we sent that has not been answered.
    struct SentRequest: Identifiable, Equatable {
        var id: String
        var handle: String
        var name: String
        var tone: AvatarTone
        var time: String
        var sentAt: Date
        var message: String
    }


    /// Newest first.
    var sentRequests: [SentRequest] {
        pending.compactMap { id, person -> (Date, SentRequest)? in
            guard let handle = person.handle else { return nil }
            let date = person.requestedAt ?? .distantPast
            return (date, SentRequest(id: id, handle: handle, name: person.name, tone: person.tone,
                                      time: date.formatted(date: .omitted, time: .shortened),
                                      sentAt: date, message: person.message ?? ""))
        }
        .sorted { $0.0 > $1.0 }
        .map(\.1)
    }

    /// Forget a request we sent. If they accept later, nothing opens here.
    func cancelRequest(_ id: String) {
        pending[id] = nil
        AppLog.info("chat", "Sent request removed")
    }

    @ObservationIgnored private var callInbox: Task<Void, Never>?

    /// The other person wants to switch the call to video while this phone's screen is not on the call (the phone is
    /// locked, or another app is in front): a banner says so, and tapping it opens the call.
    func videoRequestAlert(from name: String) {
        guard !appIsActive else { return }
        let content = UNMutableNotificationContent()
        content.title = name.isEmpty ? "WireDog Messenger" : name
        content.body = "Wants to switch the call to video. Tap to open."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "video-request", content: content, trigger: nil)) { _ in }
    }

    /// The other person took their video request back: its alert, if one is still showing, goes too.
    func videoRequestCancelled() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["video-request"])
    }

    /// While a call is ringing or running, messages are collected every second whatever the screen is doing (locked, or
    /// another app in front): the other side's hang-up and its video request arrive that way. Not tied to any view, since
    /// a ring can launch the app with no screen at all.
    func setCallInbox(_ needed: Bool) {
        if needed {
            guard callInbox == nil else { return }
            AppLog.info("call", "Collecting messages for the call")
            callInbox = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    await self?.checkInbox()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else {
            callInbox?.cancel()
            callInbox = nil
        }
    }

    /// Checks for new messages every few seconds while the app is open.
    func runInbox() async {
        guard messenger.isLive else { return }
        Task { await messenger.maintainKeys() }
        // Messages arrive the moment the server says so. Checking now and then as well covers
        // a dropped connection, and keeps things working against a server without one.
        let live = Task { @MainActor in
            for await _ in messenger.wakeups() { await checkInbox() }
        }
        let backstop = Task { @MainActor in
            while !Task.isCancelled {
                await checkInbox()
                let seconds = messenger.socketConnected ? 15.0 : (openChatID == nil ? 3.0 : 1.0)
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
        await withTaskCancellationHandler {
            await live.value
            await backstop.value
        } onCancel: {
            live.cancel()
            backstop.cancel()
        }
    }

    /// Shows what the notification extension already read while the app was closed, at once and without the network.
    /// Called as the app opens, so a message you were alerted about is there on the first screen.
    func applyWaiting() {
        guard phase == .main, messenger.isLive else { return }
        collectShares()
        let items = messenger.takeWaiting()
        guard !items.isEmpty else { return }
        // These were read by the notification extension, so the push has already told the person about them (the alert
        // they may have just tapped). The app must not announce them a second time with a banner of its own.
        quietBanners = true
        for item in items { receive(item) }
        quietBanners = false
        flushReceipts()
    }

    func checkInbox() async {
        guard !isChecking, !transferInProgress, !replacingSignIn else { return }
        // While sign-in is refused, the pauses between tries grow.
        guard !signInRefused || now() >= nextSignInTry else { return }
        isChecking = true
        defer { isChecking = false }
        let attempts = restoreAttempts
        do {
            let incoming = try await messenger.receive()
            collectShares()
            signInWorked(since: attempts)
            inboxFailing = false
            refreshTransparency()
            // What was waiting since the app was last in front already had its alert, from the push. Only what arrives while
            // the app is open gets the app's own banner (see `alertInApp`).
            quietBanners = catchingUp
            catchingUp = false
            for item in incoming { receive(item) }
            quietBanners = false
            flushReceipts()
            // Each new conversation uses up keys, so look again after messages arrive.
            if !incoming.isEmpty { Task { await messenger.maintainKeys() } }
        } catch is CancellationError {
            return
        } catch let error as AccountError where error == .signedOut || error == .unauthorized {
            signInWasRefused(error)
        } catch AccountError.server(403) {
            // Banned or suspended: ask why, so the person is told.
            await refreshStanding()
        } catch {
            // One line when it starts failing, not one every few seconds.
            if !inboxFailing {
                AppLog.error("messages", "Couldn't check for messages: \(error)")
                reviewGate.noteProblem(now())
            }
            inboxFailing = true
        }
    }

    /// Tells the other person we are typing. At most once every few seconds.
    func userIsTyping(in id: Chat.ID) {
        if let chat = chat(id), chat.groupID != nil { tellGroupTyping(.typing, in: chat); return }
        guard typingIndicators, messenger.isLive, let accountID = chat(id)?.contact?.accountID else { return }
        if let last = lastTypingSent[id], Date().timeIntervalSince(last) < 5 { return }
        lastTypingSent[id] = Date()
        Task { try? await messenger.send(Payload(kind: .typing, at: Date().timeIntervalSince1970), to: accountID) }
    }

    /// The draft was cleared without sending, so the typing bubble can go.
    func userStoppedTyping(in id: Chat.ID) {
        if let chat = chat(id), chat.groupID != nil { tellGroupTyping(.typingStopped, in: chat); return }
        guard typingIndicators, messenger.isLive, lastTypingSent[id] != nil,
              let accountID = chat(id)?.contact?.accountID else { return }
        lastTypingSent[id] = nil
        Task { try? await messenger.send(Payload(kind: .typingStopped), to: accountID) }
    }

    /// The time shown on a message that came in: when the sender sent it, but never later than when it arrived (their clock
    /// may be wrong). A message with no send time, from an older app, shows its arrival. One sent on an earlier day also names
    /// the day. The message is still placed by when it arrived, and edits and deletes are still counted from then.
    static func timeLabel(sent: Double?, arrival: Date = Date()) -> String {
        let arrived = arrival.formatted(date: .omitted, time: .shortened)
        guard let sent, sent.isFinite, sent > 0 else { return arrived }
        let when = Date(timeIntervalSince1970: sent)
        guard when < arrival else { return arrived }
        if Calendar.current.isDate(when, inSameDayAs: arrival) { return when.formatted(date: .omitted, time: .shortened) }
        return when.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private func receive(_ item: Incoming) {
        // Nothing from outside is used as it came: names, text, identifiers and times are checked and cleaned first.
        let item = Incoming(from: item.from, payload: Clean.payload(item.payload), device: item.device)
        let time = Self.timeLabel(sent: item.payload.kind == .text ? item.payload.at : nil)
        let text = item.payload.text ?? ""
        let from = item.from
        // A blocked account gets no answer of any kind: not a receipt, not a notice.
        guard !isBlocked(from) else {
            AppLog.info("chat", "Dropped something from a blocked account")
            return
        }
        // Something from this person's own other device: what it did, so this one shows the same.
        if from == myAccountID { receiveOwn(item); return }
        // Anything to do with a group is handled on its own.
        if receiveGroup(item, time: time) { return }
        let chatIndex = chats.firstIndex { $0.contact?.accountID == from }

        switch item.payload.kind {
        case .request:
            if let index = chatIndex {
                // They asked again after deleting their copy. Carry on the chat, and say yes.
                appendIncoming(text, at: index, time: time)
                acceptBack(from)
                AppLog.info("chat", "Request from an existing chat, accepted")
            } else if let person = pending.removeValue(forKey: from) {
                // We asked each other at the same moment. That is a yes both ways.
                openChat(from: from, name: item.payload.name ?? person.name, tone: person.tone, age: person.age,
                         firstText: text.isEmpty ? nil : text, time: time, ourRequest: person)
                acceptBack(from)
                AppLog.info("chat", "Requests crossed, chat opened")
            } else if !requests.contains(where: { $0.accountID == from }) {
                requests.insert(MessageRequest(
                    accountID: from, name: item.payload.name ?? "Someone", tone: Handle.tone(for: from),
                    // Believed only if the server's signature on it checks out, for this sender, and it is recent.
                    age: item.payload.ageProof?.verified(for: from, now: now()) ?? .unknown, time: time, preview: text.isEmpty ? "Wants to chat" : String(text.prefix(2_000)),
                    firstMessage: text.isEmpty ? "Wants to chat" : String(text.prefix(2_000))), at: 0)
                // Only the newest requests are kept, so someone who sends many cannot fill the screen or the file.
                if requests.count > 200 { requests.removeLast(requests.count - 200) }
                AppLog.info("chat", "Request received")
            }
        case .accept:
            guard let person = pending.removeValue(forKey: from) else { return }
            // They accepted: they are a contact now, so their photo is kept, and ours goes to them.
            if let photo = item.payload.avatar { storePhoto(photo, for: from) }
            sendProfilePhoto(to: from)
            if chatIndex == nil {
                // Accepting means they read it.
                openChat(from: from, name: item.payload.name ?? person.name, tone: person.tone, age: person.age,
                         firstText: nil, time: time, ourRequest: person, ourRequestStatus: .read)
                AppLog.info("chat", "Request accepted")
            }
        case .text:
            if let index = chatIndex {
                appendIncoming(text, at: index, time: time, id: item.payload.id, from: from, expires: item.payload.expires,
                               quote: incomingQuote(item.payload, in: index), files: item.payload.attachments ?? [],
                               preview: item.payload.linkPreview)
                AppLog.info("chat", "Message received")
            } else if let person = pending.removeValue(forKey: from) {
                // Their message got here before their "yes". Writing to us is a yes.
                if let id = item.payload.id { toConfirm[from, default: ([], [])].delivered.append(id) }
                openChat(from: from, name: person.name, tone: person.tone, age: person.age, firstText: text, time: time,
                         ourRequest: person)
                // Writing to us is their yes, so they know us now: our photo goes to them.
                sendProfilePhoto(to: from)
                AppLog.info("chat", "Message received before the acceptance")
            } else if let person = contacts[from] {
                // Someone we know writes after we deleted the chat: it opens again, without the old messages.
                openChat(from: from, name: person.name, tone: person.tone, age: person.age, firstText: text, time: time)
                AppLog.info("chat", "Chat reopened by a new message")
            } else {
                AppLog.info("chat", "Message from someone we don't know, dropped")
            }
        case .viewed:
            // The other person opened a view-once picture of ours. It is gone for them, and now for storage too.
            for id in item.payload.ids ?? [] {
                guard let uuid = UUID(uuidString: id),
                      let c = chats.firstIndex(where: { $0.messages.contains { $0.id == uuid && $0.outgoing } }),
                      let m = chats[c].messages.firstIndex(where: { $0.id == uuid }) else { continue }
                for a in chats[c].messages[m].attachments.indices where chats[c].messages[m].attachments[a].pointer.viewOnce == true {
                    let attachment = chats[c].messages[m].attachments[a]
                    chats[c].messages[m].attachments[a].state = .expired
                    if let service = attachmentService {
                        if let token = attachment.deleteToken { Task { try? await service.delete(id: attachment.pointer.id, token: token) } }
                        service.forget(attachment.pointer)
                    }
                }
            }
            persist()
        case .delivered, .read:
            // The other phone confirms what it has. Statuses only move forward.
            let status: MessageStatus = item.payload.kind == .read ? .read : .delivered
            AppLog.info("chat", "Got a \(item.payload.kind.rawValue) notice for \((item.payload.ids ?? []).count) message(s)")
            if let index = chatIndex {
                for id in item.payload.ids ?? [] {
                    guard let uuid = UUID(uuidString: id),
                          let m = chats[index].messages.firstIndex(where: { $0.id == uuid && $0.outgoing }) else { continue }
                    chats[index].messages[m].status = chats[index].messages[m].status.advanced(to: status)
                    startClock(&chats[index].messages[m])
                    if status == .read { scheduleFileDeletes(for: chats[index].messages[m], in: chats[index]) }
                }
            }
            // And a member of a group says it for a message of ours in the group.
            for id in item.payload.ids ?? [] { applyGroupReceipt(from: from, messageID: id, status: status) }
        case .react:
            // Their reaction replaces their last one on that message. An empty one takes it away.
            guard let index = chatIndex, let id = item.payload.id, let uuid = UUID(uuidString: id),
                  let m = chats[index].messages.firstIndex(where: { $0.id == uuid }) else { return }
            guard case .text = chats[index].messages[m].body else { return }
            chats[index].messages[m].reactions.removeAll { !$0.mine }
            let emoji = item.payload.text ?? ""
            if !emoji.isEmpty, emoji.count <= 8 {
                chats[index].messages[m].reactions.append(Message.Reaction(emoji: emoji, mine: false))
            }
        case .edit:
            // Only their own messages, only within 24 hours of when they arrived, and not more than 10 times.
            guard let index = chatIndex, let id = item.payload.id, let uuid = UUID(uuidString: id),
                  let m = chats[index].messages.firstIndex(where: { $0.id == uuid && !$0.outgoing }),
                  case .text = chats[index].messages[m].body,
                  chats[index].messages[m].editCount < Self.maxEdits,
                  withinWindow(chats[index].messages[m]),
                  !text.isEmpty, text.count <= 5000 else { return }
            chats[index].messages[m].body = .text(text)
            chats[index].messages[m].edited = true
            chats[index].messages[m].editCount += 1
            chats[index].preview = Self.lastPreview(chats[index])
            AppLog.info("chat", "A message was edited by its sender")
        case .groupInvite, .groupAccept, .groupDecline, .groupUpdate, .groupSync, .groupSnapshot:
            break
        case .devicesChanged, .preferences, .recoveryKey, .keyUpdate:
            break
        case .callOffer, .callAnswer, .callCandidates, .callEnd, .callUpdate, .callUpdateAnswer, .callState, .callInvite, .callJoin, .callPresent:
            handleCallSignal(item, from: from)
        case .identityChanged:
            if let index = chatIndex {
                flagSafetyNumberChanged(in: chats[index].id)
            } else {
                for group in chats where group.groupID.flatMap({ groups[$0]?.state.contains(from) }) == true {
                    warnAboutMember(from, in: group.id)
                }
            }
        case .undecryptable:
            askForResend(from: from, device: item.device)
        case .repeatRefused:
            askAgainAfterRefusal(from: from)
        case .retryRequest:
            answerRetryRequest(from: from, device: item.device)
        case .profile:
            // A new photo, or the old one taken away, from someone we know.
            if chatIndex != nil || contacts[from] != nil {
                if let photo = item.payload.avatar { storePhoto(photo, for: from) }
                else if item.payload.removeAvatar == true { removePhoto(for: from) }
            }
            // A new display name, as plain text on one line. Their nickname from us, if any, still wins.
            let name = (item.payload.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...40).contains(name.count), !name.contains(where: \.isNewline) else { return }
            if let index = chatIndex, case .direct(var contact) = chats[index].kind {
                contact.name = name
                chats[index].kind = .direct(contact)
                chats[index].title = name
            } else if var person = contacts[from] {
                person.name = name
                contacts[from] = person
            }
        case .delete:
            // Only the person who wrote a message can take it back, and only their own messages.
            guard let index = chatIndex else { return }
            for id in item.payload.ids ?? [] {
                guard let uuid = UUID(uuidString: id),
                      let m = chats[index].messages.firstIndex(where: { $0.id == uuid && !$0.outgoing }),
                      withinWindow(chats[index].messages[m]) else { continue }
                forgetFiles(in: [chats[index].messages[m]])
                chats[index].messages[m].body = .deleted
                chats[index].messages[m].reaction = nil
                chats[index].messages[m].quote = nil
                chats[index].messages[m].attachments = []
            }
            chats[index].preview = Self.lastPreview(chats[index])
            AppLog.info("chat", "A message was deleted by its sender")
        case .timer:
            guard let index = chatIndex else { return }
            follow(DisappearingTimer(seconds: item.payload.expires), in: index)
        case .typingStopped:
            typingExpiry[from] = nil
            if let index = chatIndex { chats[index].typing = false }
        case .typing:
            // Only a fresh notice counts: one that waited in the inbox is old news.
            guard typingIndicators, let index = chatIndex, let sent = item.payload.at,
                  abs(Date().timeIntervalSince1970 - sent) < Self.typingTolerance else { return }
            chats[index].typing = true
            let expiry = Date().addingTimeInterval(8)
            typingExpiry[from] = expiry
            Task {
                try? await Task.sleep(for: .seconds(8.2))
                // Another notice in the meantime pushes the end further out.
                guard let latest = typingExpiry[from], latest <= Date(),
                      let i = chats.firstIndex(where: { $0.contact?.accountID == from }) else { return }
                chats[i].typing = false
            }
        }
    }

    /// The first check after the app comes to the front reads what piled up meanwhile: no banners for it.
    @ObservationIgnored var catchingUp = true
    @ObservationIgnored private var quietBanners = false

    /// A message arrived while the app is open, in a chat that is not the one on screen (the chat list, another chat,
    /// Settings). The server sends no push to a phone that is connected, so the app shows the banner itself, the way a
    /// push would: nothing for a muted chat, nothing at all if alerts show no content and the app is locked beyond the
    /// plain line. The text follows the same "show previews" choice as a push.
    private func alertInApp(chat: Chat, messageID: UUID, writer: String?, text: String, files: [AttachmentPointer]) {
        guard appIsActive, phase == .main, !chat.muted else { return }
        // Counts only, no names or text.
        if quietBanners { AppLog.info("notifications", "No banner of the app's own: the push already alerted"); return }
        let preview = NotificationPreview.current
        guard preview != .none else { return }
        let content = UNMutableNotificationContent()
        content.sound = .default
        content.threadIdentifier = chat.groupID ?? chat.contact?.accountID ?? ""
        if appIsLocked {
            content.title = "WireDog Messenger"
            content.body = "New message"
        } else {
            content.title = chat.shownName
            let shown = text.isEmpty ? AttachmentPointer.summary(of: files) : String(text.prefix(NotificationContent.longestPreview))
            let line = shown.isEmpty ? "New message" : shown
            let full = writer.map { "\($0): \(line)" } ?? line
            content.body = preview == .nameOnly ? (writer.map { "\($0): New message" } ?? "New message") : full
        }
        let request = UNNotificationRequest(identifier: "in-app-\(messageID.uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if error != nil { AppLog.error("notifications", "A banner could not be shown while the app was open") }
        }
    }

    private func appendIncoming(_ text: String, at index: Int, time: String, id: String? = nil, from: String? = nil,
                                expires: Double? = nil, quote: Message.Quote? = nil, files: [AttachmentPointer] = [],
                                preview: LinkPreview? = nil) {
        guard !text.isEmpty || !files.isEmpty else { return }
        // A message sent again (because it never seemed to arrive) is not shown twice, but the sender is told it did.
        if let id, let uuid = UUID(uuidString: id), chats[index].messages.contains(where: { $0.id == uuid }) {
            if let from { toConfirm[from, default: ([], [])].delivered.append(id) }
            return
        }
        let viewing = chats[index].id == chatInView
        // The sender's own identifier, so our notices point at the right message.
        let messageID = id.flatMap { UUID(uuidString: $0) } ?? UUID()
        // The message carries the timer it was sent under. If it differs, the chat follows.
        if id != nil { follow(DisappearingTimer(seconds: expires), in: index) }
        var message = Message(id: messageID, body: .text(text), time: time, status: viewing ? .read : .delivered)
        message.quote = quote
        message.linkPreview = Clean.linkPreview(preview, in: text)
        message.attachments = files.map { Attachment(pointer: $0, state: attachmentService?.isCached($0) == true ? .ready : .waiting) }
        // When it arrived. Edits and deletes from the sender are accepted for 24 hours after this.
        message.sentAt = now()
        message.expiresIn = (expires ?? 0) > 0 ? expires : nil
        // Their countdown starts when it is seen: now if the chat is open, otherwise when it is opened.
        if viewing { startClock(&message) }
        chats[index].messages.append(message)
        reviewGate.noteMessage(now())
        chats[index].preview = text.isEmpty ? AttachmentPointer.summary(of: files) : text
        chats[index].time = time
        chats[index].unread += viewing ? 0 : 1
        chats[index].typing = false
        if !viewing { alertInApp(chat: chats[index], messageID: messageID, writer: nil, text: text, files: files) }
        if !files.isEmpty { downloadFiles(of: message.id, in: chats[index].id) }
        if let id, let from {
            toConfirm[from, default: ([], [])].delivered.append(id)
            if viewing { toConfirm[from, default: ([], [])].read.append(id) }
        }
    }

    /// `ourRequest` is the request we sent, whose message becomes the first thing in the chat.
    /// People this account has been in touch with whose chat is gone (deleted), so a new chat can be started with them
    /// again without having to look them up by handle. Never someone blocked.
    var earlierContacts: [(id: String, name: String)] {
        let withChat = Set(chats.compactMap { $0.groupID == nil && !$0.removed && !$0.isNotes ? $0.contact?.accountID : nil })
        return contacts
            .filter { UUID(uuidString: $0.key) != nil && !withChat.contains($0.key) && !isBlocked($0.key) && $0.key != myAccountID }
            .map { (id: $0.key, name: $0.value.name) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// An empty chat with someone from before. They get nothing until the first message is sent: it arrives as an ordinary
    /// message, which brings the chat back on their side too if they deleted it.
    func chatAgain(with accountID: String) -> Chat.ID? {
        if let existing = existingChat(for: accountID) { return existing.id }
        guard let person = contacts[accountID], !isBlocked(accountID) else { return nil }
        openChat(from: accountID, name: person.name, tone: person.tone, age: person.age, firstText: nil,
                 time: now().formatted(date: .omitted, time: .shortened))
        if let index = chats.firstIndex(where: { $0.contact?.accountID == accountID && $0.groupID == nil }) { chats[index].preview = "" }
        return existingChat(for: accountID)?.id
    }

    private func openChat(from accountID: String, name: String, tone: AvatarTone, age: AccountAge,
                          firstText: String?, time: String, ourRequest: ArchivedPerson? = nil,
                          ourRequestStatus: MessageStatus = .delivered) {
        let contact = Contact(accountID: accountID, name: name, tone: tone, age: age)
        contacts[accountID] = ArchivedPerson(name: name, tone: tone, age: age)

        var messages: [Message] = []
        if let sent = ourRequest?.message, !sent.isEmpty {
            let sentTime = (ourRequest?.requestedAt ?? Date()).formatted(date: .omitted, time: .shortened)
            messages.append(Message(body: .text(sent), outgoing: true, time: sentTime, status: ourRequestStatus))
        }
        if let firstText { messages.append(Message(body: .text(firstText), time: time)) }
        let last = messages.last
        var preview = "Request accepted"
        if let last, case .text(let text) = last.body { preview = text }

        chats.insert(Chat(kind: .direct(contact), title: name, tone: tone, preview: preview, time: time,
                          unread: firstText == nil ? 0 : 1, disappearing: defaultTimer, messages: messages), at: 0)
    }

    private func acceptBack(_ accountID: String) {
        guard messenger.isLive, !isBlocked(accountID) else { return }
        let name = profile.displayName
        let photo = profilePhoto
        Task {
            do {
                try await messenger.send(Payload(kind: .accept, name: name, avatar: photo), to: accountID)
            } catch {
                AppLog.error("chat", "Couldn't tell them you accepted: \(error)")
            }
        }
    }

    // MARK: Deleting messages

    /// How long after sending a message can still be deleted for everyone. The common practice.
    static let deleteForEveryoneWindow: TimeInterval = 24 * 60 * 60

    /// Only your own messages, only text that reached the server, and only for 24 hours.
    func canDeleteForEveryone(_ message: Message) -> Bool {
        guard message.outgoing, case .text = message.body, let sent = message.sentAt,
              message.status.rank >= MessageStatus.sent.rank else { return false }
        return now().timeIntervalSince(sent) < Self.deleteForEveryoneWindow
    }

    /// Removes the message from this phone only. The other person keeps theirs.
    func deleteForMe(_ messageID: Message.ID, in id: Chat.ID) {
        if let message = chat(id)?.messages.first(where: { $0.id == messageID }) { forgetFiles(in: [message]) }
        update(id) { chat in
            chat.messages.removeAll { $0.id == messageID }
            chat.preview = Self.lastPreview(chat)
        }
    }

    /// Every message in the chat, from this phone only. The chat stays, and the other person keeps their copies.
    func deleteAllMessages(in id: Chat.ID) {
        guard let chat = chat(id) else { return }
        forgetFiles(in: chat.messages)
        update(id) { chat in
            chat.messages.removeAll()
            chat.preview = ""
        }
        AppLog.info("chat", "All messages in a chat deleted here")
    }

    /// Clears the whole chat from this phone. The chat stays in the list, empty, and the other person's chat is untouched.
    func clearChat(_ id: Chat.ID) {
        deleteAllMessages(in: id)
        update(id) { chat in
            chat.time = ""
            chat.unread = 0
        }
        AppLog.info("chat", "A chat was cleared on this phone")
    }

    /// Asks the other person's app to remove it, then leaves "You deleted this message" here.
    /// If the request can't be sent, nothing is changed here either, so it never looks deleted when it isn't.
    func deleteForEveryone(_ messageID: Message.ID, in id: Chat.ID) async throws {
        guard let chat = chat(id), let message = chat.messages.first(where: { $0.id == messageID }),
              canDeleteForEveryone(message) else { return }
        if messenger.isLive, chat.contact != nil || chat.groupID != nil {
            try await tell(Payload(kind: .delete, ids: [messageID.uuidString]), in: chat)
        }
        // Our own files for it come out of storage at once, as well as off this phone.
        takeBackFiles(of: message)
        forgetFiles(in: [message])
        update(id) { chat in
            guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
            chat.messages[index].body = .deleted
            chat.messages[index].reaction = nil
            chat.messages[index].quote = nil
            chat.messages[index].attachments = []
            chat.preview = Self.lastPreview(chat)
        }
        AppLog.info("chat", "Message deleted for everyone")
    }

    /// How much of a message a reply keeps.
    static let quoteLength = 140
    /// Edits stop at 10 per message, the common limit.
    static let maxEdits = 10

    /// For a message that arrived here: still inside the 24 hours the sender has to edit or delete it.
    private func withinWindow(_ message: Message) -> Bool {
        guard let arrived = message.sentAt else { return true }
        return now().timeIntervalSince(arrived) < Self.deleteForEveryoneWindow
    }

    /// The quote in an incoming reply: who wrote the message they answered, and what it said.
    private func incomingQuote(_ payload: Payload, in index: Int) -> Message.Quote? {
        guard let text = payload.quoteText, !text.isEmpty else { return nil }
        // "Mine" is from their side: if they quoted themselves the author is them, otherwise it is us.
        return Message.Quote(author: payload.quoteMine == true ? chats[index].shownName : "You",
                             text: String(text.prefix(Self.quoteLength)), id: payload.quoteID.flatMap(UUID.init))
    }

    // MARK: Editing

    /// Your own text message, within 24 hours of sending, up to 10 times.
    func canEdit(_ message: Message) -> Bool {
        guard message.outgoing, case .text = message.body, message.editCount < Self.maxEdits else { return false }
        return canDeleteForEveryone(message)
    }

    /// Sends the new text first. Only if that works does it change here, so the two phones never disagree.
    func edit(_ messageID: Message.ID, to newText: String, in id: Chat.ID) async throws {
        let text = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Limits.fits(text) else { throw AccountError.messageTooLong }
        guard let chat = chat(id), let message = chat.messages.first(where: { $0.id == messageID }),
              canEdit(message), !text.isEmpty else { return }
        if case .text(let current) = message.body, current == text { return }
        if messenger.isLive, !chat.isNotes, chat.contact != nil || chat.groupID != nil {
            try await tell(Payload(kind: .edit, text: text, id: messageID.uuidString), in: chat)
        }
        update(id) { chat in
            guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
            chat.messages[index].body = .text(text)
            chat.messages[index].edited = true
            chat.messages[index].editCount += 1
            chat.preview = Self.lastPreview(chat)
        }
        AppLog.info("chat", "Message edited")
    }

    // MARK: Safety numbers

    /// The number to compare with this person, once their key has been seen.
    func safetyNumber(for id: Chat.ID) -> SafetyNumber? {
        guard let accountID = chat(id)?.contact?.accountID else { return nil }
        return messenger.safetyNumber(with: accountID)
    }

    /// Something shows that their key is not the one we knew: say so in the chat, once.
    private func flagSafetyNumberChanged(in id: Chat.ID) {
        guard let chat = chat(id), chat.contact?.safetyNumberChanged == false else { return }
        updateContact(in: id) {
            $0.safetyNumberChanged = true
            $0.verified = false
        }
        update(id) { $0.messages.append(Message(body: .safetyNumberChanged)) }
        AppLog.info("chat", "A safety number did not match")
    }

    /// The same warning for a member of a group, naming them: once for each member.
    func warnAboutMember(_ accountID: String, in chatID: Chat.ID) {
        if let own = existingChat(for: accountID) { flagSafetyNumberChanged(in: own.id) }
        guard let chat = chat(chatID), chat.groupID != nil,
              !chat.messages.contains(where: { $0.body == .safetyNumberChanged && $0.senderID == accountID }) else { return }
        let name = keyWarningName(accountID) ?? "Someone"
        var warning = Message(body: .safetyNumberChanged)
        warning.senderID = accountID
        warning.sender = Message.Sender(name: name, tone: Handle.tone(for: accountID))
        warning.sentAt = now()
        update(chatID) { $0.messages.append(warning) }
        AppLog.info("chat", "A group member's safety number did not match")
    }

    /// The name to put on a warning about an account.
    func keyWarningName(_ accountID: String) -> String? {
        if let chat = existingChat(for: accountID) { return chat.shownName }
        if let person = contacts[accountID] { return person.name }
        return groups.values.compactMap { $0.state.member(accountID)?.name }.first
    }

    func setVerified(_ verified: Bool, for id: Chat.ID) {
        if let accountID = chat(id)?.contact?.accountID {
            toldVerified.remove(accountID)
            // With no saved key nothing was compared, so nothing is marked.
            guard messenger.setKeyVerified(verified, for: accountID) || !verified else { return }
        }
        updateContact(in: id) {
            $0.verified = verified
            if verified { $0.safetyNumberChanged = false }
        }
        updateKeyCheckLine(id)
    }

    /// For a group member there is no chat with.
    func safetyNumber(ofAccount accountID: String) -> SafetyNumber? { messenger.safetyNumber(with: accountID) }
    func setKeyVerified(ofAccount accountID: String) { _ = messenger.setKeyVerified(true, for: accountID) }

    // MARK: The line about an unfinished check

    /// Only ever in a one-to-one chat. A request that has not been accepted is not a chat yet, so never there.
    func updateKeyCheckLine(_ id: Chat.ID) {
        // A sample chat has no account behind it: there is nothing to look up, and the screen gallery sets its own.
        guard let chat = chat(id), let accountID = chat.contact?.accountID else { return }
        guard chat.groupID == nil, !chat.removed, !chat.isNotes, chat.contact?.verified == false,
              messenger.keyCheckLine(for: accountID) else {
            keyCheckLines.remove(id)
            return
        }
        keyCheckLines.insert(id)
    }

    /// "Not now".
    func dismissKeyCheckLine(_ id: Chat.ID) {
        if let accountID = chat(id)?.contact?.accountID { messenger.dismissKeyCheckLine(for: accountID) }
        keyCheckLines.remove(id)
    }

    /// Contacts marked Verified before the mark was kept with the key.
    private func tellVerifiedKeys() {
        for chat in chats where chat.groupID == nil {
            guard let contact = chat.contact, contact.verified, let accountID = contact.accountID,
                  !toldVerified.contains(accountID), messenger.adoptEarlierVerification(of: accountID) else { continue }
            toldVerified.insert(accountID)
        }
    }

    /// After a restore or a link, "Verified" stays only where the key that came along is the one saved here.
    private func keepVerifiedOnlyWithKey(_ came: [String: Data]) {
        let saved = messenger.identityKeys()
        for chat in chats where chat.groupID == nil {
            guard let contact = chat.contact, contact.verified, let accountID = contact.accountID else { continue }
            if let key = came[accountID], saved[accountID] == key, messenger.setKeyVerified(true, for: accountID) { continue }
            updateContact(in: chat.id) { $0.verified = false }
        }
    }

    /// Asks again about first contacts, at most once a minute while the app is open.
    func recheckKeysIfDue() {
        guard phase == .main, !transferInProgress, now().timeIntervalSince(lastKeyRecheck) >= 60 else { return }
        lastKeyRecheck = now()
        tellVerifiedKeys()
        Task {
            await messenger.recheckContacts()
            refreshTransparency()
            if let open = chatInView { updateKeyCheckLine(open) }
        }
    }

    /// What the chat list shows: the last message, or that it was deleted.
    private static func lastPreview(_ chat: Chat) -> String {
        for message in chat.messages.reversed() {
            switch message.body {
            case .text(let text): return text.isEmpty ? AttachmentPointer.summary(of: message.attachments.map(\.pointer)) : text
            case .deleted: return "This message was deleted"
            default: continue
            }
        }
        return ""
    }

    /// Your reaction to a message. The same one again takes it away. Only text messages can be reacted to.
    func react(_ emoji: String, to messageID: Message.ID, in id: Chat.ID) {
        var sent = emoji
        var changed = false
        update(id) { chat in
            guard let index = chat.messages.firstIndex(where: { $0.id == messageID }),
                  case .text = chat.messages[index].body else { return }
            changed = true
            chat.messages[index].reaction = nil
            if let mine = chat.messages[index].reactions.firstIndex(where: { $0.mine }) {
                if chat.messages[index].reactions[mine].emoji == emoji {
                    chat.messages[index].reactions.remove(at: mine)
                    sent = ""
                } else {
                    chat.messages[index].reactions[mine].emoji = emoji
                }
            } else {
                chat.messages[index].reactions.append(Message.Reaction(emoji: emoji, mine: true, by: nil))
            }
        }
        guard changed, messenger.isLive, let chat = chat(id), chat.contact != nil || chat.groupID != nil else { return }
        let payload = Payload(kind: .react, text: sent, id: messageID.uuidString)
        Task { try? await tell(payload, in: chat) }
    }

    // MARK: Blocking and reporting

    func isBlocked(_ accountID: String) -> Bool { blockedPeople.contains { $0.id == accountID } }

    /// Blocks an account on this phone. Its chat and request go, and from now on anything it sends is
    /// dropped without a word: no receipt, no notice, nothing it could use to tell. The server is not told.
    func block(accountID: String, name: String, tone: AvatarTone) {
        blockedPeople.removeAll { $0.id == accountID }
        blockedPeople.insert(BlockedPerson(id: accountID, name: name, tone: tone, date: now()), at: 0)
        chats.removeAll { $0.contact?.accountID == accountID }
        requests.removeAll { $0.accountID == accountID }
        pending[accountID] = nil
        contacts[accountID] = nil
        AppLog.info("chat", "Someone was blocked")
        // A blocked person must not be able to reach this inbox without signing in, or ring: a new delivery key.
        if UUID(uuidString: accountID) != nil { changeDeliveryKey() }
    }

    /// A new delivery key, then told to everyone it matters to. At most once an hour, so leaving groups one after another
    /// does not send a burst of messages.
    func changeDeliveryKey() {
        let last = defaults.object(forKey: Key.lastKeyChange) as? Date ?? .distantPast
        guard messenger.isLive, now().timeIntervalSince(last) > 3_600 else { return }
        defaults.set(now(), forKey: Key.lastKeyChange)
        Task {
            // A moment first: what the person's other devices were just told (the block itself) goes out with the old key.
            try? await Task.sleep(for: .seconds(2))
            guard await messenger.rotateDeliveryKey() else { return }
            defaults.set(true, forKey: Key.announceKey)
            await announceDeliveryKey()
        }
    }

    /// Every message carries the sender's delivery key, so this one says nothing: it is only there to be carried. Spread
    /// over a few minutes. What is not sent now is sent the next time the app is open.
    func announceDeliveryKey() async {
        guard defaults.bool(forKey: Key.announceKey), messenger.isLive, let me = myAccountID else { return }
        defaults.set(false, forKey: Key.announceKey)
        var people = Set(chats.filter { $0.groupID == nil && !$0.removed && !$0.isNotes }.compactMap { $0.contact?.accountID })
        for record in groups.values { people.formUnion(record.state.members.map(\.accountID)) }
        people.subtract([me])
        for id in people where !isBlocked(id) {
            let key = messenger.deliveryKey(for: id) ?? memberKey(for: id)
            Task { try? await messenger.send(Payload(kind: .keyUpdate), to: id, spread: 240, deliveryKey: key) }
        }
        await messenger.syncToOtherDevices(Payload(kind: .keyUpdate))
    }

    func block(chat id: Chat.ID) {
        guard let chat = chat(id) else { return }
        block(accountID: chat.contact?.accountID ?? "sample:\(chat.shownName)", name: chat.contact?.name ?? chat.title,
              tone: chat.tone)
        chats.removeAll { $0.id == id }
    }

    func block(_ request: MessageRequest) {
        block(accountID: request.accountID ?? "sample:\(request.name)", name: request.name, tone: request.tone)
        requests.removeAll { $0.id == request.id }
    }

    /// They can write to you again, and the chat comes back, empty: blocking removed the old messages, and without the chat
    /// there would be no way to reach them again (a handle is not kept). What they sent while blocked is gone.
    func unblock(_ id: String) {
        guard let person = blockedPeople.first(where: { $0.id == id }) else { return }
        blockedPeople.removeAll { $0.id == id }
        if UUID(uuidString: id) != nil, !chats.contains(where: { $0.contact?.accountID == id }) {
            openChat(from: id, name: person.name, tone: person.tone, age: .unknown, firstText: nil,
                     time: now().formatted(date: .omitted, time: .shortened))
            if let index = chats.firstIndex(where: { $0.contact?.accountID == id }) { chats[index].preview = "Unblocked" }
        }
        AppLog.info("chat", "Someone was unblocked")
    }

    /// The last few things the other person said, oldest first, as text.
    func messagesToReport(in id: Chat.ID) -> [String] {
        guard let chat = chat(id) else { return [] }
        return Self.reportLines(chat.messages)
    }

    /// What one member of a group said in it, oldest first, as text. Nobody else's words go with the report.
    func messagesToReport(from accountID: String, in id: Chat.ID) -> [String] {
        guard let chat = chat(id) else { return [] }
        return Self.reportLines(chat.messages.filter { $0.senderID == accountID && !$0.outgoing })
    }

    private static func reportLines(_ messages: [Message]) -> [String] {
        let lines = messages.compactMap { message -> String? in
            let who = message.outgoing ? "You" : "Them"
            switch message.body {
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let media = message.attachments.isEmpty ? "" : (message.attachments.count == 1 ? "[attachment]" : "[\(message.attachments.count) attachments]")
                let body = [media, trimmed].filter { !$0.isEmpty }.joined(separator: " ")
                return body.isEmpty ? nil : "\(who): \(body)"
            case .photo: return "\(who): [photo]"
            case .voice: return "\(who): [voice note]"
            default: return nil
            }
        }
        return Array(lines.suffix(20))
    }

    /// Blocks a member of a group from the group's screen. Everything of theirs in this phone's groups goes, and from now on
    /// anything they send is dropped and nothing is sent to them. The group itself stays, and they are not told.
    func block(member accountID: String, in chatID: Chat.ID) {
        guard accountID != myAccountID, let chat = chat(chatID), let groupID = chat.groupID,
              let person = groups[groupID]?.state.member(accountID) else { return }
        block(accountID: accountID, name: person.name, tone: Handle.tone(for: accountID))
        for index in chats.indices where chats[index].groupID != nil {
            chats[index].messages.removeAll { $0.senderID == accountID }
        }
    }

    /// Tells WireDog about one member of a group. The block, if asked for, follows only once the report has gone.
    func report(member accountID: String, in chatID: Chat.ID, reason: ReportReason, note: String,
                includeMessages: Bool) async throws {
        guard let chat = chat(chatID), let groupID = chat.groupID,
              groups[groupID]?.state.contains(accountID) == true else { throw AccountError.noAccount }
        let messages = includeMessages ? messagesToReport(from: accountID, in: chatID) : []
        try await reporter.send(Report(accountID: accountID, reason: reason, note: note, messages: messages))
    }

    /// Tells WireDog about the account. The block, if asked for, follows only once the report has gone.
    func report(chat id: Chat.ID, reason: ReportReason, note: String, includeMessages: Bool,
                alsoBlock: Bool) async throws {
        guard let chat = chat(id), let contact = chat.contact, let accountID = contact.accountID else {
            throw AccountError.noAccount
        }
        let messages = includeMessages ? messagesToReport(in: id) : []
        try await reporter.send(Report(accountID: accountID, reason: reason, note: note, messages: messages))
        if alsoBlock { block(accountID: accountID, name: contact.name, tone: chat.tone) }
    }

    /// `blocking: false` leaves the block for the caller, so the screen showing the result isn't taken away under itself.
    func report(request: MessageRequest, reason: ReportReason, note: String, includeMessages: Bool, blocking: Bool = true) async throws {
        guard let accountID = request.accountID else { throw AccountError.noAccount }
        let messages = includeMessages ? ["Them: \(request.firstMessage)"] : []
        try await reporter.send(Report(accountID: accountID, reason: reason, note: note, messages: messages))
        if blocking { block(request) }
    }

    func deleteChat(_ id: Chat.ID) {
        guard let chat = chat(id) else { return }
        forgetFiles(in: chat.messages)
        // A group the person is still in: its messages go and it leaves the list, but it stays where it is, so a new message
        // brings it back. (Taking the chat away would leave them in the group, never to hear from it again.)
        if chat.groupID != nil, !chat.removed {
            update(id) { chat in
                chat.messages = []
                chat.preview = ""
                chat.time = ""
                chat.unread = 0
                chat.markedUnread = false
                chat.draft = ""
                chat.hidden = true
            }
            AppLog.info("chat", "Group chat deleted from the list; still a member")
            return
        }
        if chat.groupID == nil, let contact = chat.contact, let accountID = contact.accountID {
            messenger.noteChatDeleted(accountID, verified: contact.verified)
        }
        keyCheckLines.remove(id)
        chats.removeAll { $0.id == id }
        AppLog.info("chat", "Chat deleted")
    }

    // MARK: Requests

    /// Accepting turns the request into a chat. Says yes to a request. `announce: false` is for when the person's other device already said it.
    @discardableResult
    func accept(_ request: MessageRequest, announce: Bool = true) -> Chat.ID {
        if request.groupState != nil { return acceptGroupInvite(request) }
        let kind: Chat.Kind = .direct(Contact(accountID: request.accountID, name: request.name, tone: request.tone, age: request.age))
        let chat = Chat(kind: kind, title: request.name, tone: request.tone,
                        preview: request.firstMessage, time: request.time,
                        disappearing: defaultTimer,
                        // They read it on the request screen.
                        messages: [Message(body: .text(request.firstMessage), status: .read)])
        chats.insert(chat, at: 0)
        requests.removeAll { $0.id == request.id }
        if let accountID = request.accountID {
            contacts[accountID] = ArchivedPerson(name: request.name, tone: request.tone, age: request.age)
        }
        if announce, let accountID = request.accountID { acceptBack(accountID) }
        AppLog.info("request", "Accepted")
        return chat.id
    }

    func delete(_ request: MessageRequest) {
        requests.removeAll { $0.id == request.id }
        declineGroupInvite(request)
    }

    /// Saying no to an invitation tells whoever invited, so the group can note it.
    private func declineGroupInvite(_ request: MessageRequest) {
        guard let state = request.groupState, let inviter = request.accountID, messenger.isLive, !isBlocked(inviter) else { return }
        let payload = Payload(kind: .groupDecline, group: state.reference)
        let key = messenger.deliveryKey(for: inviter)
        Task { try? await messenger.send(payload, to: inviter, spread: 0, deliveryKey: key) }
    }

    // MARK: Calls

    /// The most calls kept in the history.
    static let callHistoryLimit = 100

    /// A finished or missed call: it goes to the top of the history, which is kept on the phone, and leaves a line in its chat.
    func recordCall(_ record: CallRecord) {
        calls.insert(record, at: 0)
        if calls.count > Self.callHistoryLimit { calls.removeLast(calls.count - Self.callHistoryLimit) }
        if record.direction == .missed { missedCallsUnseen += 1 }
        noteCallInChat(record)
        persist()
    }

    static func saved(_ call: CallRecord) -> ArchivedCall {
        let direction = switch call.direction { case .incoming: "incoming"; case .outgoing: "outgoing"; case .missed: "missed" }
        return ArchivedCall(id: call.id, name: call.name, tone: call.tone, direction: direction, isVideo: call.isVideo, time: call.time,
                            date: call.date, accountID: call.accountID, groupID: call.groupID, duration: call.duration)
    }

    static func call(_ saved: ArchivedCall) -> CallRecord? {
        let direction: CallRecord.Direction
        switch saved.direction {
        case "incoming": direction = .incoming
        case "outgoing": direction = .outgoing
        case "missed": direction = .missed
        default: return nil
        }
        var record = CallRecord(name: saved.name, tone: saved.tone, direction: direction, isVideo: saved.isVideo, time: saved.time,
                                accountID: saved.accountID, groupID: saved.groupID, duration: saved.duration, date: saved.date)
        record.id = saved.id
        return record
    }

    /// A call leaves a line in the conversation it was with, so the thread shows it happened.
    func noteCallInChat(_ record: CallRecord) {
        let index = chats.firstIndex {
            record.groupID != nil ? $0.groupID == record.groupID : ($0.groupID == nil && $0.contact?.accountID == record.accountID)
        }
        guard let index else { return }
        chats[index].messages.append(Message.notice(Self.callNotice(record)))
    }

    static func callNotice(_ record: CallRecord) -> String {
        let kind = record.isVideo ? "video" : "voice"
        var text: String
        switch record.direction {
        case .missed: return "Missed \(kind) call"
        case .incoming: text = "Incoming \(kind) call"
        case .outgoing: text = "Outgoing \(kind) call"
        }
        if let seconds = record.duration, seconds >= 1 { text += ", \(callLength(seconds))" }
        return text
    }

    /// "35 seconds", "4 minutes", "1 hour 5 minutes".
    static func callLength(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) second\(total == 1 ? "" : "s")" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        let hours = minutes / 60, rest = minutes % 60
        let h = "\(hours) hour\(hours == 1 ? "" : "s")"
        return rest == 0 ? h : "\(h) \(rest) minute\(rest == 1 ? "" : "s")"
    }

    /// Calls a person from their chat. Asks for the microphone (and camera) first; says why if it can't start.
    func startCall(in chatID: Chat.ID, video: Bool) {
        if let note = suspensionNote { callProblem = note; return }
        if let chat = chat(chatID), let groupID = chat.groupID {
            Task {
                do { try await callManager.startGroup(groupID, video: video) }
                catch { callProblem = error.localizedDescription }
            }
            return
        }
        guard let chat = chat(chatID), chat.groupID == nil, let accountID = chat.contact?.accountID else { return }
        Task {
            do { try await callManager.start(to: accountID, video: video) }
            catch { callProblem = error.localizedDescription }
        }
    }

    /// Calls back from the call list.
    func startCall(to accountID: String, video: Bool) {
        guard let chat = chats.first(where: { $0.contact?.accountID == accountID && $0.groupID == nil }) else {
            callProblem = CallStartError.notAllowed.localizedDescription
            return
        }
        startCall(in: chat.id, video: video)
    }

    /// Calls a group again, from the call list.
    func startGroupCall(_ groupID: String, video: Bool) {
        guard let chat = chats.first(where: { $0.groupID == groupID && !$0.removed }) else {
            callProblem = CallStartError.notInGroup.localizedDescription
            return
        }
        startCall(in: chat.id, video: video)
    }

    /// Joins a group call that was rung and not answered, if it may still be going.
    func joinGroupCall(_ groupID: String) {
        guard let call = callManager.joinableCall(in: groupID) else { return }
        Task {
            do { try await callManager.joinGroup(groupID, callID: call.callID, video: call.video) }
            catch { callProblem = error.localizedDescription }
        }
    }

    /// The ongoing group call of a chat, if one can be joined.
    func joinableCall(in chatID: Chat.ID) -> CallManager.Joinable? {
        guard let groupID = chat(chatID)?.groupID else { return nil }
        return callManager.joinableCall(in: groupID)
    }

    func requestCallVideo() { Task { await callManager.requestVideo() } }
    func respondToCallVideo(accept: Bool) { Task { await callManager.respondToVideo(accept: accept) } }

    func answerCall() { callManager.requestAnswer() }

    func endCall() { callManager.end() }

    func setCallMuted(_ muted: Bool) { callManager.setMuted(muted) }
    func setCallSpeaker(_ on: Bool) { callManager.setSpeaker(on) }
    func callAudioOptions() -> [CallAudioOption] { callManager.audioOptions() }
    func chooseCallAudio(_ option: CallAudioOption) { callManager.chooseAudio(option) }
    func setCallCamera(off: Bool) { callManager.setCamera(off: off) }
    func switchCallCamera() { callManager.switchCamera() }

    /// Starts the call manager again with other limits (tests use short ones).
    func resetCallManager(limits: CallManager.Limits, platform: CallPlatform = NoCallPlatform()) {
        makeCallManager(limits: limits)
        callManager.platform = platform
    }

    private func makeCallManager(limits: CallManager.Limits = CallManager.Limits()) {
        callManager = CallManager(
            messenger: { [weak self] in self?.messenger ?? NoMessenger() },
            makeMedia: { LoopbackCallMedia() },
            peer: { [weak self] id in
                guard let self, !self.isBlocked(id) else { return nil }
                guard let contact = self.chats.first(where: { $0.contact?.accountID == id && $0.groupID == nil && !$0.removed })?.contact else {
                    // Someone whose chat was deleted, but who is still known: the call rings like any other, and a text
                    // from them would bring the chat back.
                    guard let person = self.contacts[id] else { return nil }
                    return CallPeer(name: person.name, tone: person.tone,
                                    lockScreenName: self.notificationPreview == .none ? "WireDog" : person.name, muted: false)
                }
                // The lock screen shows the name unless the person has chosen not to show names in alerts.
                let muted = self.chats.first(where: { $0.contact?.accountID == id && $0.groupID == nil })?.muted ?? false
                return CallPeer(name: contact.shownName, tone: contact.tone,
                                lockScreenName: self.notificationPreview == .none ? "WireDog" : contact.shownName, muted: muted)
            },
            group: { [weak self] groupID in self?.groupCallInfo(groupID) },
            directAllowed: { [weak self] in (self?.allowDirectCalls ?? false) || !(self?.useRelayForCalls ?? true) },
            now: now, limits: limits,
            record: { [weak self] record in self?.recordCall(record) })
        callManager.onProblem = { [weak self] error in self?.callProblem = error.localizedDescription }
        callManager.ringsWhenMuted = ringsWhenMuted
    }

    /// A group as a call needs it: its name, and everyone else in it who is not blocked, with how to write to each.
    private func groupCallInfo(_ groupID: String) -> GroupCallInfo? {
        guard let me = myAccountID, let record = groups[groupID], record.state.contains(me),
              let chat = chats.first(where: { $0.groupID == groupID && !$0.removed }) else { return nil }
        let members: [GroupCallMember] = record.state.members.compactMap { person in
            guard person.accountID != me, !isBlocked(person.accountID) else { return nil }
            let contact = chats.first(where: { $0.contact?.accountID == person.accountID && $0.groupID == nil })?.contact
            return GroupCallMember(accountID: person.accountID, name: contact?.shownName ?? person.name,
                                   tone: contact?.tone ?? Handle.tone(for: person.accountID),
                                   deliveryKey: person.deliveryKey ?? messenger.deliveryKey(for: person.accountID))
        }
        return GroupCallInfo(name: record.state.title, tone: chat.tone,
                             lockScreenName: notificationPreview == .none ? "WireDog" : record.state.title,
                             muted: chat.muted, members: members)
    }

    /// A message about a call: an offer, an answer, how to reach the other phone, or the end.
    func handleCallSignal(_ item: Incoming, from: String) {
        guard let signal = item.payload.call else { return }
        let kind = item.payload.kind, sentAt = item.payload.at
        Task { await callManager.handle(signal, kind: kind, at: sentAt, from: from) }
    }

    /// Where Apple should ring this phone for a call. Sent when it changes; removed with the other alerts.
    func voipTokenArrived(_ token: Data) {
        voipToken = token
        Task { await syncVoip() }
    }

    func syncVoip() async {
        guard phase == .main, messenger.isLive, !maximumPrivacy, let token = voipToken else { return }
        let tag = "\(pushSandbox ? "s" : "p")\(token.base64EncodedString())"
        guard defaults.string(forKey: Key.voipUploaded) != tag else { return }
        do {
            try await messenger.setVoipToken(token, sandbox: pushSandbox)
            defaults.set(tag, forKey: Key.voipUploaded)
        } catch {
            AppLog.error("call", "Couldn't send the ringing token: \(error)")
        }
    }
}

// MARK: - Groups
//
// A group lives only on its members' phones. Each phone keeps the group's state and applies the
// same rules (`GroupRules`) to every change, so a change that is not allowed can't get in, however it arrives.
// Members tell each other through the same sealed one-to-one messages as everything else: the server never
// sees a group, only ordinary messages to ordinary accounts.

extension AppModel {
    /// A random wait before each copy of a message to a group, so the copies don't arrive together.
    static let groupSpread: TimeInterval = 1.5

    var myAccountID: String? { messenger.me?.accountID }

    func groupChatIndex(_ groupID: String) -> Int? { chats.firstIndex { $0.groupID == groupID } }

    /// What we know of a person's key from any group we are both in, so we can write to them sealed.
    func memberKey(for accountID: String) -> Data? {
        for record in groups.values {
            if let key = record.state.member(accountID)?.deliveryKey { return key }
        }
        return nil
    }

    // MARK: What the screens ask

    func canAddMembers(to chat: Chat) -> Bool {
        guard let id = chat.groupID, let me = myAccountID, let state = groups[id]?.state, !chat.removed else { return false }
        return state.isAdmin(me) || (state.contains(me) && state.permissions.addMembers == .members)
    }

    func canEditInfo(of chat: Chat) -> Bool {
        guard let id = chat.groupID, let me = myAccountID, let state = groups[id]?.state, !chat.removed else { return false }
        return state.isAdmin(me) || (state.contains(me) && state.permissions.editInfo == .members)
    }

    /// Why the message box is not shown, if it isn't: a group we were taken out of, or one we haven't been added to yet.
    func cannotWriteNote(in chat: Chat) -> String? {
        if let note = suspensionNote { return note }
        guard let id = chat.groupID, let state = groups[id]?.state else { return nil }
        if chat.removed { return "You can't send messages because you are no longer in this group." }
        if let me = myAccountID, !state.contains(me) { return "Waiting to be added to the group. Messages will appear here once you are." }
        return nil
    }

    func isGroupAdmin(_ chat: Chat) -> Bool {
        guard let id = chat.groupID, let me = myAccountID else { return false }
        return groups[id]?.state.isAdmin(me) ?? false
    }

    func permissions(of chat: Chat) -> GroupPermissions? { chat.groupID.flatMap { groups[$0]?.state.permissions } }

    /// People you chat with who aren't in this group yet.
    func peopleToAdd(to chat: Chat) -> [Contact] {
        guard let id = chat.groupID, let state = groups[id]?.state else { return [] }
        return self.chats.compactMap(\.contact).filter { contact in
            guard let accountID = contact.accountID else { return false }
            return !state.contains(accountID) && !isBlocked(accountID) && !(invitesSent[id]?.contains(accountID) ?? false)
        }
    }

    // MARK: Making and changing a group

    /// A new group with you in it as admin, and an invitation to each person you picked. They join when they say yes.
    @discardableResult
    func createGroup(name: String, members: [Contact], photo: Data? = nil) -> Chat.ID {
        let title = Clean.title(name) ?? "Group"
        let me = GroupPerson(accountID: myAccountID ?? "me", name: profile.displayName, role: .admin,
                             deliveryKey: messenger.me?.deliveryKey)
        var state = GroupState(id: UUID().uuidString.lowercased(), version: 1, title: title, members: [me],
                               timer: defaultTimer.seconds)
        if let photo = Clean.avatar(photo) {
            state.photo = GroupState.photoHash(photo)
            avatars.save(photo, for: Self.groupPhotoKey(state.id))
            imageCache[Self.groupPhotoKey(state.id)] = nil
            photoVersion += 1
        }
        groups[state.id] = GroupRecord(state: state)
        var chat = Chat(kind: .group(members: [], memberCount: 1), title: title, tone: .pine,
                        disappearing: defaultTimer)
        chat.groupID = state.id
        chats.insert(chat, at: 0)
        refreshGroupChat(at: 0)
        invite(members, to: chat.id)
        AppLog.info("chat", "Group created")
        return chat.id
    }

    /// Asks people to join. Each gets an invitation they can accept or ignore.
    func invite(_ people: [Contact], to chatID: Chat.ID) {
        guard let chat = chat(chatID), canAddMembers(to: chat), let id = chat.groupID, let state = groups[id]?.state else { return }
        for contact in people {
            guard let accountID = contact.accountID, !state.contains(accountID), !isBlocked(accountID) else { continue }
            invitesSent[id, default: []].insert(accountID)
            if let index = groupChatIndex(id) { chats[index].messages.append(Message.notice("You invited \(contact.shownName) to the group")) }
            var payload = Payload(kind: .groupInvite, group: state.reference, state: state)
            if state.photo != nil { payload.avatar = avatars.photo(for: Self.groupPhotoKey(id)) }
            let key = messenger.deliveryKey(for: accountID)
            Task { try? await messenger.send(payload, to: accountID, spread: 0, deliveryKey: key) }
        }
        persist()
    }

    func removeMember(_ accountID: String, from chatID: Chat.ID) {
        guard let id = chat(chatID)?.groupID else { return }
        change(id, alsoTell: [accountID]) { $0.removing(accountID) }
        changeDeliveryKey()
    }

    func setRole(_ role: GroupRole, for accountID: String, in chatID: Chat.ID) {
        guard let id = chat(chatID)?.groupID else { return }
        change(id) { $0.setting(role: role, for: accountID) }
    }

    func rename(group chatID: Chat.ID, to name: String) {
        guard let id = chat(chatID)?.groupID, let title = Clean.title(name) else { return }
        change(id) { $0.renaming(title) }
    }

    /// Sets or takes away the group's picture. Everyone in the group gets it with the change.
    func setGroupPhoto(_ data: Data?, for chatID: Chat.ID) {
        guard let id = chat(chatID)?.groupID else { return }
        let key = Self.groupPhotoKey(id)
        if let data {
            guard let photo = Clean.avatar(data) else { return }
            let hash = GroupState.photoHash(photo)
            guard change(id, photo: photo, { $0.settingPhoto(hash) }) else { return }
            avatars.save(photo, for: key)
        } else {
            guard change(id, { $0.settingPhoto(nil) }) else { return }
            avatars.remove(key)
        }
        imageCache[key] = nil
        photoVersion += 1
        persist()
    }

    func setPermissions(_ permissions: GroupPermissions, for chatID: Chat.ID) {
        guard let id = chat(chatID)?.groupID else { return }
        change(id) { $0.setting(permissions) }
    }

    /// Leaves the group: everyone else is told, and the chat goes.
    func leave(group chatID: Chat.ID) {
        guard let chat = chat(chatID), let id = chat.groupID else { return }
        forgetFiles(in: chat.messages)
        if let me = myAccountID, let state = groups[id]?.state, state.contains(me), !chat.removed {
            change(id) { $0.removing(me) }
        }
        chats.removeAll { $0.id == chatID }
        groups[id] = nil
        invitesSent[id] = nil
        removePhoto(for: Self.groupPhotoKey(id))
        AppLog.info("chat", "Left group")
        changeDeliveryKey()
    }

    /// Your own change to a group. It goes through the same rules as anyone's, is kept, and everyone is told.
    @discardableResult
    func change(_ groupID: String, alsoTell extra: [String] = [], photo: Data? = nil, _ make: (GroupState) -> GroupState) -> Bool {
        guard let me = myAccountID, let record = groups[groupID], record.state.contains(me),
              let index = groupChatIndex(groupID), !chats[index].removed else { return false }
        let new = make(record.state)
        guard GroupRules.check(old: record.state, new: new, actor: me) == nil else { return false }
        let old = record.state
        commit(new, from: old, actor: me)
        // Everyone in the group now, and anyone who has just been taken out, so they know. Someone who has just been
        // added missed what came before, so they get the group as it now stands.
        let recipients = Set(new.members.map(\.accountID)).union(extra).subtracting([me])
        let newcomers = Set(new.members.map(\.accountID)).subtracting(old.members.map(\.accountID))
        var update = Payload(kind: .groupUpdate, group: new.reference, state: new)
        var snapshot = Payload(kind: .groupSnapshot, group: new.reference, state: new)
        // The picture goes with a change to it, and with the whole group for someone who has just been added.
        if new.photo != nil {
            let current = photo ?? avatars.photo(for: Self.groupPhotoKey(groupID))
            if new.photo != old.photo { update.avatar = current }
            snapshot.avatar = current
        }
        for accountID in recipients where !isBlocked(accountID) {
            let key = new.member(accountID)?.deliveryKey ?? old.member(accountID)?.deliveryKey ?? messenger.deliveryKey(for: accountID)
            let payload = newcomers.contains(accountID) ? snapshot : update
            Task { try? await messenger.send(payload, to: accountID, spread: Self.groupSpread, deliveryKey: key) }
        }
        return true
    }

    // MARK: Taking a change in

    /// Keeps `new` as the group, with notes in the chat about what changed.
    private func commit(_ new: GroupState, from old: GroupState, actor: String?) {
        var record = groups[new.id] ?? GroupRecord(state: old)
        record.previous = old
        record.state = new
        groups[new.id] = record
        guard let index = groupChatIndex(new.id) else { return }
        let me = myAccountID
        let wasIn = me.map { old.contains($0) } ?? false
        let isIn = me.map { new.contains($0) } ?? false
        for line in Self.describe(old: old, new: new, actor: actor, me: me, accepted: acceptedInvites) {
            chats[index].messages.append(Message.notice(line))
        }
        if wasIn && !isIn { chats[index].removed = true }
        if !wasIn && isIn {
            chats[index].removed = false
            chats[index].messages.append(Message.notice("You joined the group"))
        }
        refreshGroupChat(at: index)
    }

    /// The chat takes the group's title, members and timer.
    func refreshGroupChat(at index: Int) {
        guard let id = chats[index].groupID, let state = groups[id]?.state else { return }
        let me = myAccountID
        chats[index].title = state.title
        chats[index].kind = .group(
            members: state.members.map {
                GroupMember(accountID: $0.accountID, name: $0.name, tone: Handle.tone(for: $0.accountID),
                            isAdmin: $0.role == .admin, isMe: $0.accountID == me)
            },
            memberCount: state.members.count)
        chats[index].disappearing = DisappearingTimer(seconds: state.timer)
        // Messages from people show the name the group has for them.
        let names = Dictionary(uniqueKeysWithValues: state.members.map { ($0.accountID, $0.name) })
        for m in chats[index].messages.indices where !chats[index].messages[m].outgoing {
            guard let sender = chats[index].messages[m].senderID else { continue }
            chats[index].messages[m].sender = Message.Sender(name: names[sender] ?? "Former member", tone: Handle.tone(for: sender))
        }
    }

    /// What changed, in words, for the chat.
    static func describe(old: GroupState, new: GroupState, actor: String?, me: String?, accepted: Set<String> = []) -> [String] {
        func name(_ id: String) -> String { id == me ? "You" : (new.member(id) ?? old.member(id))?.name ?? "Someone" }
        func object(_ id: String) -> String { id == me ? "you" : name(id) }
        let by = actor.map(name) ?? "Someone"
        var lines: [String] = []
        let oldIDs = Set(old.members.map(\.accountID))
        for person in new.members where !oldIDs.contains(person.accountID) {
            lines.append(accepted.contains(person.accountID) ? "\(name(person.accountID)) accepted the invitation"
                         : person.accountID == actor ? "\(name(person.accountID)) joined the group"
                                                     : "\(by) added \(object(person.accountID))")
        }
        let newIDs = Set(new.members.map(\.accountID))
        for person in old.members where !newIDs.contains(person.accountID) {
            lines.append(person.accountID == actor ? "\(name(person.accountID)) left the group"
                                                   : "\(by) removed \(object(person.accountID))")
        }
        for person in new.members {
            guard let before = old.member(person.accountID), before.role != person.role else { continue }
            lines.append(person.role == .admin ? "\(by) made \(object(person.accountID)) an admin"
                                                : "\(by) made \(object(person.accountID)) a member")
        }
        if old.photo != new.photo { lines.append(new.photo == nil ? "\(by) removed the group photo" : "\(by) changed the group photo") }
        if old.title != new.title { lines.append("\(by) renamed the group to \u{201C}\(new.title)\u{201D}") }
        if old.timer != new.timer { lines.append(timerNotice(DisappearingTimer(seconds: new.timer), by: by)) }
        if old.permissions.addMembers != new.permissions.addMembers {
            lines.append(new.permissions.addMembers == .admins ? "\(by) made adding members admin-only" : "\(by) let every member add people")
        }
        if old.permissions.editInfo != new.permissions.editInfo {
            lines.append(new.permissions.editInfo == .admins ? "\(by) made editing the group admin-only" : "\(by) let every member edit the group")
        }
        return lines
    }

    // MARK: Messages about groups, from others

    /// Handles anything to do with a group. Returns false for a message that is not about one.
    func receiveGroup(_ item: Incoming, time: String) -> Bool {
        let payload = item.payload, from = item.from
        switch payload.kind {
        case .groupInvite:
            receiveInvite(payload, from: from, time: time)
            return true
        case .groupAccept:
            receiveAccept(payload, from: from)
            return true
        case .groupDecline:
            receiveDecline(payload, from: from)
            return true
        case .groupUpdate:
            receiveUpdate(payload, from: from)
            return true
        case .groupSync:
            receiveSyncRequest(payload, from: from)
            return true
        case .groupSnapshot:
            receiveSnapshot(payload, from: from)
            return true
        default:
            break
        }
        guard let ref = payload.group else { return false }
        receiveGroupMessage(item, ref: ref, time: time)
        return true
    }

    /// An invitation. It is only ever shown as a request: nobody is put into a group without saying yes.
    private func receiveInvite(_ payload: Payload, from: String, time: String) {
        guard let state = payload.state, state.contains(from), !state.contains(myAccountID ?? ""),
              groups[state.id] == nil, !requests.contains(where: { $0.groupState?.id == state.id }) else { return }
        // Only people we already know can invite us: a stranger can't pull us into a group.
        guard chats.contains(where: { $0.contact?.accountID == from }) || contacts[from] != nil else {
            AppLog.info("chat", "Dropped a group invitation from someone we don't know")
            return
        }
        takeGroupPhoto(payload, for: state)
        let inviter = state.member(from)?.name ?? "A contact"
        requests.insert(MessageRequest(
            accountID: from, name: state.title, tone: .pine, age: .unknown, time: time,
            preview: "\(inviter) invited you", firstMessage: "\(inviter) invited you to \u{201C}\(state.title)\u{201D}",
            group: .init(memberCount: state.members.count, invitedBy: inviter), groupState: state), at: 0)
        AppLog.info("chat", "Group invitation received")
    }

    /// Joining: the group appears at once, and the person who invited us is told, and adds us for everyone.
    @discardableResult
    func acceptGroupInvite(_ request: MessageRequest) -> Chat.ID {
        guard let state = request.groupState, let inviter = request.accountID else {
            requests.removeAll { $0.id == request.id }
            return request.id
        }
        requests.removeAll { $0.id == request.id }
        if let existing = groupChatIndex(state.id) { return chats[existing].id }
        var record = GroupRecord(state: state)
        record.invitedBy = inviter
        groups[state.id] = record
        var chat = Chat(kind: .group(members: [], memberCount: state.members.count), title: state.title, tone: .pine,
                        preview: "Joining\u{2026}", disappearing: DisappearingTimer(seconds: state.timer))
        chat.groupID = state.id
        chats.insert(chat, at: 0)
        refreshGroupChat(at: 0)
        let accept = Payload(kind: .groupAccept, group: state.reference)
        let key = state.member(inviter)?.deliveryKey ?? messenger.deliveryKey(for: inviter)
        Task { try? await messenger.send(accept, to: inviter, spread: 0, deliveryKey: key) }
        AppLog.info("chat", "Group invitation accepted")
        return chat.id
    }

    /// Someone we invited said yes: we add them for everyone.
    private func receiveAccept(_ payload: Payload, from: String) {
        guard let ref = payload.group, let record = groups[ref.id], invitesSent[ref.id]?.contains(from) == true else { return }
        invitesSent[ref.id]?.remove(from)
        guard !record.state.contains(from) else { return }
        // This one line says it: they said yes. The "added" line for the same person would only repeat it.
        acceptedInvites.insert(from)
        defer { acceptedInvites.remove(from) }
        let name = contacts[from]?.name ?? chats.compactMap(\.contact).first { $0.accountID == from }?.name ?? "Someone"
        let person = GroupPerson(accountID: from, name: name, role: .member,
                                 deliveryKey: payload.deliveryKey ?? messenger.deliveryKey(for: from))
        change(ref.id, alsoTell: [from]) { $0.adding(person) }
    }

    /// Someone we invited said no: the group notes it, for us, who invited them.
    private func receiveDecline(_ payload: Payload, from: String) {
        guard let ref = payload.group, invitesSent[ref.id]?.contains(from) == true else { return }
        invitesSent[ref.id]?.remove(from)
        guard let index = groupChatIndex(ref.id) else { return }
        let name = contacts[from]?.name ?? chats.compactMap(\.contact).first { $0.accountID == from }?.name ?? "Someone"
        chats[index].messages.append(Message.notice("\(name) declined the invitation"))
        persist()
    }

    private func receiveUpdate(_ payload: Payload, from: String) {
        guard let new = payload.state, let record = groups[new.id] else { return }
        let old = record.state
        // Only members' changes count. (A person who has just accepted is not yet one: they are added by the update.)
        guard old.contains(from) else { return }
        if new.version == old.version + 1 {
            guard GroupRules.check(old: old, new: new, actor: from) == nil else {
                AppLog.error("chat", "A group change that isn't allowed was ignored")
                return
            }
            commit(new, from: old, actor: from)
            takeGroupPhoto(payload, for: new)
            settleBuffered(new.id)
        } else if new.version == old.version {
            // Two changes at once. Every phone keeps the same one, so they end up agreeing.
            guard new.hash != old.hash, let previous = record.previous,
                  GroupRules.check(old: previous, new: new, actor: from) == nil,
                  GroupRules.wins(new, over: old) else { return }
            var replaced = record
            replaced.state = new
            groups[new.id] = replaced
            if let index = groupChatIndex(new.id) { refreshGroupChat(at: index) }
        } else if new.version > old.version + 1 {
            // Ahead of what we have: keep it until the ones before arrive, and ask in case they were lost.
            var held = record
            if !held.buffered.contains(where: { $0.state.version == new.version && $0.state.hash == new.hash }), held.buffered.count < 20 {
                held.buffered.append(.init(state: new, actor: from))
                groups[new.id] = held
            }
            askToCatchUp(group: new.id, from: from)
        }
    }

    /// Applies held changes that now follow on.
    private func settleBuffered(_ groupID: String) {
        while var record = groups[groupID] {
            let current = record.state
            record.buffered.removeAll { $0.state.version <= current.version }
            guard let next = record.buffered.first(where: { $0.state.version == current.version + 1 }) else {
                groups[groupID] = record
                return
            }
            record.buffered.removeAll { $0 == next }
            groups[groupID] = record
            guard GroupRules.check(old: current, new: next.state, actor: next.actor) == nil else { continue }
            commit(next.state, from: current, actor: next.actor)
        }
    }

    /// Asks for the group as someone has it. At most once a minute for each group. The answer is only taken from an
    /// admin as we knew the group, so we ask one: whoever told us we were behind if they are an admin, else the first.
    private func askToCatchUp(group groupID: String, from accountID: String) {
        if let last = syncAsked[groupID], now().timeIntervalSince(last) < 15 { return }
        guard let state = groups[groupID]?.state else { return }
        let me = myAccountID
        let target = state.isAdmin(accountID) ? accountID
            : state.members.first { $0.role == .admin && $0.accountID != me }?.accountID ?? accountID
        syncAsked[groupID] = now()
        let payload = Payload(kind: .groupSync, group: state.reference)
        let key = state.member(target)?.deliveryKey
        Task { try? await messenger.send(payload, to: target, spread: 0, deliveryKey: key) }
    }

    private func receiveSyncRequest(_ payload: Payload, from: String) {
        guard let ref = payload.group, let state = groups[ref.id]?.state, state.contains(from) else { return }
        var reply = Payload(kind: .groupSnapshot, group: state.reference, state: state)
        if state.photo != nil { reply.avatar = avatars.photo(for: Self.groupPhotoKey(ref.id)) }
        let key = state.member(from)?.deliveryKey
        Task { try? await messenger.send(reply, to: from, spread: 0, deliveryKey: key) }
    }

    /// The group as someone has it. The only way to jump several versions at once, so it has to come from an admin as
    /// far as we knew, or from the person who invited us, when they have just added us.
    private func knows(_ accountID: String) -> Bool {
        chats.contains(where: { $0.contact?.accountID == accountID && $0.groupID == nil }) || contacts[accountID] != nil
    }

    /// A message came in a group we have no record of: ask the sender for the group. At most once a minute for a group. A phone
    /// that was recovered without its chats knows no one, so strangers are asked too, but only a few times an hour.
    private func askToRejoin(_ ref: GroupRef, from: String) {
        guard !requests.contains(where: { $0.groupState?.id == ref.id }) else { return }
        if let last = syncAsked[ref.id], now().timeIntervalSince(last) < 60 { return }
        if !knows(from) {
            rejoinAsks = rejoinAsks.filter { now().timeIntervalSince($0) < 3_600 }
            guard rejoinAsks.count < 3 else { return }
            rejoinAsks.append(now())
        }
        syncAsked[ref.id] = now()
        let key = messenger.deliveryKey(for: from)
        Task { try? await messenger.send(Payload(kind: .groupSync, group: ref), to: from, spread: 0, deliveryKey: key) }
        AppLog.info("chat", "Asked for a group this phone has no record of")
    }

    /// The group, sent back to a phone that had lost it: shown as a request, since nobody is put into a group without saying yes.
    private func offerRejoin(_ state: GroupState, from: String, payload: Payload) {
        // Only what this phone asked for: an unasked "group" from a stranger is not offered.
        guard let me = myAccountID, state.contains(me), state.contains(from), groups[state.id] == nil,
              !requests.contains(where: { $0.groupState?.id == state.id }),
              knows(from) || syncAsked[state.id] != nil else { return }
        takeGroupPhoto(payload, for: state)
        let inviter = state.member(from)?.name ?? "A contact"
        requests.insert(MessageRequest(
            accountID: from, name: state.title, tone: .pine, age: .unknown, time: Date().formatted(date: .omitted, time: .shortened),
            preview: "You are still in this group", firstMessage: "You're still a member of \u{201C}\(state.title)\u{201D}, but this device doesn't have it. Open it again?",
            group: .init(memberCount: state.members.count, invitedBy: inviter), groupState: state), at: 0)
        AppLog.info("chat", "A group this phone had lost was offered back")
    }

    private func receiveSnapshot(_ payload: Payload, from: String) {
        guard let new = payload.state, new.contains(from) else { return }
        guard let record = groups[new.id] else { offerRejoin(new, from: from, payload: payload); return }
        guard new.version > record.state.version else { return }
        let me = myAccountID
        let joining = record.invitedBy == from && me.map { new.contains($0) } == true
        guard record.state.isAdmin(from) || joining else { return }
        var kept = record
        kept.buffered = []
        if joining { kept.invitedBy = nil }
        groups[new.id] = kept
        syncAsked[new.id] = nil
        commit(new, from: record.state, actor: joining ? from : nil)
        takeGroupPhoto(payload, for: new)
        AppLog.info("chat", "A group was brought up to date")
    }

    /// Keeps the picture that came with a group's state, if it is the one the state names. A state with no picture
    /// takes ours away.
    private func takeGroupPhoto(_ payload: Payload, for state: GroupState) {
        let key = Self.groupPhotoKey(state.id)
        if let hash = state.photo {
            guard let data = Clean.avatar(payload.avatar), GroupState.photoHash(data) == hash else { return }
            avatars.save(data, for: key)
            imageCache[key] = nil
            photoVersion += 1
        } else if avatars.photo(for: key) != nil {
            removePhoto(for: key)
        }
    }

    // MARK: Messages in a group

    private func receiveGroupMessage(_ item: Incoming, ref: GroupRef, time: String) {
        let payload = item.payload, from = item.from
        // A group this phone has no record of (the account was recovered without its chats, say), though the sender has us in
        // it: ask them for it, and offer it back as a request to rejoin.
        guard groups[ref.id] != nil else { askToRejoin(ref, from: from); return }
        guard let record = groups[ref.id], let index = groupChatIndex(ref.id), record.state.contains(from) else { return }
        // A message in a group the person deleted from their list: it comes back.
        if chats[index].hidden, payload.kind == .text { chats[index].hidden = false }
        if ref.version > record.state.version { askToCatchUp(group: ref.id, from: from) }
        let name = record.state.member(from)?.name ?? "Someone"
        let text = payload.text ?? ""
        switch payload.kind {
        case .typing:
            // Only a fresh notice counts: one that waited in the inbox is old news.
            guard typingIndicators, let sent = payload.at, abs(Date().timeIntervalSince1970 - sent) < Self.typingTolerance else { return }
            typingMembers[ref.id, default: [:]][from] = now().addingTimeInterval(8)
            showTyping(in: ref.id)
            Task {
                try? await Task.sleep(for: .seconds(8.2))
                pruneTyping(group: ref.id, at: now())
            }
        case .typingStopped:
            typingMembers[ref.id]?[from] = nil
            showTyping(in: ref.id)
        case .text:
            let files = payload.attachments ?? []
            guard let idString = payload.id, let id = UUID(uuidString: idString), !text.isEmpty || !files.isEmpty,
                  !chats[index].messages.contains(where: { $0.id == id }) else { return }
            // Someone who has sent their message has stopped typing it.
            typingMembers[ref.id]?[from] = nil
            showTyping(in: ref.id)
            var message = Message(id: id, body: .text(text), time: time,
                                  status: chats[index].id == chatInView ? .read : .delivered)
            message.sender = Message.Sender(name: name, tone: Handle.tone(for: from))
            message.senderID = from
            message.mentions = Clean.mentions(payload.mentions, in: text) ?? []
            message.sentAt = now()
            message.expiresIn = (payload.expires ?? 0) > 0 ? payload.expires : nil
            if let quoted = payload.quoteText, !quoted.isEmpty {
                message.quote = Message.Quote(author: payload.quoteMine == true ? name : "You", text: String(quoted.prefix(Self.quoteLength)),
                                              id: payload.quoteID.flatMap(UUID.init))
            }
            let viewing = chats[index].id == chatInView
            if viewing { startClock(&message) }
            message.attachments = files.map { Attachment(pointer: $0, state: attachmentService?.isCached($0) == true ? .ready : .waiting) }
            message.linkPreview = Clean.linkPreview(payload.linkPreview, in: text)
            chats[index].messages.append(message)
            reviewGate.noteMessage(now())
            chats[index].preview = "\(name): \(text.isEmpty ? AttachmentPointer.summary(of: files) : text)"
            if !files.isEmpty { downloadFiles(of: id, in: chats[index].id) }
            chats[index].time = time
            chats[index].unread += viewing ? 0 : 1
            if !viewing { alertInApp(chat: chats[index], messageID: id, writer: name, text: text, files: files) }
            toConfirm[from, default: ([], [])].delivered.append(idString)
            if viewing { toConfirm[from, default: ([], [])].read.append(idString) }
        case .react:
            guard let idString = payload.id, let id = UUID(uuidString: idString),
                  let m = chats[index].messages.firstIndex(where: { $0.id == id }),
                  case .text = chats[index].messages[m].body else { return }
            chats[index].messages[m].reactions.removeAll { $0.by == from }
            if let emoji = payload.text, !emoji.isEmpty, emoji.count <= Limits.reactionCharacters {
                chats[index].messages[m].reactions.append(Message.Reaction(emoji: emoji, mine: false, by: from))
            }
        case .edit:
            guard let idString = payload.id, let id = UUID(uuidString: idString),
                  let m = chats[index].messages.firstIndex(where: { $0.id == id && $0.senderID == from }),
                  case .text = chats[index].messages[m].body, chats[index].messages[m].editCount < Self.maxEdits,
                  !text.isEmpty, text.count <= 5000 else { return }
            chats[index].messages[m].body = .text(text)
            chats[index].messages[m].edited = true
            chats[index].messages[m].editCount += 1
            chats[index].preview = Self.lastPreview(chats[index])
        case .delete:
            for idString in payload.ids ?? [] {
                guard let id = UUID(uuidString: idString),
                      let m = chats[index].messages.firstIndex(where: { $0.id == id && $0.senderID == from }) else { continue }
                forgetFiles(in: [chats[index].messages[m]])
                chats[index].messages[m].body = .deleted
                chats[index].messages[m].reactions = []
                chats[index].messages[m].quote = nil
                chats[index].messages[m].attachments = []
            }
            chats[index].preview = Self.lastPreview(chats[index])
        default:
            break
        }
    }

    private func sendGroupMessage(_ text: String, to chatID: Chat.ID, groupID: String, replyingTo replied: Message.ID?,
                                  preview: LinkPreview? = nil, mentions: [Mention] = []) {
        guard let state = groups[groupID]?.state, let me = myAccountID, state.contains(me),
              let chat = chat(chatID), !chat.removed else { return }
        let time = Date().formatted(date: .omitted, time: .shortened)
        let live = messenger.isLive
        var message = Message(body: .text(text), outgoing: true, time: time, status: live ? .sending : .sent)
        message.linkPreview = usable(preview, in: text)
        message.mentions = Clean.mentions(mentions, in: text) ?? []
        var quoted: (id: String, text: String, mine: Bool)?
        if let replied, let original = chat.messages.first(where: { $0.id == replied }), case .text(let originalText) = original.body {
            let excerpt = String(originalText.prefix(Self.quoteLength))
            message.quote = Message.Quote(author: original.outgoing ? "You" : (original.sender?.name ?? "Someone"), text: excerpt, id: original.id)
            quoted = (replied.uuidString, excerpt, original.outgoing)
        }
        message.expiresIn = state.timer
        message.sentAt = now()
        if !live { startClock(&message) }
        update(chatID) { chat in
            chat.messages.append(message)
            reviewGate.noteMessage(now())
            chat.preview = "You: \(text)"
            chat.time = time
        }
        guard live else { return }
        let payload = Payload(kind: .text, text: text, id: message.id.uuidString, quoteID: quoted?.id, quoteText: quoted?.text,
                              quoteMine: quoted?.mine, mentions: message.mentions.isEmpty ? nil : message.mentions,
                              expires: message.expiresIn, group: state.reference, linkPreview: message.linkPreview)
        sendToMembers(payload, state: state, messageID: message.id, chatID: chatID)
    }

    /// One copy to each member, each after its own short random wait, noting how far each got.
    func sendToMembers(_ payload: Payload, state: GroupState, messageID: Message.ID, chatID: Chat.ID) {
        guard let me = myAccountID else { return }
        let members = state.members.filter { $0.accountID != me && !isBlocked($0.accountID) }
        guard !members.isEmpty else { return setStatus(.sent, of: messageID, in: chatID) }
        for member in members {
            Task {
                var outcome: MessageStatus = .sent
                do { try await messenger.send(payload, to: member.accountID, spread: Self.groupSpread, deliveryKey: member.deliveryKey) }
                catch {
                    AppLog.error("chat", "A group message was not sent to one member: \(error)")
                    // Text only: a file that fails shows "not sent", with a retry.
                    if (payload.attachments ?? []).isEmpty, waitForSignIn(error, messageID, member: member.accountID) { return }
                    if case AccountError.safetyNumberChanged = error { warnAboutMember(member.accountID, in: chatID) }
                    refreshTransparency()
                    outcome = .failed
                }
                recordReceipt(outcome, from: member.accountID, messageID: messageID, in: chatID)
            }
        }
    }

    /// Sends something about a chat to the person, or to every other member of a group.
    func tell(_ payload: Payload, in chat: Chat) async throws {
        if let groupID = chat.groupID {
            guard let state = groups[groupID]?.state, let me = myAccountID else { return }
            var tagged = payload
            tagged.group = state.reference
            let members = state.members.filter { $0.accountID != me && !isBlocked($0.accountID) }
            var delivered = 0
            await withTaskGroup(of: Bool.self) { group in
                for member in members {
                    group.addTask { @MainActor in
                        (try? await self.messenger.send(tagged, to: member.accountID, spread: Self.groupSpread,
                                                        deliveryKey: member.deliveryKey)) != nil
                    }
                }
                for await ok in group where ok { delivered += 1 }
            }
            if delivered == 0, !members.isEmpty { throw AccountError.unreachable }
        } else if let accountID = chat.contact?.accountID {
            try await messenger.send(payload, to: accountID)
        }
    }

    // MARK: Receipts in a group

    /// Notes how far our message got with one member, and what that adds up to.
    func recordReceipt(_ status: MessageStatus, from accountID: String, messageID: Message.ID, in chatID: Chat.ID) {
        guard let index = chats.firstIndex(where: { $0.id == chatID }), let groupID = chats[index].groupID,
              let m = chats[index].messages.firstIndex(where: { $0.id == messageID }) else { return }
        let current = chats[index].messages[m].receipts[accountID]
        // Failed only replaces nothing: a member we reached stays reached.
        chats[index].messages[m].receipts[accountID] = status == .failed ? (current ?? .failed) : (current?.advanced(to: status) ?? status)
        chats[index].messages[m].status = Self.groupStatus(of: chats[index].messages[m], members: groups[groupID]?.state.members ?? [],
                                                           me: myAccountID)
        if chats[index].messages[m].status.rank >= MessageStatus.sent.rank { startClock(&chats[index].messages[m]) }
    }

    // MARK: Typing in a group

    /// Groups of up to this many people send typing notices. Past it, every burst would be a call to dozens of people,
    /// and the notices would make a very clear mark on the server's side of who is in the group.
    static let typingGroupLimit = 20

    /// Tells the other members we are typing, or have stopped. At most once every few seconds.
    func tellGroupTyping(_ kind: Payload.Kind, in chat: Chat) {
        guard typingIndicators, messenger.isLive, let groupID = chat.groupID, let state = groups[groupID]?.state,
              let me = myAccountID, state.contains(me), !chat.removed, state.members.count <= Self.typingGroupLimit else { return }
        if kind == .typing {
            if let last = lastTypingSent[chat.id], Date().timeIntervalSince(last) < 5 { return }
            lastTypingSent[chat.id] = Date()
        } else {
            guard lastTypingSent[chat.id] != nil else { return }
            lastTypingSent[chat.id] = nil
        }
        let payload = Payload(kind: kind, at: kind == .typing ? Date().timeIntervalSince1970 : nil, group: state.reference)
        for member in state.members where member.accountID != me && !isBlocked(member.accountID) {
            Task { try? await messenger.send(payload, to: member.accountID, spread: 0, deliveryKey: member.deliveryKey) }
        }
    }

    /// Drops typing notices that have run out, and updates the line under the chat.
    func pruneTyping(group groupID: String, at time: Date) {
        typingMembers[groupID] = typingMembers[groupID]?.filter { $0.value > time }
        showTyping(in: groupID)
    }

    /// The chat shows who is typing, by the names the group has for them.
    private func showTyping(in groupID: String) {
        guard let index = groupChatIndex(groupID), let state = groups[groupID]?.state else { return }
        let typers = (typingMembers[groupID] ?? [:]).keys.sorted().compactMap { id -> Chat.Typer? in
            guard !isBlocked(id), let member = state.member(id) else { return nil }
            return Chat.Typer(name: member.name, tone: Handle.tone(for: id))
        }
        chats[index].typers = typers
        chats[index].typing = !typers.isEmpty
    }

    /// "Alice is typing", "Alice and Bob are typing", "Alice, Bob and 2 others are typing".
    static func typingLine(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return "\(names[0]) is typing\u{2026}"
        case 2: return "\(names[0]) and \(names[1]) are typing\u{2026}"
        case 3: return "\(names[0]), \(names[1]) and \(names[2]) are typing\u{2026}"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) others are typing\u{2026}"
        }
    }

    /// One status for a message to many: as far as the furthest any member has got (read by anyone shows read, delivered to
    /// anyone shows delivered). Someone who never gets it (an account that is gone, a
    /// phone that was reset) must not hold everyone else's message at "sent" for ever; the info page shows each person.
    static func groupStatus(of message: Message, members: [GroupPerson], me: String?) -> MessageStatus {
        let others = members.filter { $0.accountID != me }
        guard !others.isEmpty else { return .sent }
        let states = others.map { message.receipts[$0.accountID] }
        let reached = states.compactMap { $0 }.filter { $0 != .failed }
        if reached.isEmpty { return states.allSatisfy { $0 == .failed } ? .failed : message.status }
        switch reached.map(\.rank).max() ?? 1 {
        case 3...: return .read
        case 2: return .delivered
        default: return .sent
        }
    }

    func applyGroupReceipt(from accountID: String, messageID: String, status: MessageStatus) {
        guard let uuid = UUID(uuidString: messageID) else { return }
        for index in chats.indices where chats[index].groupID != nil {
            guard chats[index].messages.contains(where: { $0.id == uuid && $0.outgoing }) else { continue }
            guard groups[chats[index].groupID ?? ""]?.state.contains(accountID) == true else { return }
            recordReceipt(status, from: accountID, messageID: uuid, in: chats[index].id)
            return
        }
    }

    /// The chat is open: what others wrote counts as read, and each writer is told.
    func markGroupRead(_ chatID: Chat.ID) {
        guard let index = chats.firstIndex(where: { $0.id == chatID }) else { return }
        var byWriter: [String: [String]] = [:]
        for m in chats[index].messages.indices where !chats[index].messages[m].outgoing {
            startClock(&chats[index].messages[m])
            guard chats[index].messages[m].status != .read, case .text = chats[index].messages[m].body,
                  let writer = chats[index].messages[m].senderID else { continue }
            byWriter[writer, default: []].append(chats[index].messages[m].id.uuidString)
            chats[index].messages[m].status = .read
        }
        if messenger.isLive, let groupID = chats[index].groupID, let state = groups[groupID]?.state, !byWriter.isEmpty {
            let all = byWriter.values.flatMap { $0 }
            Task { await messenger.syncToOtherDevices(Payload(kind: .read, ids: all, group: state.reference, synced: true)) }
        }
        guard readReceipts else { return }
        for (writer, ids) in byWriter { sendReceipt(.read, ids: ids, to: writer) }
    }
}

// MARK: - Photos and files

extension AppModel {
    /// Videos and files up to this size are fetched as soon as the message arrives. Bigger ones wait to be asked for. Pictures are
    /// always fetched.
    static let autoDownloadLimit = 10_000_000

    /// Sends photos or files, with a caption on the first message. More than ten go as several messages.
    func sendFiles(_ files: [PickedFile], caption: String, to chatID: Chat.ID, viewOnce: Bool = false) {
        // A view-once picture is sent alone: no message goes with it, whatever the caller passes.
        let caption = viewOnce ? "" : caption
        let files = !viewOnce ? files : files.map { file -> PickedFile in
            var file = file
            if file.description.kind == .image || file.description.kind == .video { file.description.viewOnce = true }
            return file
        }
        guard let service = attachmentService, messenger.isLive, let chat = chat(chatID), !chat.removed, !files.isEmpty else { return }
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Limits.fits(text) else { attachmentProblem = AccountError.messageTooLong.localizedDescription; return }
        let size = Clean.maxAttachmentsPerMessage
        // One message after another, so they arrive in order.
        var previous: Task<Void, Never>?
        for start in stride(from: 0, to: files.count, by: size) {
            previous = sendFileMessage(Array(files[start..<min(start + size, files.count)]), caption: start == 0 ? text : "",
                                       to: chatID, service: service, after: previous)
        }
    }

    @discardableResult
    private func sendFileMessage(_ files: [PickedFile], caption: String, to chatID: Chat.ID, service: AttachmentService,
                                 after previous: Task<Void, Never>?) -> Task<Void, Never>? {
        guard let chat = chat(chatID) else { return nil }
        let time = Date().formatted(date: .omitted, time: .shortened)
        var message = Message(body: .text(caption), outgoing: true, time: time, status: .sending)
        message.attachments = files.map { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int) ?? 0
            return Attachment(pointer: .placeholder(for: file.description, size: size), state: .uploading)
        }
        message.expiresIn = chat.groupID.flatMap { groups[$0]?.state.timer } ?? chat.disappearing.seconds
        message.sentAt = now()
        let messageID = message.id
        let localIDs = message.attachments.map(\.localID)
        update(chatID) { chat in
            chat.messages.append(message)
            reviewGate.noteMessage(now())
            chat.preview = caption.isEmpty ? AttachmentPointer.summary(of: message.attachments.map(\.pointer)) : caption
            chat.time = time
        }
        return Task {
            var uploaded: [Int: UploadedFile] = [:]
            await previous?.value
            do {
                try await withThrowingTaskGroup(of: (Int, UploadedFile).self) { group in
                    for (index, file) in files.enumerated() {
                        group.addTask { (index, try await service.upload(file.url, as: file.description)) }
                    }
                    for try await (index, file) in group {
                        uploaded[index] = file
                        update(chatID) { chat in
                            guard let m = chat.messages.firstIndex(where: { $0.id == messageID }),
                                  let a = chat.messages[m].attachments.firstIndex(where: { $0.localID == localIDs[index] }) else { return }
                            chat.messages[m].attachments[a].pointer = file.pointer
                            chat.messages[m].attachments[a].deleteToken = file.deleteToken
                            chat.messages[m].attachments[a].state = .ready
                        }
                    }
                }
            } catch {
                // Whatever did go up is taken back, and the message goes: it was never sent.
                for file in uploaded.values { Task { try? await service.delete(id: file.pointer.id, token: file.deleteToken) } }
                for file in uploaded.values { service.forget(file.pointer) }
                update(chatID) { $0.messages.removeAll { $0.id == messageID } }
                attachmentProblem = Self.describe(uploadError: error)
                AppLog.error("attachments", "Files were not sent: \(error)")
                return
            }
            // Notes are for the person alone: the files are kept, and nothing is sent to anyone.
            if chat.isNotes {
                setStatus(.sent, of: messageID, in: chatID)
                return
            }
            var payload = Payload(kind: .text, text: caption, id: messageID.uuidString, expires: message.expiresIn)
            payload.attachments = files.indices.compactMap { uploaded[$0]?.pointer }
            if let groupID = chat.groupID, let state = groups[groupID]?.state {
                payload.group = state.reference
                sendToMembers(payload, state: state, messageID: messageID, chatID: chatID)
            } else if let accountID = chat.contact?.accountID {
                do {
                    try await messenger.send(payload, to: accountID)
                    setStatus(.sent, of: messageID, in: chatID)
                } catch {
                    update(chatID) { chat in
                        guard let m = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
                        chat.messages[m].status = .failed
                        reviewGate.noteProblem(now())
                    }
                    if case AccountError.safetyNumberChanged = error { flagSafetyNumberChanged(in: chatID) }
                }
            }
        }
    }

    private static func describe(uploadError error: Error) -> String {
        switch error {
        case AttachmentError.tooLarge: return "That file is too large. The limit is 100 MB."
        case AttachmentError.storageOff: return "Sending files isn't available right now."
        case AttachmentError.storageRefused: return "The file storage turned the file away. Try again in a moment."
        case AccountError.rateLimited(let wait): return AccountError.rateLimited(retryAfter: wait).localizedDescription
        default: return "Couldn't send the file. Check your connection and try again."
        }
    }

    // MARK: Fetching

    /// Fetches the files of a message that arrived, unless one is large: that waits to be asked for.
    func downloadFiles(of messageID: Message.ID, in chatID: Chat.ID, force: Bool = false) {
        guard let service = attachmentService, let message = chat(chatID)?.messages.first(where: { $0.id == messageID }) else { return }
        for attachment in message.attachments where attachment.state == .waiting || attachment.state == .failed {
            let pointer = attachment.pointer
            if service.isCached(pointer) { setFile(.ready, id: attachment.id, of: messageID, in: chatID); continue }
            // Anything over 10 MB, a picture too, waits to be asked for: a modified app cannot make a phone fetch a gigabyte.
            guard force || pointer.storedSize <= Self.autoDownloadLimit else { continue }
            setFile(.downloading, id: attachment.id, of: messageID, in: chatID)
            Task {
                do {
                    _ = try await service.fetch(pointer)
                    setFile(.ready, id: attachment.id, of: messageID, in: chatID)
                } catch AttachmentError.expired {
                    setFile(.expired, id: attachment.id, of: messageID, in: chatID)
                } catch {
                    AppLog.error("attachments", "A file could not be fetched: \(type(of: error))")
                    setFile(.failed, id: attachment.id, of: messageID, in: chatID)
                }
            }
        }
    }

    /// The person tapped a file that waited or failed.
    func retryDownload(of messageID: Message.ID, in chatID: Chat.ID) { downloadFiles(of: messageID, in: chatID, force: true) }

    /// After a restart: anything not yet fetched is looked at again.
    func resumeDownloads() {
        guard attachmentService != nil else { return }
        for chat in chats {
            for message in chat.messages where message.attachments.contains(where: { $0.state == .waiting || $0.state == .downloading }) {
                downloadFiles(of: message.id, in: chat.id)
            }
        }
    }

    private func setFile(_ state: Attachment.State, id: String, of messageID: Message.ID, in chatID: Chat.ID) {
        update(chatID) { chat in
            guard let m = chat.messages.firstIndex(where: { $0.id == messageID }),
                  let a = chat.messages[m].attachments.firstIndex(where: { $0.id == id }) else { return }
            chat.messages[m].attachments[a].state = state
        }
    }

    // MARK: Taking files away

    /// The files of messages that are going stop being kept on this phone.
    /// A view-once picture was looked at and closed: it is gone from this phone, and the sender is told.
    func finishViewOnce(_ attachment: Attachment, messageID: Message.ID, in chatID: Chat.ID) {
        // Used up when it opens, not when it is closed. Asked more than once is harmless.
        guard chat(chatID)?.messages.first(where: { $0.id == messageID })?.attachments.first(where: { $0.id == attachment.id })?.state != .expired else { return }
        var sender: String?
        update(chatID) { chat in
            guard let m = chat.messages.firstIndex(where: { $0.id == messageID }),
                  let a = chat.messages[m].attachments.firstIndex(where: { $0.id == attachment.id }) else { return }
            chat.messages[m].attachments[a].state = .expired
            sender = chat.messages[m].senderID ?? chat.contact?.accountID
        }
        attachmentService?.forget(attachment.pointer)
        if let sender { sendReceipt(.viewed, ids: [messageID.uuidString], to: sender) }
        persist()
    }

    func forgetFiles(in messages: [Message]) {
        guard let service = attachmentService else { return }
        for message in messages { for attachment in message.attachments { service.forget(attachment.pointer) } }
    }

    /// Every file this phone put in storage, from every chat, and the ones already waiting to be removed.
    /// Best effort and never longer than a few seconds: deleting the account must not hang on a slow network.
    func removeAllOwnFiles() async {
        guard let service = attachmentService else { return }
        var entries: [String: Data] = [:]
        for chat in chats {
            for message in chat.messages where message.outgoing {
                for attachment in message.attachments {
                    if let token = attachment.deleteToken, !attachment.pointer.id.isEmpty { entries[attachment.pointer.id] = token }
                }
            }
        }
        for pending in fileDeletes { entries[pending.id] = pending.token }
        guard !entries.isEmpty else { return }
        await withTaskGroup(of: Bool.self) { group in
            for (id, token) in entries { group.addTask { try? await service.delete(id: id, token: token); return true } }
            // The timer returns false: when it fires, whatever is still running is not waited for.
            group.addTask { try? await Task.sleep(for: .seconds(10)); return false }
            var done = 0
            for await wasDelete in group {
                guard wasDelete else { break }
                done += 1
                if done == entries.count { break }
            }
            group.cancelAll()
        }
        fileDeletes = []
        AppLog.info("attachments", "Files removed with the account")
    }

    /// Our own files come out of storage now: the message was deleted for everyone.
    func takeBackFiles(of message: Message) {
        guard let service = attachmentService, message.outgoing else { return }
        for attachment in message.attachments {
            guard let token = attachment.deleteToken, !attachment.pointer.id.isEmpty else { continue }
            fileDeletes.removeAll { $0.id == attachment.pointer.id }
            let id = attachment.pointer.id
            Task { try? await service.delete(id: id, token: token) }
        }
    }

    /// When the other person has read a message of ours that disappears, and it has now vanished from their phone too,
    /// nobody can read its files again: the key was in the message. So the file comes out of storage then. Only in a
    /// chat with one person: in a group, what we would have to tell the server would say how many people are in it.
    func scheduleFileDeletes(for message: Message, in chat: Chat) {
        guard chat.groupID == nil, message.outgoing, let seconds = message.expiresIn else { return }
        for attachment in message.attachments {
            guard let token = attachment.deleteToken, !attachment.pointer.id.isEmpty,
                  !fileDeletes.contains(where: { $0.id == attachment.pointer.id }) else { continue }
            // When they read it its countdown started: that long from now, and a little for slow clocks.
            fileDeletes.append(PendingFileDelete(id: attachment.pointer.id, token: token, at: now().addingTimeInterval(seconds + 3_600)))
        }
    }

    /// Takes the files whose time has come out of storage. At most once a minute, and a failure is tried again.
    func runFileDeletes(force: Bool = false) {
        guard let service = attachmentService, !fileDeletes.isEmpty,
              force || now().timeIntervalSince(lastFileDeleteRun) >= 60 else { return }
        lastFileDeleteRun = now()
        let due = fileDeletes.filter { $0.at <= now() }
        for entry in due {
            Task {
                do {
                    try await service.delete(id: entry.id, token: entry.token)
                    fileDeletes.removeAll { $0.id == entry.id }
                } catch {
                    AppLog.error("attachments", "A file could not be taken out of storage yet")
                }
            }
        }
    }
}

// MARK: - Backups

enum BackupState: Equatable { case idle, working, failed }

extension AppModel {
    /// Whether this phone has a Recovery Key, which backups are locked with.
    var hasRecoveryKey: Bool { recovery.hasKey }

    static func describe(backup date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday, \(time)" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Once a day, if backups are on. A failure is tried again after an hour.
    func backUpIfDue() {
        guard backupsOn, phase == .main, backupState != .working, hasRecoveryKey else { return }
        let current = now()
        guard current.timeIntervalSince(lastBackupAttempt) >= 3_600,
              lastBackupAt.map({ current.timeIntervalSince($0) >= 86_400 }) ?? true else { return }
        Task { await backUpNow() }
    }

    /// Sends a fresh backup. With nothing changed since the last one, it only notes that the backup is current.
    func backUpNow() async {
        guard backupState != .working else { return }
        guard hasRecoveryKey else { backupState = .failed; return }
        guard !loading else { return }
        backupState = .working
        lastBackupAttempt = now()
        let data = backupData
        do {
            // Sorted, so the same chats always give the same fingerprint.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let digest = Data(SHA256.hash(data: try encoder.encode(data)))
            // Nothing new since the last one that went up: the stored copy is already right.
            if digest != lastBackupDigest || lastBackupAt == nil { try await backups.upload(data) }
            lastBackupDigest = digest
            lastBackupAt = now()
            defaults.set(lastBackupAt, forKey: Key.lastBackup)
            lastBackup = Self.describe(backup: lastBackupAt!, now: now())
            backupState = .idle
            // Only now that a copy is stored under the current words does the one under the words before go.
            if !isLinkedDevice { await removeBackupUnderEarlierWords() }
        } catch {
            AppLog.error("backup", "A backup was not sent: \(error)")
            backupState = .failed
        }
    }

    /// Backups switched off: the stored copy goes at once.
    func stopBackups() async {
        await backups.delete()
        await removeBackupUnderEarlierWords()
        lastBackupAt = nil
        lastBackupDigest = nil
        defaults.removeObject(forKey: Key.lastBackup)
        lastBackup = "Never"
        backupState = .idle
    }

    /// A file of the backup, locked with the Recovery Key, for the person to keep on their own phone or in iCloud Drive.
    func exportBackupFile() throws -> URL {
        let sealed = try backups.sealed(backupData)
        let stamp = now().formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory.appending(path: "WireDog-backup-\(stamp).wpbackup")
        try sealed.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        return url
    }
}

// MARK: - Search

/// One message that matches a search, with a short piece of it around the match.
struct MessageHit: Identifiable, Equatable {
    var id: Message.ID { messageID }
    let messageID: Message.ID
    let chatID: Chat.ID
    let chatName: String
    let snippet: String
    /// Where the match starts inside `snippet`, so the screen can mark it.
    let matchRange: Range<String.Index>
    let time: String
    let outgoing: Bool
}

extension AppModel {
    static let shortestSearch = 2

    /// Messages on this phone that contain the words, newest first. Looks only at what is already here: nothing
    /// is sent anywhere and the search is not kept.
    func searchMessages(_ query: String, limit: Int = 40) -> [MessageHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= Self.shortestSearch else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var hits: [MessageHit] = []
        for chat in chats where !chat.removed {
            for message in chat.messages.reversed() {
                let text: String
                switch message.body {
                case .text(let body): text = ([body] + message.attachments.compactMap(\.pointer.fileName)).joined(separator: " ")
                default: continue
                }
                let flat = text.components(separatedBy: .newlines).joined(separator: " ")
                guard let found = flat.range(of: needle, options: options) else { continue }
                let (snippet, range) = Self.snippet(of: flat, around: found)
                hits.append(MessageHit(messageID: message.id, chatID: chat.id, chatName: chat.shownName, snippet: snippet,
                                       matchRange: range, time: message.time, outgoing: message.outgoing))
            }
        }
        // Newest first across chats, by when each was sent or received; chats without times keep their order.
        hits.sort { (sent($0) ?? .distantPast) > (sent($1) ?? .distantPast) }
        return Array(hits.prefix(limit))
    }

    private func sent(_ hit: MessageHit) -> Date? {
        chat(hit.chatID)?.messages.first(where: { $0.id == hit.messageID })?.sentAt
    }

    /// About 30 characters before the match and 60 after, with dots where it was cut.
    static func snippet(of text: String, around match: Range<String.Index>) -> (String, Range<String.Index>) {
        let start = text.index(match.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        var piece = String(text[start..<end])
        let lead = start > text.startIndex ? "..." : ""
        let tail = end < text.endIndex ? "..." : ""
        let offset = text.distance(from: start, to: match.lowerBound)
        let length = text.distance(from: match.lowerBound, to: match.upperBound)
        piece = lead + piece + tail
        let from = piece.index(piece.startIndex, offsetBy: lead.count + offset)
        let to = piece.index(from, offsetBy: length)
        return (piece, from..<to)
    }

    /// Who has a group message reached? Each member with how far it got, most advanced first.
    func memberStatuses(of message: Message, in chat: Chat) -> [(person: GroupPerson, status: MessageStatus?)] {
        guard let id = chat.groupID, let state = groups[id]?.state else { return [] }
        let me = myAccountID
        return state.members.filter { $0.accountID != me }
            .map { ($0, message.receipts[$0.accountID]) }
            .sorted { ($0.1?.rank ?? -1) > ($1.1?.rank ?? -1) }
    }
}

// MARK: - Profile photos

extension AppModel {
    /// Our own photo, if we have set one.
    var profilePhoto: Data? { avatars.photo(for: Self.ownPhotoKey) }

    /// What goes in a backup: the saved chats and the photos of the people we know.
    var backupData: ArchiveData {
        var data = archiveData.forBackup()
        let others = avatars.all().filter { $0.key != Self.ownPhotoKey }
        data.avatars = others.isEmpty ? nil : others
        return data
    }

    /// A picture ready to draw for this person (nil for no photo), kept so it is decoded once.
    func avatarImage(for id: String?) -> UIImage? {
        _ = photoVersion
        guard let id else { return nil }
        if let cached = imageCache[id] { return cached }
        guard let data = avatars.photo(for: id), let image = UIImage(data: data) else { return nil }
        imageCache[id] = image
        return image
    }

    func photo(for accountID: String) -> Data? { avatars.photo(for: accountID) }

    func storePhoto(_ data: Data, for accountID: String) {
        guard Clean.avatar(data) != nil, !isBlocked(accountID) else { return }
        avatars.save(data, for: accountID)
        imageCache[accountID] = nil
        photoVersion += 1
    }

    func removePhoto(for accountID: String) {
        avatars.remove(accountID)
        imageCache[accountID] = nil
        photoVersion += 1
    }

    /// Sets or takes away our own photo and tells everyone we know, each in a sealed message of its own.
    func setProfilePhoto(_ data: Data?) {
        if let data {
            guard Clean.avatar(data) != nil else { return }
            avatars.save(data, for: Self.ownPhotoKey)
        } else {
            avatars.remove(Self.ownPhotoKey)
        }
        imageCache[Self.ownPhotoKey] = nil
        photoVersion += 1
        recordChanged()
        notePreference("photo", data == nil ? "0" : "1", avatar: data)
        guard phase == .main, messenger.isLive else { return }
        let payload = data.map { Payload(kind: .profile, avatar: $0) } ?? Payload(kind: .profile, removeAvatar: true)
        let people = peopleWhoKnowYouList
        Task { for accountID in people { try? await messenger.send(payload, to: accountID) } }
    }

    /// Our photo, to one person: after they accept, so a stranger never gets it.
    func sendProfilePhoto(to accountID: String) {
        guard messenger.isLive, !isBlocked(accountID), let photo = profilePhoto else { return }
        Task { try? await messenger.send(Payload(kind: .profile, avatar: photo), to: accountID) }
    }
}

// MARK: - Link previews

extension AppModel {
    /// A preview to send: only when the setting is on and the address is really in the text.
    func usable(_ preview: LinkPreview?, in text: String) -> LinkPreview? {
        guard linkPreviewsOn else { return nil }
        return Clean.linkPreview(preview, in: text)
    }

    /// The card for the first web address in what is being typed. Nil if the setting is off, there is no address, or
    /// the page offers nothing. This is the one place the phone contacts a website, and only for the sender.
    func makePreview(for text: String) async -> LinkPreview? {
        guard linkPreviewsOn, let url = LinkPreviewRules.firstURL(in: text), LinkPreviewRules.isFetchable(url),
              Clean.linkIsShown(url.absoluteString, in: text) else { return nil }
        return await previewFetcher.preview(for: url)
    }
}

// MARK: - Asking for a rating

extension AppModel {
    /// Called when the chat list has been showing for a moment. Sets `reviewRequestPending` only if the app is
    /// unlocked, nothing else is going on, and the on-phone counts say it is a good time.
    func reviewMoment(allowed: Bool = AppConfig.asksForReviews) {
        guard allowed, phase == .main, !appIsLocked, call == nil, openChatID == nil, !reviewRequestPending,
              reviewGate.shouldAsk(now(), version: Self.appVersion) else { return }
        reviewRequestPending = true
    }

    /// The system's rating prompt was asked for. It decides itself whether to show, and limits how often.
    func reviewWasRequested() {
        reviewGate.noteAsked(now(), version: Self.appVersion)
        reviewRequestPending = false
        AppLog.info("review", "Asked the system to offer a rating")
    }

    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1" }
}

// MARK: - Moving to a new phone

extension AppModel {
    /// Everything the new phone needs, from this one. Messages the notification extension read are brought in first.
    func makeTransferBundle() throws -> TransferBundle {
        applyWaiting()
        let state = try transfer.exportState()
        var photos = avatars.all()
        photos[Self.ownPhotoKey] = profilePhoto
        return TransferBundle(
            account: state.account, protocolState: state.protocolState, recoveryKey: state.recoveryKey,
            archive: archiveData, avatars: photos.compactMapValues { $0 },
            settings: TransferSettings(
                displayName: profile.displayName, handle: profile.handle, readReceipts: readReceipts, typingIndicators: typingIndicators,
                defaultTimer: defaultTimer.stored, appLock: appLock, hideInSwitcher: hideInSwitcher, maximumPrivacy: maximumPrivacy,
                backupsOn: backupsOn, linkPreviewsOn: linkPreviewsOn, notificationPreview: notificationPreview.rawValue))
    }

    /// The new phone takes in what the old one sent and checks it is all there. It does NOT start using the account:
    /// that waits until the old phone says it has let go (`activateTransferredAccount`).
    func stageTransferBundle(_ bundle: TransferBundle) throws {
        guard bundle.version == TransferBundle.currentVersion else { throw TransferError.unsupported }
        let sent = DeviceState(account: bundle.account, protocolState: bundle.protocolState, recoveryKey: bundle.recoveryKey)
        try transfer.importState(sent)
        profile = Profile(displayName: bundle.settings.displayName, handle: bundle.settings.handle)
        let s = bundle.settings
        readReceipts = s.readReceipts; typingIndicators = s.typingIndicators
        defaultTimer = DisappearingTimer(stored: s.defaultTimer)
        appLock = s.appLock; hideInSwitcher = s.hideInSwitcher; maximumPrivacy = s.maximumPrivacy
        linkPreviewsOn = s.linkPreviewsOn
        defaults.set(s.backupsOn, forKey: Key.backups)
        notificationPreview = NotificationPreview(rawValue: s.notificationPreview) ?? .full
        avatars.clear()
        imageCache = [:]
        for (id, photo) in bundle.avatars where Clean.avatar(photo) != nil { avatars.save(photo, for: id) }
        photoVersion += 1
        archive.save(bundle.archive)
        load()
        // Read it all back before saying it worked.
        let held = try transfer.exportState()
        guard held.account == bundle.account, held.recoveryKey == bundle.recoveryKey,
              chats.count == bundle.archive.chats.count + (bundle.archive.groupChats?.count ?? 0) else {
            throw TransferError.refused("Something didn't save on this device. Nothing was moved.")
        }
        AppLog.info("transfer", "Account received, waiting for the old phone to let go")
    }

    /// The old phone has let go, so this one carries on as the account.
    func activateTransferredAccount() {
        finishOnboarding()
        backupsOn = backupsOnAfterTransfer
        AppLog.info("transfer", "Account moved to this phone")
    }

    /// The old phone: the account is on the new one. Everything here goes, and nothing is sent to the server, so the
    /// account itself and its handle are untouched.
    func finishMovingAway() {
        TempFiles.clearAll()
        transfer.eraseState()
        SupportDesk.shared.reset()
        avatars.clear()
        imageCache = [:]
        try? FileManager.default.removeItem(at: AttachmentCache().folder)
        for key in [Key.onboarded, Key.profile, Key.backups, Key.lastBackup, Key.pushUploaded, Key.voipUploaded] { defaults.removeObject(forKey: key) }
        backupsOn = false
        lastBackupAt = nil
        lastBackup = "Never"
        fileDeletes = []
        waiting = [:]
        clearSignInTrouble()
        defaults.removeObject(forKey: Key.restorePending)
        photoVersion += 1
        transferInProgress = false
        chats = []; requests = []; calls = []; devices = []; pending = [:]; contacts = [:]; groups = [:]
        let name = NameGenerator.suggest()
        profile = Profile(displayName: name, handle: Handle.generate(displayName: name))
        phase = .onboarding
        // Last, because clearing the chats above saves an empty list.
        archive.clear()
        AppLog.info("transfer", "Account moved away from this phone")
    }

    /// Leaves this phone without touching the account on the server: a last backup if they are on, the push token removed
    /// so the old account stops sending alerts here, then the same local erase as handing the account to another phone.
    func signOutKeepingAccount() async {
        AppLog.info("account", "Signing out of this device")
        if backupsOn && hasRecoveryKey && !isLinkedDevice { await backUpNow() }
        if messenger.isLive {
            try? await messenger.setVoipToken(nil, sandbox: pushSandbox)
            try? await messenger.setPushToken(nil, sandbox: pushSandbox)
        }
        directoryStore?.clear()
        receiptedStore?.clear()
        shareStore?.clear()
        Notifications.unregisterFromApplePush()
        UIApplication.shared.applicationIconBadgeNumber = 0
        finishMovingAway()
    }

    /// The new phone has saved an account it must not use yet. Kept across a restart so the person can finish or start over.
    var hasStagedTransfer: Bool { defaults.bool(forKey: "transferStaged") }
    func markTransferStaged(_ staged: Bool) { defaults.set(staged, forKey: "transferStaged") }

    /// Takes back what a transfer wrote on this (new) phone, when the old phone did not let go or the person starts over.
    func discardStagedTransfer() {
        transfer.eraseState()
        avatars.clear()
        imageCache = [:]
        archive.clear()
        defaults.removeObject(forKey: Key.backups)
        markTransferStaged(false)
        chats = []; requests = []; pending = [:]; contacts = [:]; groups = [:]
        photoVersion += 1
        let name = NameGenerator.suggest()
        profile = Profile(displayName: name, handle: Handle.generate(displayName: name))
    }

    /// Whether backups were on, so the new phone carries on with them.
    private var backupsOnAfterTransfer: Bool { defaults.bool(forKey: Key.backups) }
}

// MARK: - Key transparency

extension AppModel {
    /// Once at the start and then about every six hours: checks this account's own entry in the public key list and
    /// that the list has not been rolled back or split.
    func checkTransparencyIfDue() {
        guard phase == .main, !transferInProgress, now().timeIntervalSince(lastTransparencyCheck) >= 6 * 3_600 else { return }
        lastTransparencyCheck = now()
        Task {
            await messenger.checkTransparency()
            refreshTransparency()
        }
    }

    /// Brings the alerts up to date. Called after a check, and after messages from other people were read.
    func refreshTransparency() {
        let found = messenger.transparencyAlerts()
        if found != transparencyAlerts { transparencyAlerts = found }
    }

    func transparencyStatus(for accountID: String?) -> TransparencyStatus {
        guard let accountID else { return .unverified }
        return messenger.transparencyStatus(for: accountID)
    }

    func dismissTransparencyAlert(_ id: String) {
        messenger.dismissTransparencyAlert(id)
        refreshTransparency()
    }
}


// MARK: - This person's other devices

extension AppModel {
    /// Something from this person's own other device (an iPad, a Mac, a second phone).
    func receiveOwn(_ item: Incoming) {
        let payload = item.payload
        AppLog.info("sync", "From another device: \(payload.kind.rawValue)")
        switch payload.kind {
        case .devicesChanged:
            if payload.text == "added" { deviceAlert = .newDeviceLinked(kind: payload.name ?? "device") }
            Task {
                await messenger.refreshOwnDevices()
                await loadDevices()
            }
        case .text, .edit, .react, .delete, .timer, .request, .accept, .read:
            guard payload.synced == true else { return }
            applyTranscript(payload)
        case .callEnd:
            if let signal = payload.call, signal.reason == .handledElsewhere { callManager.handledElsewhere(signal) }
        case .preferences:
            applyPreferences(payload)
        case .recoveryKey:
            // Words another of our devices made. Taken only if the server says they are the current ones.
            guard let secret = payload.recoveryKey, secret != recovery.currentSecret else { break }
            Task {
                guard await recovery.adopt(secret) else { return }
                lastRecord = nil
                lastBackupAt = nil
                lastBackupDigest = nil
                if backupsOn && !isLinkedDevice { await backUpNow() }
            }
        default:
            break
        }
    }

    private func transcriptChat(_ payload: Payload) -> Int? {
        if let groupID = payload.group?.id { return groupChatIndex(groupID) }
        guard let peer = payload.syncedTo else { return nil }
        return chats.firstIndex { $0.contact?.accountID == peer && $0.groupID == nil }
    }

    /// Shows here what the person did on another of their devices, as if they had done it here.
    private func applyTranscript(_ payload: Payload) {
        switch payload.kind {
        case .request:
            // A request sent from the other device: waiting for an answer here too, so their "yes" opens the chat here as well.
            guard let peer = payload.syncedTo, let info = payload.peer, transcriptChat(payload) == nil, pending[peer] == nil else { return }
            pending[peer] = ArchivedPerson(name: info.name, tone: Handle.tone(for: peer), age: .unknown, handle: info.handle,
                                           requestedAt: Date(), message: payload.text ?? "")
        case .accept:
            guard let peer = payload.syncedTo,
                  let request = requests.first(where: { $0.accountID == peer && $0.groupState == nil }) else { return }
            accept(request, announce: false)
        case .text:
            guard let id = payload.id, let uuid = UUID(uuidString: id), let index = transcriptChat(payload),
                  !chats[index].messages.contains(where: { $0.id == uuid }) else { return }
            let text = payload.text ?? ""
            let files = payload.attachments ?? []
            guard !text.isEmpty || !files.isEmpty else { return }
            let sent = payload.at.map(Date.init(timeIntervalSince1970:)) ?? now()
            let time = sent.formatted(date: .omitted, time: .shortened)
            var message = Message(id: uuid, body: .text(text), outgoing: true, time: time, status: .sent)
            if let quoted = payload.quoteText, !quoted.isEmpty {
                // From the other device's side, "mine" means a message of the person's own.
                message.quote = Message.Quote(author: payload.quoteMine == true ? "You" : chats[index].shownName,
                                              text: String(quoted.prefix(Self.quoteLength)), id: payload.quoteID.flatMap(UUID.init))
            }
            message.linkPreview = Clean.linkPreview(payload.linkPreview, in: text)
            message.attachments = files.map { Attachment(pointer: $0, state: attachmentService?.isCached($0) == true ? .ready : .waiting) }
            message.sentAt = sent
            message.expiresIn = (payload.expires ?? 0) > 0 ? payload.expires : nil
            startClock(&message)
            chats[index].messages.append(message)
            chats[index].preview = chats[index].groupID != nil ? "You: \(text.isEmpty ? AttachmentPointer.summary(of: files) : text)"
                                                              : (text.isEmpty ? AttachmentPointer.summary(of: files) : text)
            chats[index].time = time
            if !files.isEmpty { downloadFiles(of: message.id, in: chats[index].id) }
            AppLog.info("sync", "A message sent from another device was added")
        case .edit:
            guard let id = payload.id, let uuid = UUID(uuidString: id), let index = transcriptChat(payload),
                  let m = chats[index].messages.firstIndex(where: { $0.id == uuid && $0.outgoing }),
                  case .text = chats[index].messages[m].body, let text = payload.text, !text.isEmpty else { return }
            chats[index].messages[m].body = .text(text)
            chats[index].messages[m].edited = true
            chats[index].messages[m].editCount += 1
            chats[index].preview = Self.lastPreview(chats[index])
        case .react:
            guard let id = payload.id, let uuid = UUID(uuidString: id), let index = transcriptChat(payload),
                  let m = chats[index].messages.firstIndex(where: { $0.id == uuid }), case .text = chats[index].messages[m].body else { return }
            chats[index].messages[m].reaction = nil
            let emoji = payload.text ?? ""
            if let mine = chats[index].messages[m].reactions.firstIndex(where: { $0.mine }) {
                if emoji.isEmpty { chats[index].messages[m].reactions.remove(at: mine) }
                else { chats[index].messages[m].reactions[mine].emoji = emoji }
            } else if !emoji.isEmpty {
                chats[index].messages[m].reactions.append(Message.Reaction(emoji: emoji, mine: true, by: nil))
            }
        case .delete:
            guard let index = transcriptChat(payload) else { return }
            for id in payload.ids ?? [] {
                guard let uuid = UUID(uuidString: id),
                      let m = chats[index].messages.firstIndex(where: { $0.id == uuid && $0.outgoing }) else { continue }
                forgetFiles(in: [chats[index].messages[m]])
                chats[index].messages[m].body = .deleted
                chats[index].messages[m].reaction = nil
                chats[index].messages[m].quote = nil
                chats[index].messages[m].attachments = []
            }
            chats[index].preview = Self.lastPreview(chats[index])
        case .timer:
            guard let index = transcriptChat(payload), chats[index].groupID == nil else { return }
            let timer = DisappearingTimer(seconds: payload.expires)
            guard timer != chats[index].disappearing else { return }
            chats[index].disappearing = timer
            chats[index].messages.append(Message.notice(Self.timerNotice(timer, by: "You")))
        case .read:
            guard let index = transcriptChat(payload) else { return }
            var cleared = 0
            for id in payload.ids ?? [] {
                guard let uuid = UUID(uuidString: id),
                      let m = chats[index].messages.firstIndex(where: { $0.id == uuid && !$0.outgoing }),
                      chats[index].messages[m].status != .read else { continue }
                chats[index].messages[m].status = .read
                startClock(&chats[index].messages[m])
                cleared += 1
            }
            chats[index].unread = max(0, chats[index].unread - cleared)
        default:
            break
        }
    }
}

// MARK: - Linked devices

extension AppModel {
    /// This device is not the phone the account was made on.
    var isLinkedDevice: Bool { deviceRegistry.deviceNumber != 1 }

    /// About every ten minutes: looks for devices linked or removed meanwhile, and refreshes the list.
    func refreshDevicesIfDue() {
        guard phase == .main, messenger.isLive, now().timeIntervalSince(lastDeviceRefresh) > 600 else { return }
        lastDeviceRefresh = now()
        Task {
            await messenger.refreshOwnDevices()
            await loadDevices()
        }
    }

    /// Reads the device list from the server.
    func loadDevices() async {
        guard phase == .main, messenger.isLive else { return }
        let attempts = restoreAttempts
        do {
            devices = try await deviceRegistry.list()
            signInWorked(since: attempts)
        }
        catch let error as AccountError where error == .signedOut || error == .unauthorized { signInWasRefused(error) }
        catch { AppLog.error("devices", "Couldn't read the device list: \(type(of: error))") }
    }

    /// Signs another device out. It finds out the next time it opens, and erases what it holds.
    func removeDevice(_ device: LinkedDevice) async throws {
        guard let number = device.number, !device.thisDevice else { return }
        try await deviceRegistry.remove(number: number)
        devices.removeAll { $0.number == number }
        // The others are told, so the list is right everywhere.
        await messenger.refreshOwnDevices()
        await messenger.syncToOtherDevices(Payload(kind: .devicesChanged, name: device.name, text: "removed"))
        AppLog.info("devices", "A device was signed out")
    }

    /// This device was signed out by another of the person's devices. What it holds is erased.
    func removedFromAccount() {
        guard phase == .main, ban == nil else { return }
        AppLog.info("devices", "This device was signed out by another device")
        messenger.reset()
        deviceTransferEraseForRemoval()
        recovery.forgetKey()
        signOut()
        archive.clear()
    }

    private func deviceTransferEraseForRemoval() { transfer.eraseState() }

    /// The phone: everything a new device needs, once the person has approved. The account stays here.
    func makeLinkBundle() async throws -> TransferBundle {
        applyWaiting()
        let seed = try await deviceRegistry.makeSeed()
        var photos = avatars.all()
        photos[Self.ownPhotoKey] = profilePhoto
        return TransferBundle(
            account: try JSONEncoder().encode(seed), protocolState: Data(), recoveryKey: nil,
            archive: linkedArchive, avatars: photos.compactMapValues { $0 },
            settings: TransferSettings(
                displayName: profile.displayName, handle: profile.handle, readReceipts: readReceipts, typingIndicators: typingIndicators,
                defaultTimer: defaultTimer.stored, appLock: appLock, hideInSwitcher: hideInSwitcher, maximumPrivacy: maximumPrivacy,
                backupsOn: false, linkPreviewsOn: linkPreviewsOn, notificationPreview: notificationPreview.rawValue),
            linking: true)
    }

    private var linkedArchive: ArchiveData {
        var data = archiveData
        data.waiting = nil
        return data
    }

    /// The new device: joins the account, takes the chats, and starts. Nothing is kept if any step fails.
    func adoptLinkBundle(_ bundle: TransferBundle, deviceName: String, kind: LinkedDevice.Kind) async throws {
        guard bundle.version == TransferBundle.currentVersion, bundle.linking == true,
              let seed = try? JSONDecoder().decode(LinkSeed.self, from: bundle.account) else { throw TransferError.unsupported }
        replacingSignIn = true
        defer { replacingSignIn = false }
        let adoption = try await deviceRegistry.adopt(seed, name: deviceName, kind: kind)
        clearSignInTrouble()
        defaults.removeObject(forKey: Key.restorePending)
        profile = Profile(displayName: bundle.settings.displayName, handle: bundle.settings.handle)
        let s = bundle.settings
        readReceipts = s.readReceipts; typingIndicators = s.typingIndicators
        defaultTimer = DisappearingTimer(stored: s.defaultTimer)
        appLock = s.appLock; hideInSwitcher = s.hideInSwitcher; maximumPrivacy = s.maximumPrivacy
        linkPreviewsOn = s.linkPreviewsOn
        notificationPreview = NotificationPreview(rawValue: s.notificationPreview) ?? .full
        avatars.clear()
        imageCache = [:]
        for (id, photo) in bundle.avatars where Clean.avatar(photo) != nil { avatars.save(photo, for: id) }
        photoVersion += 1
        var received = bundle.archive
        received.waiting = nil
        archive.save(received)
        load()
        finishOnboarding()
        keepVerifiedOnlyWithKey(messenger.identityKeys())
        // The account's other devices find out, and the person sees an alert on each of them.
        await messenger.refreshOwnDevices()
        let kindName = switch kind { case .iphone: "iPhone"; case .ipad: "iPad"; case .mac: "Mac" }
        await messenger.syncToOtherDevices(Payload(kind: .devicesChanged, name: kindName, text: "added"))
        await loadDevices()
        if let removed = adoption.removed { AppLog.info("devices", "Device \(removed) was signed out to make room") }
        AppLog.info("devices", "Linked to the account")
    }
}

// MARK: - Settings that follow the person across their devices

extension AppModel {
    private static let stampsKey = "preferenceStamps"

    private func stamp(_ key: String) -> Double {
        let stamps = defaults.data(forKey: Self.stampsKey).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        return stamps[key] ?? 0
    }

    private func setStamp(_ key: String, _ at: Double) {
        var stamps = defaults.data(forKey: Self.stampsKey).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        stamps[key] = at
        if stamps.count > 2_000 { stamps = Dictionary(uniqueKeysWithValues: stamps.sorted { $0.value > $1.value }.prefix(1_000).map { ($0.key, $0.value) }) }
        defaults.set(try? JSONEncoder().encode(stamps), forKey: Self.stampsKey)
    }

    /// A setting that belongs to the person (not to this device) changed: the other devices are told, after a delay and
    /// together with any other changes, in a sealed message of their own.
    func notePreference(_ key: String, _ value: String, avatar: Data? = nil) {
        guard !applyingPreferences, !loading, phase == .main, messenger.isLive, !messenger.otherDevices().isEmpty else { return }
        let at = now().timeIntervalSince1970
        setStamp(key, at)
        let payload = Payload(kind: .preferences, avatar: avatar, preferences: [PreferenceChange(key: key, value: value, at: at)])
        Task { await messenger.syncToOtherDevices(payload) }
    }

    /// Takes in settings changed on another of the person's devices. When both changed the same one, the later change wins.
    func applyPreferences(_ payload: Payload) {
        applyingPreferences = true
        defer { applyingPreferences = false }
        for change in payload.preferences ?? [] {
            guard change.at > stamp(change.key) else { continue }
            setStamp(change.key, change.at)
            let parts = change.key.split(separator: ":", maxSplits: 1).map(String.init)
            let on = change.value.hasPrefix("1")
            switch (parts.first ?? "", parts.count > 1 ? parts[1] : "") {
            case ("block", let id) where UUID(uuidString: id) != nil:
                if on {
                    let name = String(change.value.dropFirst(2))
                    block(accountID: id, name: Clean.name(name) ?? "Someone", tone: Handle.tone(for: id))
                } else {
                    unblock(id)
                }
            case ("mute", let reference):
                if let index = chats.firstIndex(where: { $0.contact?.accountID == reference || $0.groupID == reference }) {
                    if change.value.hasPrefix("t"), let epoch = Double(change.value.dropFirst()) {
                        chats[index].muted = true
                        chats[index].mutedUntil = Date(timeIntervalSince1970: epoch)
                    } else {
                        chats[index].muted = on
                        chats[index].mutedUntil = nil
                    }
                }
            case ("pin", let reference):
                if let index = chats.firstIndex(where: { $0.contact?.accountID == reference || $0.groupID == reference }) { chats[index].pinned = on }
            case ("nick", let id):
                if let index = chats.firstIndex(where: { $0.contact?.accountID == id && $0.groupID == nil }), var contact = chats[index].contact {
                    contact.nickname = Clean.name(change.value) ?? ""
                    chats[index].kind = .direct(contact)
                }
            case ("name", _):
                if let name = Clean.name(change.value), !name.isEmpty { profile.displayName = name }
            case ("photo", _):
                if on, let photo = Clean.avatar(payload.avatar) {
                    avatars.save(photo, for: Self.ownPhotoKey)
                } else if !on {
                    avatars.remove(Self.ownPhotoKey)
                }
                imageCache[Self.ownPhotoKey] = nil
                photoVersion += 1
            case ("set.readReceipts", _): readReceipts = on
            case ("set.typing", _): typingIndicators = on
            case ("set.previews", _): linkPreviewsOn = on
            case ("set.timer", _): defaultTimer = DisappearingTimer(stored: change.value)
            case ("set.muted.calls", _): ringsWhenMuted = on
            case ("set.muted.mentions", _): mentionsWhenMuted = on
            case ("set.muted.replies", _): repliesWhenMuted = on
            case ("set.reactions", _): reactionAlerts = on
            default: break
            }
        }
        AppLog.info("sync", "Settings from another device were applied")
    }
}

// MARK: - App PIN, sensitive actions and the duress PIN

/// A request for the PIN, shown over everything. It ends when the right PIN is entered, or the person cancels.
struct PINChallenge: Identifiable, Equatable {
    var id = UUID()
    var reason: String
    /// The person can back out (a sensitive action), unlike the lock screen.
    var cancellable: Bool
    /// What to tell them after a wrong entry.
    var message: String?
}

extension AppModel {
    /// What will really be asked: the app PIN if that is the lock, else what this device asks.
    var authMethod: AuthMethod { pinActive ? .pin : AuthMethod.device() }

    /// The app PIN is what asks, rather than Face ID or the phone's passcode.
    var pinActive: Bool { appLock && appLockUsesPIN && pin.isSet }

    /// Proves it is the person, for the sensitive things (showing the Recovery Key, linking a device, moving to a new phone,
    /// deleting the account) and for opening a locked app. With the app PIN on, it is the PIN; otherwise Face ID, Touch ID or
    /// the phone's passcode. Never "nothing".
    ///
    /// A check that just passed counts for `AuthPolicy.recentWindow` seconds, so several sensitive things done one after the
    /// other ask once (on a Mac every ask is a typed password). `fresh: true` always asks: used for the few actions where
    /// that would be too loose.
    func authorize(reason: String, cancellable: Bool = true, fresh: Bool = false) async -> Bool {
        AppLog.info("lock", "Asked to confirm it is the person: \(reason)\(fresh ? " (fresh)" : "")")
        if !fresh, let last = lastAuthorized, now().timeIntervalSince(last) < AuthPolicy.recentWindow {
            AppLog.info("lock", "Confirmed a moment ago, so not asked again")
            return true
        }
        let passed = await authorizeNow(reason: reason, cancellable: cancellable)
        if passed { lastAuthorized = now() }
        return passed
    }

    private func authorizeNow(reason: String, cancellable: Bool) async -> Bool {
        guard pinActive else { return await deviceAuthenticator(reason) }
        // One at a time: a second request waits for the first.
        while pinWaiting != nil { try? await Task.sleep(for: .milliseconds(100)) }
        pinChallenge = PINChallenge(reason: reason, cancellable: cancellable, message: nil)
        AppLog.info("lock", "Asking for the app PIN")
        pinPresenter?(self)
        return await withCheckedContinuation { continuation in pinWaiting = continuation }
    }

    /// The person entered a PIN.
    func submitPIN(_ entry: String) {
        guard let challenge = pinChallenge else { return }
        switch pin.check(entry, now: pinUsesModelClock ? now() : nil) {
        case .ok:
            resolvePIN(true)
        case .duress, .erase:
            resolvePIN(false)
            duressWipe()
        case .wrong(let left):
            pinChallenge?.message = "That isn't your PIN. \(left) \(left == 1 ? "try" : "tries") left before you have to wait."
        case .locked(let seconds):
            pinChallenge?.message = "Too many wrong tries. Wait \(AccountError.waitText(seconds)) and try again."
        }
        _ = challenge
    }

    func cancelPIN() {
        guard pinChallenge?.cancellable == true else { return }
        resolvePIN(false)
    }

    private func resolvePIN(_ result: Bool) {
        AppLog.info("lock", "The PIN was \(result ? "accepted" : "not given")")
        pinChallenge = nil
        let waiting = pinWaiting
        pinWaiting = nil
        pinDismisser?()
        waiting?.resume(returning: result)
    }

    /// The duress PIN, or too many wrong tries when the person chose to erase on that: everything on this device is destroyed
    /// at once, and the app looks like one that was just installed. The vault key and the account's keys go first, so what
    /// remains on disk cannot be read even for a moment. The account itself, and a backup, stay on the server, and a Recovery
    /// Key held somewhere else can bring it back on another phone.
    func duressWipe() {
        AppLog.info("lock", "Everything on this device is being erased")
        vault.destroyKey()
        finishMovingAway()
        pin.removeAll()
        directoryStore?.clear()
        receiptedStore?.clear()
        shareStore?.clear()
        sharedDefaults?.removePersistentDomain(forName: AppGroup.id)
        // Every saved choice and count, not only the ones this code knows of.
        for key in defaults.dictionaryRepresentation().keys { defaults.removeObject(forKey: key) }
        appLock = false
        appLockUsesPIN = false
        hideInSwitcher = false
        maximumPrivacy = false
        LogStore.shared.clear()
        ChatAppearance.shared.reset()
        Notifications.unregisterFromApplePush()
        UIApplication.shared.applicationIconBadgeNumber = 0
        wiped = true
    }
}

// MARK: - The app's rules

extension AppModel {
    /// The build number of this copy of the app.
    static var appBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    var updateDecision: UpdateDecision { AppRules.update(config: remoteConfig, build: Self.appBuild) }

    var acceptedPrivacy: String? { defaults.string(forKey: Key.acceptedPrivacy) }
    var acceptedTerms: String? { defaults.string(forKey: Key.acceptedTerms) }

    /// The documents that changed since they were accepted, or nil.
    var legalChange: LegalChange? {
        _ = legalVersionAccepted   // read so a screen showing this redraws when they are accepted
        return AppRules.legalChange(config: remoteConfig, acceptedPrivacy: acceptedPrivacy, acceptedTerms: acceptedTerms)
    }

    /// Asks the server for the rules, at most every five minutes. Offline, what was last known stays in force.
    func refreshAppConfig(force: Bool = false) async {
        guard let service = appConfigService, force || now().timeIntervalSince(lastConfigCheck) > 300 else { return }
        lastConfigCheck = now()
        guard let fetched = try? await service.fetch() else { return }
        remoteConfig = fetched
        if let data = try? JSONEncoder().encode(fetched) { defaults.set(data, forKey: Key.remoteConfig) }
        // Someone who had the app before the policies had versions is taken to have accepted what is current: asking them to
        // accept something they never saw change would be wrong.
        if let legal = fetched.legal, acceptedPrivacy == nil || acceptedTerms == nil, phase == .main {
            defaults.set(legal.privacyVersion, forKey: Key.acceptedPrivacy)
            defaults.set(legal.termsVersion, forKey: Key.acceptedTerms)
        }
        AppLog.info("app", "Checked the app's rules")
    }

    /// Saying yes to what is current. New people accept at sign-up ("By continuing you agree"), so setup records it too.
    func acceptLegal() {
        guard let legal = remoteConfig?.legal else { return }
        defaults.set(legal.privacyVersion, forKey: Key.acceptedPrivacy)
        defaults.set(legal.termsVersion, forKey: Key.acceptedTerms)
        legalVersionAccepted += 1
        AppLog.info("app", "Accepted the updated policies")
    }
}

/// How often the app asks the person to prove it is them.
/// Change a number here to change the behavior.
enum AuthPolicy {
    /// The app lock asks again once the app has been away this long (the choices offered are `lockTimeouts`).
    static let lockTimeout: TimeInterval = 15 * 60
    static let lockTimeouts: [(label: String, seconds: TimeInterval)] = [
        ("Immediately", 0), ("After 1 minute", 60), ("After 5 minutes", 5 * 60), ("After 15 minutes", 15 * 60),
        ("After 30 minutes", 30 * 60), ("After 1 hour", 60 * 60),
    ]
    /// A check that passed counts for this many seconds for the actions that allow it.
    static let recentWindow: TimeInterval = 120
}

// MARK: - Sign-in trouble

/// The ways out offered when sign-in has been refused for a day.
enum SignInFix: String, Identifiable {
    case recoveryKey, link
    var id: String { rawValue }
}

extension AppModel {
    static let stuckAfter: TimeInterval = 24 * 3600
    /// How far a typing notice's time may be from this device's clock. The server keeps a notice only for a device that is
    /// connected, so this only has to allow for clocks that are a little off (a Mac or a phone a few seconds wrong).
    static let typingTolerance: TimeInterval = 90
    static let longestSignInPause: TimeInterval = 300

    /// The one place that answers a refused sign-in. Only a clear "signed out" erases anything.
    func signInWasRefused(_ error: AccountError) {
        // A banned account is deleted after a week; the ban screen stays until the person erases this device.
        guard phase == .main, ban == nil else { return }
        if error == .signedOut && !defaults.bool(forKey: Key.restorePending) {
            if isLinkedDevice { removedFromAccount() } else { signedOutByServer() }
            return
        }
        let since = signInRefusedSince ?? now()
        if signInRefusedSince == nil {
            AppLog.error("account", "Sign-in refused. Nothing is erased")
            signInRefusedSince = since
            defaults.set(since, forKey: Key.refusedSince)
        }
        signInStuck = now().timeIntervalSince(since) >= Self.stuckAfter
        signInRetryDelay = min(max(5, signInRetryDelay * 2), Self.longestSignInPause)
        nextSignInTry = now().addingTimeInterval(signInRetryDelay)
    }

    /// A refusal that means the server did nothing. A server error, a timeout or no connection proves nothing.
    private static func isClearRefusal(_ error: Error) -> Bool {
        switch error as? AccountError {
        case .restoreRefused, .rateLimited, .notFound, .handleTaken, .unauthorized, .signedOut: return true
        case .server(let status): return (400..<500).contains(status) && status != 408
        default: return false
        }
    }

    /// The server accepted this device: the line goes, and what was waiting is sent. `since` is `restoreAttempts` from
    /// before the call was made.
    private func signInWorked(since attempts: Int) {
        // The sign-in this device holds still works, so no restore has moved the account. A call that overlapped a restore
        // may have been answered before the account moved, so it proves nothing.
        if attempts == restoreAttempts && !replacingSignIn { defaults.removeObject(forKey: Key.restorePending) }
        if signInRefused {
            AppLog.info("account", "Sign-in works again")
            clearSignInTrouble()
        }
        sendWaiting()
    }

    func clearSignInTrouble() {
        signInRefusedSince = nil
        signInStuck = false
        signInRetryDelay = 0
        nextSignInTry = .distantPast
        defaults.removeObject(forKey: Key.refusedSince)
    }

    /// The app is in front again: try at once.
    func retrySignInNow() {
        signInRetryDelay = 0
        nextSignInTry = .distantPast
    }

    /// Keeps a text message as "sending" when it failed only because sign-in was refused.
    private func waitForSignIn(_ error: Error, _ messageID: Message.ID, member: String? = nil) -> Bool {
        guard let error = error as? AccountError, error == .unauthorized || error == .signedOut else { return false }
        var members = waiting[messageID.uuidString] ?? []
        if let member, !members.contains(member) { members.append(member) }
        waiting[messageID.uuidString] = members
        return true
    }

    private func sendWaiting() {
        guard !waiting.isEmpty, !sendingWaiting, messenger.isLive else { return }
        sendingWaiting = true
        Task {
            defer { sendingWaiting = false }
            // Oldest first, so they arrive in the order they were written.
            let queued = chats.flatMap { chat in chat.messages.compactMap { waiting[$0.id.uuidString] == nil ? nil : (chat.id, $0.id) } }
            // What was deleted meanwhile is not sent.
            let present = Set(queued.map { $0.1.uuidString })
            for key in waiting.keys where !present.contains(key) { waiting[key] = nil }
            for (chatID, messageID) in queued {
                guard await sendWaiting(messageID, in: chatID) else { return }
            }
        }
    }

    /// False to stop and try again later.
    private func sendWaiting(_ messageID: Message.ID, in chatID: Chat.ID) async -> Bool {
        let key = messageID.uuidString
        guard let chat = chat(chatID), let message = chat.messages.first(where: { $0.id == messageID }),
              let members = waiting[key], case .text(let text) = message.body else {
            waiting[key] = nil
            return true
        }
        var payload = Payload(kind: .text, text: text, id: key, quoteID: message.quote?.id?.uuidString,
                              quoteText: message.quote?.text, quoteMine: message.quote.map { $0.author == "You" },
                              mentions: message.mentions.isEmpty ? nil : message.mentions, expires: message.expiresIn,
                              linkPreview: message.linkPreview)
        var targets: [(id: String, deliveryKey: Data?)] = []
        if let groupID = chat.groupID {
            guard let state = groups[groupID]?.state else { waiting[key] = nil; return true }
            payload.group = state.reference
            targets = state.members.filter { members.contains($0.accountID) && !isBlocked($0.accountID) }
                .map { ($0.accountID, $0.deliveryKey) }
        } else if let accountID = chat.contact?.accountID, !isBlocked(accountID) {
            targets = [(accountID, nil)]
        }
        for target in targets {
            var outcome = MessageStatus.sent
            do {
                if chat.groupID != nil {
                    try await messenger.send(payload, to: target.id, spread: Self.groupSpread, deliveryKey: target.deliveryKey)
                } else {
                    try await messenger.send(payload, to: target.id)
                }
            } catch let error as AccountError where error == .unauthorized || error == .signedOut || error == .unreachable {
                return false
            } catch AccountError.rateLimited {
                return false
            } catch {
                AppLog.error("chat", "A waiting message was not sent: \(error)")
                outcome = .failed
            }
            // Cleared as each one goes, so none is sent twice.
            if chat.groupID != nil {
                waiting[key]?.removeAll { $0 == target.id }
                recordReceipt(outcome, from: target.id, messageID: messageID, in: chatID)
            } else {
                update(chatID) { chat in
                    guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
                    if outcome == .sent { chat.messages[index].sentAt = now() }
                }
                if outcome == .sent { setStatus(.sent, of: messageID, in: chatID) } else {
                    update(chatID) { chat in
                        guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else { return }
                        chat.messages[index].status = .failed
                    }
                }
            }
        }
        waiting[key] = nil
        return true
    }

    /// During setup, when the earlier account can't be signed in to: take it off this device and leave the server as it is.
    func leaveEarlierAccount() {
        guard phase == .onboarding else { return }
        accounts.forget()
        recovery.forgetKey()
        previousAccount = .none
    }

    /// "Start a new account" after a day of refusals. Only this device is cleared: the old account, its recovery record and
    /// its backup are left on the server, so the words written down still work.
    func startNewAccount() {
        guard signInRefused else { return }
        AppLog.info("account", "Starting a new account on this device. The old one is left as it is")
        recordTask?.cancel()
        lastRecord = nil
        directoryStore?.clear()
        receiptedStore?.clear()
        shareStore?.clear()
        messenger.reset()
        accounts.forget()
        recovery.forgetKey()
        blockedPeople = []
        finishMovingAway()
    }
}
