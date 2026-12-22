import SwiftUI
import UIKit

// MARK: - Asking for the PIN

/// Shown over everything when the app or a sensitive action needs the PIN.
struct PINEntryScreen: View {
    @Environment(AppModel.self) private var model
    let challenge: PINChallenge
    @State private var entry = ""

    var body: some View {
        VStack(spacing: 26) {
            HStack {
                if challenge.cancellable { Button("Cancel") { model.cancelPIN() }.wdFont(17).foregroundStyle(WD.blue) }
                Spacer()
            }
            .frame(height: 44)
            Spacer(minLength: 0)
            Image("LogoMessenger").resizable().scaledToFit().frame(width: 90, height: 90).accessibilityHidden(true)
            Text("Enter your PIN").wdFont(24, .bold)
            Text(challenge.reason).wdFont(15).foregroundStyle(WD.textSoft).multilineTextAlignment(.center)
            if let message = challenge.message {
                Text(message).wdFont(14).foregroundStyle(WD.redText).multilineTextAlignment(.center).frame(maxWidth: 300)
            }
            PINPad(entry: $entry, length: length)
            // Only for a PIN saved before the number of digits was kept: it has to be sent by hand.
            if length == nil {
                Button("OK") { send() }
                    .buttonStyle(.wdPrimary)
                    .disabled(entry.count < AppPIN.shortest)
                    .frame(maxWidth: 360)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .wdScreen()
        .onChange(of: challenge.message) { _, _ in entry = "" }
        // The last digit is typed: it is checked at once. A wrong one clears the dots and says so.
        .onChange(of: entry) { _, now in
            guard let length, now.count == length else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                if entry.count == length { send() }
            }
        }
    }

    private var length: Int? { model.pin.length }

    private func send() {
        let tried = entry
        entry = ""
        model.submitPIN(tried)
    }
}

/// Puts the PIN screen above whatever is showing, even a full-screen cover, then takes it away again.
@MainActor
enum PINPresenter {
    private static var window: UIWindow?

    /// The PIN screen gets a window of its own, above the lock and the app, so it is always where the person can see it
    /// (the keypad is drawn by the app, so it needs no keyboard and never has to be the key window).
    static func install(on model: AppModel) {
        model.pinPresenter = { model in
            guard window == nil else { return }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
                AppLog.error("lock", "There is no screen to ask for the PIN on")
                return
            }
            let controller = UIHostingController(rootView: PINHost().environment(model))
            controller.view.backgroundColor = .clear
            let made = UIWindow(windowScene: scene)
            made.windowLevel = UIWindow.Level.alert + 200
            made.rootViewController = controller
            made.isHidden = false
            window = made
            AppLog.info("lock", "The PIN screen is up")
        }
        model.pinDismisser = {
            window?.isHidden = true
            window = nil
        }
    }
}

private struct PINHost: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let challenge = model.pinChallenge { PINEntryScreen(challenge: challenge) } else { WD.bg.ignoresSafeArea() }
    }
}

// MARK: - Choosing a PIN

/// Type it twice. Used for the PIN and for the duress PIN.
struct PINSetupScreen: View {
    enum Purpose { case pin, duress }

    @Environment(\.dismiss) private var dismiss
    let purpose: Purpose
    /// The number of digits it has to have (the duress PIN has as many as the PIN). Nil when it is the person's choice.
    var fixedLength: Int?
    /// Called with the PIN once it has been typed twice and checked. Returns an error text, or nil when it was saved.
    var onChosen: (String) -> String?

    @State private var first = ""
    @State private var entry = ""
    @State private var confirming = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 26) {
            HStack {
                Button("Cancel") { dismiss() }.wdFont(17).foregroundStyle(WD.blue)
                Spacer()
            }
            .frame(height: 44)
            Spacer(minLength: 0)
            Text(title).wdFont(24, .bold)
            Text(subtitle).wdFont(15).foregroundStyle(WD.textSoft).multilineTextAlignment(.center).frame(maxWidth: 300)
            if let problem { Text(problem).wdFont(14).foregroundStyle(WD.redText).multilineTextAlignment(.center).frame(maxWidth: 300) }
            PINPad(entry: $entry, length: length)
            // The first time, the number of digits is the person's choice, so they say when they are done. After that the
            // number is known, and the PIN goes on by itself.
            if length == nil {
                Button("Next") { next() }
                    .buttonStyle(.wdPrimary)
                    .disabled(entry.count < AppPIN.shortest)
                    .frame(maxWidth: 360)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .wdScreen()
        .onChange(of: entry) { _, now in
            guard let length, now.count == length else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                if entry.count == length { next() }
            }
        }
    }

    /// How many digits are expected now, when that is known.
    private var length: Int? { confirming ? first.count : fixedLength }

    private var title: String {
        switch (purpose, confirming) {
        case (.pin, false): return "Choose a PIN"
        case (.pin, true): return "Type it again"
        case (.duress, false): return "Choose a duress PIN"
        case (.duress, true): return "Type the duress PIN again"
        }
    }

    private var subtitle: String {
        confirming ? "To make sure it is the one you meant."
                   : (purpose == .pin ? "4 to 12 digits. If you forget it, you will need your Recovery Key."
                                      : "Entering it erases everything on this device at once, and nothing shows that it did. It must differ from your PIN.")
    }

    private func next() {
        if !confirming {
            if let reason = AppPIN.problem(with: entry) { problem = Self.text(reason); entry = ""; return }
            first = entry
            entry = ""
            problem = nil
            confirming = true
        } else if entry == first {
            if let message = onChosen(first) { problem = message; entry = ""; confirming = false; first = "" }
            else { dismiss() }
        } else {
            problem = "Those didn't match. Start again."
            entry = ""
            first = ""
            confirming = false
        }
    }

    static func text(_ error: AppPIN.SetError) -> String {
        switch error {
        case .notDigits: return "Use digits only."
        case .tooShort: return "Use at least 4 digits."
        case .tooLong: return "Use at most 12 digits."
        case .tooEasy: return "That is too easy to guess. Avoid one repeated digit or a run like 1234."
        case .sameAsPIN: return "That is the same as your other PIN. Choose a different one."
        case .differentLength: return "Your PIN and your duress PIN must have the same number of digits."
        }
    }
}

