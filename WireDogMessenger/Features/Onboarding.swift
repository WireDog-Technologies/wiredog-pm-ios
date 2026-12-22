import SwiftUI

enum OnboardingStep {
    case welcome, existing, name, handle, recoveryKey, notifications, appLock, restore, move, link
    /// This phone already holds an account's Recovery Key (the app was deleted and installed again): carry on or start over.
    case previous, continueAs
}

/// First launch: screens 1 to 6, plus restore and move.
struct OnboardingFlow: View {
    @Environment(AppModel.self) private var model
    @State private var step: OnboardingStep = .welcome
    @State private var forward = true
    @State private var showUnavailable = false
    /// Set once the check for an earlier account on this phone has finished, so nothing flashes before it.
    @State private var checkedForPrevious = false
    @State private var confirmingContinueHere = false
    @State private var confirmingClear = false
    @State private var confirmingStartOver = false
    @State private var startOverFailed = false
    /// The old account can't be signed in to, so it can't be deleted. It can be left as it is.
    @State private var offeringFreshStart = false

    /// How far in each screen is, so going to a deeper one slides in from the right and going back slides in from the left.
    private static func depth(_ step: OnboardingStep) -> Int {
        switch step {
        case .welcome, .previous: return 0
        case .existing, .name, .continueAs: return 1
        case .handle, .restore, .move, .link: return 2
        case .recoveryKey: return 3
        case .notifications: return 4
        case .appLock: return 5
        }
    }

    /// The one way every onboarding screen changes: a slide with a fade, in the direction of travel.
    private func go(_ next: OnboardingStep) {
        guard next != step else { return }
        forward = Self.depth(next) >= Self.depth(step)
        // The direction is set first and the change follows, so the screen leaving uses the new direction too.
        Task { @MainActor in
            withAnimation(.easeInOut(duration: 0.38)) { step = next }
        }
    }

