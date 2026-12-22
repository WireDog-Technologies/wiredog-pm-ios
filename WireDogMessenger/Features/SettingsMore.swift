import SwiftUI

// MARK: - 24 Devices

struct DevicesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var linking = false
    @State private var moving = false
    @State private var removing: LinkedDevice?
    @State private var removeFailed = false

    private static let limit = 5

    /// The devices other than the phone, oldest first.
    private var linked: [LinkedDevice] { model.devices.filter { $0.number != 1 } }

    var body: some View {
        SettingsPage(title: "Devices", spacing: 10) {
            ListGroup {
                if model.devices.isEmpty {
                    row(icon: icon(for: ThisDevice.kind), name: ThisDevice.name, detail: "This device, active now", detailColor: WD.green)
                }
                ForEach(model.devices) { device in
                    if device.thisDevice {
                        row(icon: icon(for: device.kind), name: device.name, detail: "This device, active now", detailColor: WD.green)
                    } else {
                        row(icon: icon(for: device.kind), name: device.name,
                            detail: device.number == 1 ? "Your main device, active \(month(device.activeMonth))" : "Active \(month(device.activeMonth))") {
                            removing = device
                        }
                    }
                }
            }
            if linked.count >= Self.limit, let oldest = linked.first(where: { !$0.thisDevice }) {
                Banner(kind: .warning, text: "You have 5 linked devices. Linking another signs out \(oldest.name).")
            }
            Button { linking = true } label: { IconLabel(title: "Link a new device", icon: .plus) }
                .buttonStyle(.wdPrimary)
                .padding(.horizontal, 16)
                .padding(.top, 6)
            Footnote(text: "Up to 5 linked devices. A 6th device will sign out the oldest.",
                     centered: true)
            if !model.isLinkedDevice {
                ListGroup {
                    NavRow(icon: .iphone, title: "Transfer data to new device") { moving = true }
                }
                .padding(.top, 8)
                Footnote(text: "Moves your account, chats and settings to a new device over your local network, and signs out this one.",
                         centered: true)
            }
        }
        .task { await model.loadDevices() }
        .fullScreenCover(isPresented: $moving) { MoveToNewPhoneFlow().environment(model) }
        .fullScreenCover(isPresented: $linking, onDismiss: { Task { await model.loadDevices() } }) { LinkApprovalFlow().environment(model) }
        .wdAlert(isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                 WDAlertContent(logID: "remove-device", title: "Remove \(removing?.name ?? "device")?",
                                message: removing?.number == 1
                                    ? "This signs your main device out and erases its messages. Use it if it is lost or stolen."
                                    : "It will be signed out and its messages erased.",
                                confirmTitle: "Remove")) {
            if let device = removing {
                Task {
                    guard await model.authorize(reason: "Remove a device", fresh: true) else { return }
                    do { try await model.removeDevice(device) } catch { removeFailed = true }
                }
            }
            removing = nil
        }
        .wdAlert(isPresented: $removeFailed,
                 WDAlertContent(logID: "remove-device-failed", title: "Couldn't remove it", message: "Check your connection and try again.", confirmTitle: "OK")) {}
    }

    /// "this month" for the current month, otherwise the month by name.
    private func month(_ value: String?) -> String {
        guard let value else { return "this month" }
        let now = Date().formatted(.iso8601.year().month()).prefix(7)
        if value == now { return "this month" }
        let parts = value.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let number = Int(parts[1]), (1...12).contains(number) else { return "this month" }
        return "in \(Calendar.current.monthSymbols[number - 1]) \(year)"
    }

    private func icon(for kind: LinkedDevice.Kind) -> Icon {
        switch kind {
        case .iphone: return .iphone
        case .ipad: return .tablet
        case .mac: return .laptop
        }
    }

    private func row(icon: Icon, name: String, detail: String, detailColor: Color = WD.text2,
                     onRemove: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            IconTile(icon: icon, color: WD.text2)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).wdFont(17)
                Text(detail).wdFont(13).foregroundStyle(detailColor)
            }
            Spacer(minLength: 0)
            if let onRemove {
                Button(action: onRemove) {
                    Text("Remove")
                        .wdFont(15, .semibold)
                        .foregroundStyle(WD.redText)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .listRow(minHeight: 64)
    }
}

// MARK: - 25 Recovery Key