// MARK: - Settings: App lock

struct AppLockScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var settingPIN = false
    @State private var settingDuress = false
    @State private var confirmDuress = false
    @State private var confirmErase = false
    @State private var refused: String?
    @State private var renew = 0

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "App lock", backTitle: "Settings", onBack: router.backAction)
            ScrollView {
                VStack(spacing: 10) {
                    ListGroup {
                        choice("Off", checked: !model.appLock) { change { model.appLock = false; model.appLockUsesPIN = false } }
                        choice(AuthMethod.device().lockChoice, checked: model.appLock && !model.appLockUsesPIN) {
                            change { model.appLock = true; model.appLockUsesPIN = false }
                        }
                        choice("App PIN", checked: model.appLock && model.appLockUsesPIN) {
                            if model.pin.isSet { change { model.appLock = true; model.appLockUsesPIN = true } } else { change { settingPIN = true } }
                        }
                    }
                    if model.appLock {
                        ListGroup {
                            ForEach(AuthPolicy.lockTimeouts, id: \.seconds) { option in
                                choice(option.label, checked: model.appLockTimeout == option.seconds) {
                                    change { model.appLockTimeout = option.seconds }
                                }
                            }
                        }
                        .padding(.top, 8)
                        Footnote(text: "How long the app can be away before the lock asks again. A quick switch to another app does not lock it.")
                    }
                    Footnote(text: "The lock asks again after the app has been away for the time chosen above. Showing your Recovery Key, linking a device, moving to a new device and deleting your account always ask too: with the PIN if you use one, otherwise with the device's own check (Face ID or Touch ID, or its passcode or password).")
                    if model.appLock && model.appLockUsesPIN {
                        ListGroup {
                            NavRow(title: "Change PIN", minHeight: 56) { change { settingPIN = true } }
                            NavRow(title: "Duress PIN", value: model.pin.hasDuress ? "On" : "Off", minHeight: 56) {
                                if model.pin.hasDuress { change { model.pin.removeDuress(); renew += 1 } } else { change { confirmDuress = true } }
                            }
                            ToggleRow(title: "Erase everything after 10 wrong PINs", isOn: Binding(
                                get: { model.pin.erasesAfterTenWrong },
                                set: { on in if on { change { confirmErase = true } } else { change { model.pin.erasesAfterTenWrong = false; renew += 1 } } }))
                        }
                        .padding(.top, 8)
                        Footnote(text: "A duress PIN is a second PIN. Typing it anywhere the app asks for your PIN erases everything on this device at once: your chats, files, keys and Recovery Key, with no warning and no way back from this device. The app then looks like it was just installed. Your account stays on WireDog's servers, and your Recovery Key (kept somewhere else) can bring it back on another device. It protects you only if you open the app with the PIN, not Face ID, so choose App PIN for this.")
                    }
                    if let refused { Text(refused).wdFont(14).foregroundStyle(WD.redText).padding(.horizontal, 20) }
                }
                .id(renew)
                .padding(.top, 8)
            }
        }
        .wdScreen()
        .fullScreenCover(isPresented: $settingPIN) {
            PINSetupScreen(purpose: .pin) { chosen in
                do {
                    try model.pin.set(chosen)
                    model.appLock = true
                    model.appLockUsesPIN = true
                    renew += 1
                    return nil
                } catch let error as AppPIN.SetError { return PINSetupScreen.text(error) }
                catch { return "It couldn't be saved on this device." }
            }
        }
        .fullScreenCover(isPresented: $settingDuress) {
            PINSetupScreen(purpose: .duress, fixedLength: model.pin.length) { chosen in
                do { try model.pin.setDuress(chosen); renew += 1; return nil }
                catch let error as AppPIN.SetError { return PINSetupScreen.text(error) }
                catch { return "It couldn't be saved on this device." }
            }
        }
        .wdAlert(isPresented: $confirmDuress,
                 WDAlertContent(logID: "pin-option", title: "Set a duress PIN?",
                                message: "Entering it erases everything on this device immediately, and cannot be undone from this device. Only set one if you understand that.",
                                confirmTitle: "Continue")) { settingDuress = true }
        .wdAlert(isPresented: $confirmErase,
                 WDAlertContent(logID: "pin-option", title: "Erase after 10 wrong PINs?",
                                message: "Ten wrong PINs in a row will erase everything on this device. A child or a slip of the finger could do it.",
                                confirmTitle: "Turn on")) { model.pin.erasesAfterTenWrong = true; renew += 1 }
    }

    private func choice(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).wdFont(17)
                Spacer(minLength: 0)
                if checked { WDIcon(.check, 18).foregroundStyle(WD.blue) }
            }
            .listRow(minHeight: 56)
        }
        .buttonStyle(.plain)
    }

    /// A change to the lock needs the person to prove it first (the old PIN if there is one, else Face ID or the passcode).
    private func change(_ action: @escaping () -> Void) {
        Task {
            if await model.authorize(reason: "Change app lock", fresh: true) { action(); renew += 1 }
        }
    }
}