    private var slide: AnyTransition {
        .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity))
    }

    var body: some View {
        ZStack {
            screen
                .id(step)
                .transition(slide)
        }
        // The slide is cut off at the screen's edge. The color sits behind that cut, not inside it: clipping it too would
        // leave the strips under the status bar and the home indicator bare.
        .clipped()
        .background(WD.bg.ignoresSafeArea())
        .wdAlert(isPresented: $showUnavailable,
                 WDAlertContent(logID: "onboarding-unavailable", title: "Not available yet",
                                message: "This build isn't connected to a messaging service.",
                                confirmTitle: "OK", cancelTitle: nil))
        // On a phone that already holds a Recovery Key, nothing is shown until we know whose it is.
        .overlay {
            if model.recoveryKeyOnPhone && !checkedForPrevious {
                ZStack { WD.bg.ignoresSafeArea(); ProgressView().tint(.white) }
            }
        }
        .task {
            guard !checkedForPrevious else { return }
            // A link or "I have a Recovery Key" from the signed-out screen already knows where it is going.
            if step == .welcome, !model.opensLink, !model.opensRestore, !model.hasStagedTransfer {
                await model.checkForPreviousAccount()
                if model.previousAccount != .none { step = .previous }
            }
            checkedForPrevious = true
        }
        .wdAlert(isPresented: $confirmingStartOver,
                 WDAlertContent(logID: "start-over-new-account", title: "Start over as someone new?",
                                message: "This deletes your old account for good, with its handle and Recovery Key. People who know you won't be able to find it. You can't undo this.",
                                confirmTitle: "Delete and start over")) {
            Task {
                do {
                    try await model.resetAccount()
                    model.previousAccount = .none
                    go(.welcome)
                } catch AccountError.unauthorized {
                    offeringFreshStart = true
                } catch {
                    startOverFailed = true
                }
            }
        }
        .wdAlert(isPresented: $confirmingContinueHere,
                 WDAlertContent(logID: "continue-here", title: "Continue here?",
                                message: "This makes this device your main one. Your main device is signed out and its messages are erased.",
                                confirmTitle: "Continue here")) {
            go(.continueAs)
        }
        .wdAlert(isPresented: $confirmingClear,
                 WDAlertContent(logID: "start-over", title: "Start over?",
                                message: "This only clears this device. Your account stays.",
                                confirmTitle: "Start over")) {
            model.startOverOnThisDevice()
            go(.welcome)
        }
        .wdAlert(isPresented: $offeringFreshStart,
                 WDAlertContent(logID: "delete-old-account-no-sign-in", title: "Couldn't delete the old account",
                                message: "It couldn't be signed in to, so nothing was deleted. You can start a new account and leave the old one as it is. If you wrote down its Recovery Key, those words still work.",
                                confirmTitle: "Start a new account")) {
            model.leaveEarlierAccount()
            go(.welcome)
        }
        .wdAlert(isPresented: $startOverFailed,
                 WDAlertContent(logID: "delete-old-account-failed", title: "Couldn't delete the old account",
                                message: "Check your connection and try again. Nothing was changed.",
                                confirmTitle: "OK", cancelTitle: nil))
        .onAppear {
            // "I have a Recovery Key" on the signed-out screen goes straight to restoring.
            if model.opensLink {
                model.opensLink = false
                step = .link
            } else if model.opensRestore {
                model.opensRestore = false
                step = .restore
            } else if model.hasStagedTransfer {
                // The app was closed while a move was waiting for the old phone.
                step = .move
            }
        }
    }

    @ViewBuilder private var screen: some View {
        switch step {
        case .welcome:
            WelcomeScreen(onStart: { start(.name) }, onExisting: { start(.existing) })
        case .existing:
            ExistingAccountScreen(onBack: { go(.welcome) },
                                  onReplace: { start(.move) },
                                  onKeepBoth: { start(.link) },
                                  onRecoveryKey: { start(.restore) })
        case .name:
            NameScreen { go(.handle) }
        case .handle:
            HandleScreen { go(.recoveryKey) }
        case .recoveryKey:
            RecoveryKeySetupScreen { go(.notifications) }
        case .notifications:
            NotificationsSetupScreen { go(.appLock) }
        case .appLock:
            AppLockSetupScreen { model.finishOnboarding() }
        case .restore:
            RestoreFlow(onBack: { go(.existing) }, onFinish: { model.finishOnboarding() })
        case .move:
            MoveToNewDeviceFlow(onBack: { go(.existing) }, onFinish: { model.finishOnboarding() })
        case .link:
            LinkThisDeviceScreen(deviceName: ThisDevice.name) { go(.existing) }
        case .previous:
            PreviousAccountScreen(account: model.previousAccount, role: model.previousRole,
                                  onContinue: {
                                      confirm("Get your account back") {
                                          if model.previousRole == .linked { confirmingContinueHere = true } else { go(.continueAs) }
                                      }
                                  },
                                  onStartOver: {
                                      confirm("Start over") {
                                          Task {
                                              // Asked again now: what deleting would cost depends on the answer.
                                              await model.checkForPreviousAccount()
                                              if model.startOverDeletesAccount { confirmingStartOver = true } else { confirmingClear = true }
                                          }
                                      }
                                  },
                                  onLink: { go(.link) })
        case .continueAs:
            ContinueAsFlow(onBack: { go(.previous) }, onFinish: { model.finishOnboarding() })
        }
    }

    /// Face ID or the passcode first: the words on this device can take the account back. (A device with neither set has
    /// nothing to check against, and passes.)
    private func confirm(_ reason: String, then: @escaping () -> Void) {
        Task {
            guard await model.deviceAuthenticator(reason) else { return }
            then()
        }
    }

    private func start(_ next: OnboardingStep) {
        if model.backend.isAvailable {
            go(next)
        } else {
            showUnavailable = true
        }
    }
}

// MARK: - Back on a phone that has an account from before

/// The app was deleted and installed again, but the account's Recovery Key is still in this phone's Keychain. Say so,
/// instead of quietly starting a new life: carry on as the same person, or delete that account and begin again.
struct PreviousAccountScreen: View {
    let account: PreviousAccountLookup
    var role: PreviousRole = .main
    var onContinue: () -> Void
    var onStartOver: () -> Void
    var onLink: () -> Void = {}