/// Locked until Face ID or the passcode succeeds, every time.
struct RecoveryKeyScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    @State private var unlocked: Bool
    @State private var copied: Bool
    @State private var confirmNewKey: Bool
    @State private var words: [String] = []
    @State private var failure: String?
    @State private var working = false
    /// The words held here are no longer the account's, so they are not shown.
    @State private var replaced: Bool
    private let promptsOnAppear: Bool

    init(unlocked: Bool = false, copied: Bool = false, confirmNewKey: Bool = false,
         promptsOnAppear: Bool = true, replaced: Bool = false) {
        _replaced = State(initialValue: replaced)
        _unlocked = State(initialValue: unlocked)
        _copied = State(initialValue: copied)
        _confirmNewKey = State(initialValue: confirmNewKey)
        self.promptsOnAppear = promptsOnAppear
    }

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Recovery Key", backTitle: "Settings", onBack: router.backAction)
            if unlocked { revealed } else { locked }
        }
        .wdScreen()
        .task {
            if unlocked { words = model.currentRecoveryWords() ?? [] }
            if promptsOnAppear && !unlocked { await unlock() }
        }
        .wdAlert(isPresented: $confirmNewKey, newKeyQuestion, onConfirm: {
            Task {
                guard await model.authorize(reason: "Create a new Recovery Key", fresh: true) else { return }
                await make(replacing: true)
            }
        }, onOther: { router.push(.devices) })
        .task { await model.loadDevices() }
    }

    /// With devices linked, the question names who will get the new words.
    private var newKeyQuestion: WDAlertContent {
        let others = model.devices.filter { !$0.thisDevice }.map(\.name)
        return WDAlertContent(
            logID: "new-recovery-key",
            title: "Create a new Recovery Key?",
            message: others.isEmpty
                ? "Your old Recovery Key stops working. Save the new one somewhere safe."
                : "Your old Recovery Key stops working. These devices stay signed in and get the new one: \(others.joined(separator: ", ")). If one isn't yours, remove it first.",
            confirmTitle: "Create new key", otherTitle: others.isEmpty ? nil : "Review devices")
    }

    private var locked: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                HeroCircle(icon: model.authMethod.icon)
                Text(model.authMethod.heading).wdFont(24, .bold)
                Text("\(model.authMethod.subject) keeps your Recovery Key private, even if someone has your unlocked \(ProcessInfo.processInfo.isiOSAppOnMac ? "Mac" : (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")).")
                    .wdFont(16)
                    .lineSpacing(4)
                    .foregroundStyle(WD.textSoft)
                    .frame(maxWidth: 280)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
            Button(model.authMethod.isBiometric ? "Use \(ProcessInfo.processInfo.isiOSAppOnMac ? "password" : "passcode") instead" : "Try again") { Task { await unlock() } }
                .buttonStyle(.wdSecondary)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 40)
    }

    private var revealed: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let failure { Banner(kind: .error, text: failure, margin: 0) }
                if replaced {
                    Banner(kind: .warning, text: AccountError.wordsReplaced.localizedDescription, margin: 0)
                    ListGroup(margin: 0) {
                        DestructiveRow(icon: .retry, title: "Create a new Recovery Key") { confirmNewKey = true }
                    }
                    .padding(.top, 4)
                } else if words.isEmpty {
                    // An account made before Recovery Keys existed.
                    Text("This account has no Recovery Key yet. Without one, nobody can bring it back if you lose this device.")
                        .wdFont(16)
                        .lineSpacing(4)
                        .foregroundStyle(WD.textSoft)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 24)
                    Button(working ? "Creating..." : "Create my Recovery Key") {
                        Task { await make(replacing: false) }
                    }
                    .buttonStyle(.wdPrimary)
                    .disabled(working)
                } else {
                    WordGrid(words: words)
                    CopyKeyButton(copied: $copied, words: words)
                    Banner(kind: .warning,
                           text: "Anyone with your Recovery Key can take over your account. Never share it.",
                           margin: 0)
                    ListGroup(margin: 0) {
                        DestructiveRow(icon: .retry, title: "Create a new Recovery Key") { confirmNewKey = true }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 30)
        }
    }

    private func unlock() async {
        if await model.authorize(reason: "Show your Recovery Key", fresh: true) {
            replaced = await model.checkRecoveryWords() == .replaced
            words = model.currentRecoveryWords() ?? []
            unlocked = true
            if !replaced { replaced = await model.finishNewRecoveryKey() == .replaced }
        }
    }

    private func make(replacing: Bool) async {
        working = true
        defer { working = false }
        failure = nil
        do {
            words = replacing ? try await model.rotateRecoveryKey() : try await model.prepareRecoveryKey()
            copied = false
            replaced = false
            // On screen now, so from here the old words stop working.
            replaced = await model.finishNewRecoveryKey() == .replaced
        } catch {
            AppLog.error("recovery", "Couldn't make a Recovery Key: \(error)")
            failure = error.localizedDescription
        }
    }
}

