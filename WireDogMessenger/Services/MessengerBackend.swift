import Foundation

/// Everything the app shows at launch.
struct MessengerSnapshot {
    var chats: [Chat] = []
    var requests: [MessageRequest] = []
    var calls: [CallRecord] = []
    var devices: [LinkedDevice] = []
    var blockedNames: [String] = []
}

/// The boundary between the UI and the messaging core. Encryption, key storage
/// and the network will sit behind this; none of them exist yet.
protocol MessengerBackend {
    /// False when the build has nothing behind the interface.
    var isAvailable: Bool { get }
    /// False while requests and messages cannot really be delivered.
    var canSendMessages: Bool { get }
    func snapshot() -> MessengerSnapshot
    func recoveryWords() -> [String]
    /// Words a Recovery Key can contain.
    var recoveryWordList: [String] { get }
    func lookUp(handle: String) async throws -> HandleLookup?
}

/// Used by builds without sample data. Returns nothing and invents nothing.
struct UnconnectedBackend: MessengerBackend {
    var isAvailable: Bool { false }
    var canSendMessages: Bool { false }
    func snapshot() -> MessengerSnapshot { MessengerSnapshot() }
    func recoveryWords() -> [String] { [] }
    var recoveryWordList: [String] { [] }
    func lookUp(handle: String) async throws -> HandleLookup? { nil }
}

enum AppConfig {
    static var apiBaseURL: URL? { ServerConfig.apiBaseURL }

    static var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(version) (\(build))"
    }

    /// Web pages the About screen links to. Each row stays hidden until its address is set here, so nothing
    /// in the app leads nowhere.
    static let openSourceURL: URL? = URL(string: "https://github.com/WireDog-Technologies/wiredog-pm-ios")
    static let privacyPolicyURL: URL? = URL(string: "https://wiredogvpn.com/legal/messenger/privacy")
    static let termsURL: URL? = URL(string: "https://wiredogvpn.com/legal/messenger/terms")

    /// This app's App Store ID, set once the listing exists. Until then the "Rate" row stays hidden.
    static let appStoreID: String? = "6844184540"
    static var writeReviewURL: URL? {
        appStoreID.flatMap { URL(string: "https://apps.apple.com/app/id\($0)?action=write-review") }
    }
    /// Test builds never ask for a rating: the system shows its prompt every time in them.
    #if DEBUG
    static let asksForReviews = false
    #else
    static let asksForReviews = true
    #endif
    static let supportURL = URL(string: "mailto:support@wiredogvpn.com")!
    static let supportAddress = "support@wiredogvpn.com"
    static let helpCenterURL = URL(string: "https://wiredogvpn.com/help")!

    /// What "Invite your friends" shares: this app's App Store page. Nothing about the person goes in it.
    static var inviteURL: URL? { appStoreID.flatMap { URL(string: "https://apps.apple.com/app/id\($0)") } }

    static let vpnAppStoreURL = URL(string: "https://apps.apple.com/us/app/wiredog-vpn/id6761786202")!

    /// Test builds talk to the server when one is set, and show sample content when not.
    /// Other builds stay unavailable until the app is ready for real use.
    /// One model for the whole app, made when it launches, so a ring that launches the app in the background reaches the same
    /// model the screens use.
    @MainActor static let shared: AppModel = makeModel()

    @MainActor static func makeModel() -> AppModel {
        // Files from before the notification extension moved to the folder it shares with the app.
        AppGroup.migrate()
        let accounts = apiBaseURL.map { base -> ServerAccounts in
            var made = ServerAccounts(baseURL: base)
            made.deviceTokens = AppDeviceTokens()
            return made
        }
        let serverMessenger = accounts.map { ServerMessenger(accounts: $0) }
        let messenger = serverMessenger
        let recovery = accounts.map { ServerRecovery(accounts: $0) }
        let reports = accounts.map { ServerReports(accounts: $0) }
        let backups = accounts.map { ServerBackups(accounts: $0) }
        #if DEMO_DATA
        let backend: MessengerBackend = accounts.map { ServerBackend(accounts: $0) } ?? DemoBackend()
        #else
        // The real app talks to the real server. With no server address (a misconfigured build) it stays offline.
        let backend: MessengerBackend = accounts.map { ServerBackend(accounts: $0) } ?? UnconnectedBackend()
        #endif
        let deviceTransfer: DeviceTransfer
        if let accounts, let serverMessenger { deviceTransfer = ServerDeviceTransfer(accounts: accounts, messenger: serverMessenger) }
        else { deviceTransfer = NoDeviceTransfer() }
        let model = AppModel(backend: backend, accounts: accounts ?? LocalAccounts(),
                             messenger: messenger ?? NoMessenger(),
                             archive: messenger == nil ? NoArchive() : FileArchive(),
                             recovery: recovery ?? LocalRecovery(), reports: reports ?? LocalReports(),
                             backups: backups ?? LocalBackups(), avatars: messenger == nil ? MemoryAvatars() : FileAvatars(),
                             transfer: deviceTransfer)
        model.attachmentService = accounts.map { ServerAttachments(accounts: $0) }
        SupportDesk.shared.accounts = accounts
        model.standingService = accounts.map { ServerStanding(accounts: $0, deviceTokens: AppDeviceTokens()) }
        model.appConfigService = accounts.map { ServerAppConfig(accounts: $0) }
        if let accounts, let serverMessenger { model.deviceRegistry = ServerDeviceRegistry(accounts: accounts, messenger: serverMessenger) }
        if messenger != nil {
            // The notification extension reads these, so they live in the shared folder.
            model.directoryStore = NotificationDirectoryStore()
            model.receiptedStore = ReceiptedStore()
            model.shareStore = ShareStore()
            model.sharedDefaults = AppGroup.defaults
            model.publishNotificationSettings()
        }
        return model
    }
}