    private var found: PreviousAccount? {
        switch account {
        case .found(let value): return value
        case .unusable(let value): return value
        case .none, .unknown: return nil
        }
    }

    /// Words the server says are no good: starting over only clears this device, so nothing says otherwise.
    private var unusable: Bool { if case .unusable = account { return true } else { return false } }

    var body: some View {
        FillScroll {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 14) {
                    if let found { Avatar(name: found.name, tone: .violet, size: .xl) } else { HeroCircle(icon: .key) }
                    Text(found.map { "Welcome back, \($0.name)" } ?? "Welcome back")
                        .wdFont(28, .bold).padding(.top, 8)
                    if let found {
                        Text(found.handle).wdMono(17).foregroundStyle(WD.text2)
                    }
                    Text(unusable
                         ? "The Recovery Key saved on this device no longer works. Tap Start over, then \"I already have an account\" and enter your new Recovery Key."
                         : "This device still has your account from before. Continue to get your name, handle and contacts back. Your earlier messages only come back if you had backups on.")
                        .wdFont(17).lineSpacing(4).foregroundStyle(WD.textSoft).frame(maxWidth: 310)
                        .padding(.top, 6)
                }
                .multilineTextAlignment(.center)
                Spacer(minLength: 0)
                VStack(spacing: 12) {
                    if unusable {
                        // Continuing cannot work, and nothing here deletes the account.
                        if role == .linked {
                            Button("Link this device again", action: onLink).buttonStyle(.wdPrimary)
                            Button("Start over", action: onStartOver).buttonStyle(.wdSecondary)
                        } else {
                            Button("Start over", action: onStartOver).buttonStyle(.wdPrimary)
                        }
                    } else {
                        switch role {
                        case .linked:
                            // A linked device goes back to being one. Carrying on here would sign the main device out.
                            Button("Link this device again", action: onLink).buttonStyle(.wdPrimary)
                            Button("Continue here", action: onContinue).buttonStyle(.wdSecondary)
                            Button("Start over", action: onStartOver).buttonStyle(.wdSecondary)
                        case .main, .signedOut:
                            Button(found.map { "Continue as \($0.name)" } ?? "Continue", action: onContinue).buttonStyle(.wdPrimary)
                            Button("Start over as someone new", action: onStartOver).buttonStyle(.wdSecondary)
                            if role == .main {
                                Text("Starting over deletes the old account for good.")
                                    .wdFont(13).foregroundStyle(WD.text2).padding(.top, 2)
                            }
                        }
                    }
                }
                .frame(maxWidth: 420)
                .padding(.top, 20)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .wdScreen()
    }
}

/// "Continue as ...": the same restore as "I already have an account", with the key this phone already holds.
struct ContinueAsFlow: View {
    @Environment(AppModel.self) private var model
    var onBack: () -> Void
    var onFinish: () -> Void
    /// A failure to show without trying, for the screen gallery.
    var sampleFailure: String? = nil

    private enum Stage { case working, done, failed }
    @State private var stage: Stage = .working
    @State private var percent = 0
    @State private var failure = ""