// MARK: - 26 Backups

struct BackupsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var exported: URL?
    @State private var saving = false
    @State private var exportFailed = false

    var body: some View {
        @Bindable var model = model

        SettingsPage(title: "Backups", spacing: 8) {
            if !model.hasRecoveryKey {
                Banner(kind: .info, text: "Backups are locked with your Recovery Key, so nobody but you can read them. Create your Recovery Key first.")
                ListGroup {
                    NavRow(icon: .key, title: "Recovery Key") { router.push(.recoveryKey) }
                }
            } else {
                ListGroup {
                    ToggleRow(title: "Back up my messages", isOn: $model.backupsOn)
                }
                Footnote(text: "Backups are locked with your Recovery Key, so only you can read them. Without the key, a backup can't be opened. Photos and files come back only if they are under 45 days old, and messages set to disappear within a day are not included. A backup is sent about once a day while you use the app, and is deleted after 90 days without a new one.")
            }
            if model.backupsOn && model.hasRecoveryKey {
                ListGroup {
                    detail(.timer, "Last backup", model.backupState == .working ? "Backing up..." : model.lastBackup)
                    detail(.file, "What's included", "All messages, groups and the last 45 days of photos and files. Messages set to disappear within a day are never included.")
                }
                .padding(.top, 8)
                if model.backupState == .failed {
                    Banner(kind: .error, text: "The last backup didn't go through. It will try again in an hour.")
                }
                Button { Task { await model.backUpNow() } } label: { IconLabel(title: "Back up now", icon: .backup) }
                    .buttonStyle(WDButtonStyle(kind: .tonal, tint: WD.blue))
                    .disabled(model.backupState == .working)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            } else if model.hasRecoveryKey {
                Banner(kind: .info,
                       text: "Backups are off. If you lose this device, you can still get your account back with your Recovery Key, but old messages stay behind.")
                    .padding(.top, 8)
            }
            SectionHeader(title: "Backup file")
                .padding(.bottom, -8)
            ListGroup {
                Button {
                    do { exported = try model.exportBackupFile(); saving = true } catch { exportFailed = true }
                } label: {
                    HStack(spacing: 12) {
                        IconTile(icon: .download)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Save a backup file").wdFont(17)
                            Text("An encrypted copy that you keep")
                                .wdFont(13)
                                .foregroundStyle(WD.text2)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
                    }
                    .listRow()
                }
                .buttonStyle(.plain)
                .disabled(!model.hasRecoveryKey)
            }
            .fileMover(isPresented: $saving, file: exported) { _ in exported = nil }
            .alert("Couldn't make the file", isPresented: $exportFailed) { Button("OK", role: .cancel) {} }
            Footnote(text: "The same encrypted backup, saved to your device or iCloud Drive instead of WireDog's servers. On a new device, choose \"I have a backup file\" and enter your Recovery Key to restore it. Only you can open it, and it works even with backups turned off. It is not a readable export.")
        }
    }

    private func detail(_ icon: Icon, _ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            IconTile(icon: icon, color: WD.text2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).wdFont(17)
                Text(value).wdFont(13).foregroundStyle(WD.text2)
            }
            Spacer(minLength: 0)
        }
        .listRow()
    }
}

// MARK: - 28 More from WireDog

struct MoreFromWireDogScreen: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        SettingsPage(title: "More from WireDog") {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image("LogoVPN").resizable().scaledToFit().frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("WireDog VPN").wdFont(20, .bold)
                        Text("Private browsing on every network").wdFont(13).foregroundStyle(WD.text2)
                    }
                    Spacer(minLength: 0)
                }
                Button("Open App Store") { openURL(AppConfig.vpnAppStoreURL) }.buttonStyle(.wdPrimary)
            }
            .card()

            // Hidden until it ships, so App Store review sees no unreleased product.
            // HStack(spacing: 12) {
            //     IconTile(icon: .key, color: WD.text2, iconSize: 22, side: 44)
            //     VStack(alignment: .leading, spacing: 2) {
            //         Text("WireDog Pass").wdFont(20, .bold)
            //         Text("Passwords, kept private").wdFont(13).foregroundStyle(WD.text2)
            //     }
            //     Spacer(minLength: 0)
            //     Pill { Text("Coming soon") }
            // }
            // .card()
        }
    }
}

private extension View {
    func card() -> some View {
        self
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
    }
}