    var body: some View {
        ZStack {
            switch stage {
            case .working:
                RestoringScreen(percent: percent)
            case .done:
                WelcomeBackScreen(name: model.profile.displayName, restoredMessages: model.restoredMessages,
                                  samePhone: true, onOpen: onFinish)
            case .failed:
                VStack(spacing: 18) {
                    Spacer(minLength: 0)
                    HeroCircle(icon: .key)
                    Text("Couldn't get your account back").wdFont(24, .bold).multilineTextAlignment(.center)
                    Text(failure).wdFont(17).foregroundStyle(WD.textSoft).multilineTextAlignment(.center).frame(maxWidth: 300)
                    Spacer(minLength: 0)
                    VStack(spacing: 12) {
                        Button("Try again") { stage = .working; percent = 0; Task { await run() } }.buttonStyle(.wdPrimary)
                        Button("Back", action: onBack).buttonStyle(.wdSecondary)
                    }
                    .frame(maxWidth: 420)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
                .wdScreen()
            }
        }
        .animation(.easeInOut(duration: 0.3), value: stage)
        .task {
            if let sampleFailure { failure = sampleFailure; stage = .failed } else { await run() }
        }
    }

    private func run() async {
        do {
            try await model.continueAsPreviousAccount { percent = $0 }
            stage = .done
        } catch {
            AppLog.error("recovery", "Continuing as the earlier account failed: \(error)")
            // The words held here are no longer the account's. Nothing is erased for it.
            let replaced = (error as? AccountError) == .noAccountForKey || (error as? AccountError) == .wordsReplaced
            failure = (replaced ? AccountError.wordsReplaced : error as? AccountError)?.localizedDescription ?? error.localizedDescription
            // Ask the server what it now says about the saved words. If they are no good, back to "Welcome back",
            // which says so and what to do.
            if replaced {
                await model.checkForPreviousAccount()
                if case .unusable = model.previousAccount { return onBack() }
            }
            stage = .failed
        }
    }
}

/// Five-segment progress line on screens 2 to 6.
struct StepBar: View {
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { index in
                Capsule().fill(index <= current ? WD.blue : WD.secondary).frame(height: 4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .accessibilityElement()
        .accessibilityLabel("Step \(current) of 5")
    }
}

// MARK: - 01 Welcome

struct WelcomeScreen: View {
    var onStart: () -> Void
    /// "I already have an account": a second screen asks where it is.
    var onExisting: () -> Void

    var body: some View {
        FillScroll {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 12) {
                    Image("LogoMessenger")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 190, height: 190)
                        .accessibilityLabel("WireDog Private Messenger logo")
                    Text("WireDog Private Messenger")
                        .wdFont(34, .bold)
                        .frame(maxWidth: 300)
                    Text("No phone numbers required.\nJust freedom & privacy.")
                        .wdFont(20)
                        .lineSpacing(3)
                        .frame(maxWidth: 290)
                        .padding(.top, 20)
                }
                .multilineTextAlignment(.center)
                Spacer(minLength: 0)
                VStack(spacing: 12) {
                    Button("Get started", action: onStart).buttonStyle(.wdPrimary)
                    Button("I already have an account", action: onExisting).buttonStyle(.wdSecondary)
                    agreement
                }
                // On an iPad or a Mac the buttons stop at a comfortable width instead of spanning the screen.
                .frame(maxWidth: 420)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .wdScreen()
    }
}

extension WelcomeScreen {
    /// Where the Terms and Privacy Policy are named before anything is collected. Each opens in the browser.
    @ViewBuilder var agreement: some View {
        if let terms = AppConfig.termsURL, let privacy = AppConfig.privacyPolicyURL {
            Text("By continuing you agree to the [Terms](\(terms.absoluteString)) and the [Privacy Policy](\(privacy.absoluteString)).")
                .wdFont(13)
                .foregroundStyle(WD.text2)
                .tint(WD.blue)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
                .padding(.top, 2)
        }
    }
}

// MARK: - 02 Your name

struct NameScreen: View {
    @Environment(AppModel.self) private var model
    var onContinue: () -> Void

    @State private var editing: Bool
    @FocusState private var focused: Bool

    init(editing: Bool = false, onContinue: @escaping () -> Void) {
        _editing = State(initialValue: editing)
        self.onContinue = onContinue
    }

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            StepBar(current: 1)
            FillScroll {
                VStack(alignment: .leading, spacing: 0) {
                    Text("What do you want to be called?")
                        .wdFont(28, .bold)
                        .padding(.top, 12)
                    VStack(spacing: 20) {
                        Avatar(name: model.profile.displayName, tone: .violet, size: .xl)
                        if editing {
                            TextField("Name", text: $model.profile.displayName)
                                .wdFont(24, .semibold)
                                .multilineTextAlignment(.center)
                                .autocorrectionDisabled()
                                .focused($focused)
                                .submitLabel(.done)
                                .wdField(.focused)
                                .frame(width: 300)
                        } else {
                            Text(model.profile.displayName)
                                .wdFont(34, .bold)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        HStack(spacing: 12) {
                            Button {
                                editing = false
                                model.profile.displayName = NameGenerator.suggest(excluding: model.profile.displayName)
                            } label: {
                                IconLabel(title: "Shuffle", icon: .shuffle)
                            }
                            .buttonStyle(WDButtonStyle(kind: .tonal, compact: true))
                            LinkButton(title: "Type my own") {
                                editing = true
                                focused = true
                            }
                        }
                        Text("This is your displayed name. You can change it any time.")
                            .wdFont(14)
                            .foregroundStyle(WD.text2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 280)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Button("Continue") {
                        // The handle starts from the same name.
                        model.profile.displayName = trimmed
                        model.resetHandle()
                        onContinue()
                    }
                    .buttonStyle(.wdPrimary)
                    .disabled(trimmed.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }

    private var trimmed: String {
        model.profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 03 Your handle

struct HandleScreen: View {
    @Environment(AppModel.self) var model
    var onContinue: () -> Void

    @State var sharing = false
    @State var showQR = false
    @State private var registering = false
    /// The handle exists on the server. Until then it is only a suggestion, so it can't be shared yet.
    @State private var registered = false
    @State private var failure = ""
    @State private var showFailure = false

    var body: some View {
        VStack(spacing: 0) {
            StepBar(current: 2)
            FillScroll {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your handle").wdFont(28, .bold).padding(.top, 12)
                    VStack(spacing: 24) {
                        VStack(spacing: 10) {
                            Text("Your handle").wdFont(14).foregroundStyle(WD.text2)
                            Text(model.profile.handle)
                                .wdMono(25, .bold)
                                .multilineTextAlignment(.center)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 28)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .background(WD.card, in: RoundedRectangle(cornerRadius: 12))

                        HStack(spacing: 8) {
                            action("Share", .share) { sharing = true }
                            action("Copy", .copy) { Clipboard.copy(model.profile.handle) }
                            action("Show QR", .qr) { showQR = true }
                        }

                        Text(registered
                             ? "Give this to people you want to hear from. Nobody can find you without it."
                             : (registering ? "Setting up your handle..." : "Your handle isn't set up yet. Tap Continue to try again."))
                            .wdFont(16)
                            .lineSpacing(3)
                            .foregroundStyle(WD.textSoft)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                    }
                    .frame(maxHeight: .infinity)
                    Button(registering ? "Registering..." : "Continue") {
                        Task { await register() }
                    }
                    .buttonStyle(.wdPrimary)
                    .disabled(registering)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
        .task { await registerOnOpen() }
        .wdAlert(isPresented: $showFailure,
                 WDAlertContent(logID: "handle-registration-failed", title: "Couldn't register your handle", message: failure,
                                confirmTitle: "OK", cancelTitle: nil))
        .sheet(isPresented: $sharing) {
            ShareSheet(items: [Handle.inviteLink(for: model.profile.handle)])
        }
        .sheet(isPresented: $showQR) {
            HandleQRSheet(profile: model.profile)
        }
    }

    /// The handle is made real as soon as the screen opens, so what is shown here can be shared at once.
    private func registerOnOpen() async {
        guard !registered, !registering else { return }
        registering = true
        defer { registering = false }
        do {
            try await model.claimHandle()
            registered = true
        } catch {
            AppLog.error("account", "Registration failed: \(error)")
            failure = error.localizedDescription
            showFailure = true
        }
    }

    private func register() async {
        registering = true
        defer { registering = false }
        do {
            if !registered { try await model.claimHandle(); registered = true }
            onContinue()
        } catch {
            AppLog.error("account", "Registration failed: \(error)")
            failure = error.localizedDescription
            showFailure = true
        }
    }

    private func action(_ title: String, _ icon: Icon, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { IconLabel(title: title, icon: icon, size: 18) }
            .buttonStyle(WDButtonStyle(kind: .tonal, compact: false, height: 40))
            .disabled(!registered)
            .opacity(registered ? 1 : 0.4)
    }
}

/// The QR code behind "Show QR".
struct HandleQRSheet: View {
    let profile: Profile
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(profile.displayName).wdFont(24, .bold)
            QRCard(payload: Handle.inviteLink(for: profile.handle).absoluteString, side: 264)
            Text(profile.handle).wdMono(17)
            Button("Done") { dismiss() }.buttonStyle(.wdSecondary).padding(.top, 8)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(WD.bg.ignoresSafeArea())
        .presentationDetents([.large])
    }
}

// MARK: - 04 Your Recovery Key

struct RecoveryKeySetupScreen: View {
    @Environment(AppModel.self) private var model
    var onContinue: () -> Void

    @State private var words: [String]
    @State private var failure: String?
    @State private var copied: Bool
    @State private var saved: Bool
    /// False when words are given, as in the screen gallery.
    private let makesKey: Bool

    init(words: [String]? = nil, copied: Bool = false, saved: Bool = false, onContinue: @escaping () -> Void) {
        _words = State(initialValue: words ?? [])
        makesKey = words == nil
        _copied = State(initialValue: copied)
        _saved = State(initialValue: saved)
        self.onContinue = onContinue
    }

    var body: some View {
        VStack(spacing: 0) {
            StepBar(current: 3)
            FillScroll {
                VStack(spacing: 10) {
                    Text("Your Recovery Key")
                        .wdFont(28, .bold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                    if words.isEmpty {
                        waiting
                    } else {
                        WordGrid(words: words)
                        CopyKeyButton(copied: $copied, words: words)
                    }
                    Text("Save this Recovery Key somewhere secure, like a password manager.")
                        .wdFont(13)
                        .foregroundStyle(WD.text2)
                        .multilineTextAlignment(.center)
                    Banner(kind: .warning,
                           text: "If you lose this device and this key, nobody, including WireDog, can recover your account.",
                           margin: 0)
                    CheckboxRow(title: "I've saved my Recovery Key", isOn: $saved)
                    Spacer(minLength: 0)
                    Button("Continue", action: onContinue)
                        .buttonStyle(.wdPrimary)
                        .disabled(!saved || words.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 34)
            }
        }
        .wdScreen()
        .task { await make() }
    }

    /// Shown while the key is made, or if that failed.
    @ViewBuilder private var waiting: some View {
        VStack(spacing: 14) {
            if let failure {
                Banner(kind: .error, text: failure, margin: 0)
                Button { Task { await make() } } label: { IconLabel(title: "Try again", icon: .retry) }
                    .buttonStyle(.wdSecondary)
            } else {
                ProgressView().tint(.white)
                Text("Creating your key...").wdFont(15).foregroundStyle(WD.text2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func make() async {
        guard makesKey, words.isEmpty else { return }
        failure = nil
        do {
            words = try await model.prepareRecoveryKey()
            // They are on screen now, so they can become the account's words.
            Task { await model.finishNewRecoveryKey() }
        } catch {
            AppLog.error("recovery", "Couldn't create the key: \(error)")
            failure = error.localizedDescription
        }
    }
}

struct CopyKeyButton: View {
    @Binding var copied: Bool
    let words: [String]

    var body: some View {
        Button {
            Clipboard.copySecret(words.joined(separator: " "))
            copied = true
        } label: {
            if copied {
                IconLabel(title: "Copied", icon: .check, size: 22)
            } else {
                IconLabel(title: "Copy Recovery Key", icon: .copy, size: 22)
            }
        }
        .buttonStyle(WDButtonStyle(kind: .tonal, height: 54, tint: copied ? WD.green : WD.blue))
    }
}

// MARK: - 05 Notifications

struct NotificationsSetupScreen: View {
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            StepBar(current: 4)
            FillScroll {
                VStack(spacing: 0) {
                    VStack(spacing: 18) {
                        HeroCircle(icon: .bell)
                        Text("Never miss a message").wdFont(28, .bold)
                        Text("Enable notifications so you never miss a message.")
                            .wdFont(17)
                            .lineSpacing(4)
                            .foregroundStyle(WD.textSoft)
                            .frame(maxWidth: 300)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxHeight: .infinity)
                    VStack(spacing: 8) {
                        Button("Turn on notifications") {
                            Task {
                                await Notifications.requestPermission()
                                onContinue()
                            }
                        }
                        .buttonStyle(.wdPrimary)
                        LinkButton(title: "Not now", action: onContinue)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }
}

// MARK: - 06 App lock

struct AppLockSetupScreen: View {
    @Environment(AppModel.self) private var model
    var onFinish: () -> Void

    @State private var lock: Bool
    @State private var choosingPIN = false

    init(lockOn: Bool = true, onFinish: @escaping () -> Void) {
        _lock = State(initialValue: lockOn)
        self.onFinish = onFinish
    }

    var body: some View {
        VStack(spacing: 0) {
            StepBar(current: 5)
            FillScroll {
                VStack(spacing: 0) {
                    VStack(spacing: 18) {
                        HeroCircle(icon: AuthMethod.device().icon)
                        Text("Lock the app with \(AuthMethod.device().isBiometric ? AuthMethod.device().name : "your \(AuthMethod.device().name)")").wdFont(28, .bold)
                        Text("Optional. Keep your messages secure if someone gets ahold of your device.")
                            .wdFont(17)
                            .lineSpacing(4)
                            .foregroundStyle(WD.textSoft)
                            .frame(maxWidth: 300)
                        ListGroup(margin: 0) {
                            Toggle(isOn: $lock) {
                                HStack(spacing: 12) {
                                    WDIcon(.lock, 22).foregroundStyle(WD.text2)
                                    Text("\(AuthMethod.device().isBiometric ? AuthMethod.device().name : "Your \(AuthMethod.device().name)") for this app").wdFont(17)
                                }
                            }
                            .toggleStyle(WDToggleStyle())
                            .listRow()
                        }
                        .padding(.top, 12)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxHeight: .infinity)
                    VStack(spacing: 8) {
                        // The button says what will happen: with the switch on it turns the lock on, with it off there is no lock.
                        Button(lock ? "Turn on and start chatting" : "Continue without a lock") { finish() }.buttonStyle(.wdPrimary)
                        LinkButton(title: "Use an app PIN instead") { choosingPIN = true }
                        if lock {
                            LinkButton(title: "Skip for now") {
                                model.appLock = false
                                onFinish()
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
        .fullScreenCover(isPresented: $choosingPIN) {
            PINSetupScreen(purpose: .pin) { chosen in
                do {
                    try model.pin.set(chosen)
                    model.appLock = true
                    model.appLockUsesPIN = true
                    DispatchQueue.main.async { onFinish() }
                    return nil
                } catch let error as AppPIN.SetError { return PINSetupScreen.text(error) }
                catch { return "It couldn't be saved on this device." }
            }
        }
    }

    /// Turning the lock on requires proving it works first.
    private func finish() {
        guard lock else {
            model.appLock = false
            onFinish()
            return
        }
        Task {
            if await DeviceAuth.authenticate(reason: "Turn on app lock") {
                model.appLock = true
                onFinish()
            }
        }
    }
}

// MARK: - I already have an account

/// One question, three plain answers. "On this phone" is the Recovery Key too: a phone that was wiped, signed out or had the
/// app deleted no longer holds the account, so its way back is the 24 words.
struct ExistingAccountScreen: View {
    var onBack: () -> Void
    var onReplace: () -> Void
    var onKeepBoth: () -> Void
    var onRecoveryKey: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "", onBack: onBack)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Bring your account here").wdFont(28, .bold)
                    ListGroup {
                        row(.devices, "Move it to this device", "From a device you still have. The old one is signed out.", onReplace)
                        row(.devices, "Add this device as another", "Both stay signed in.", onKeepBoth)
                        row(.key, "Use my Recovery Key", "For a lost device, or this one after a reinstall or sign out.", onRecoveryKey)
                    }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
        }
        .wdScreen()
    }

    private func row(_ icon: Icon, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(icon: icon, color: WD.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).wdFont(17, .semibold)
                    Text(detail).wdFont(14).foregroundStyle(WD.text2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
            }
            .listRow(minHeight: 72)
        }
        .buttonStyle(.plain)
    }
}
