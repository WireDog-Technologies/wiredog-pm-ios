import LocalAuthentication
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// What this device will actually ask when the app asks the person to prove it is them, so the words and the picture on
/// screen say the right thing: Face ID on an iPhone, Touch ID on a Mac or an older phone, a passcode, a Mac's account
/// password, or the app PIN when that is the lock.
enum AuthMethod: Equatable {
    case faceID, touchID, opticID, passcode, password, pin

    /// What the device itself would ask.
    static func device() -> AuthMethod {
        let context = LAContext()
        var error: NSError?
        // Asking whether it can be done is what fills in the kind of biometry.
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        default: return ProcessInfo.processInfo.isiOSAppOnMac ? .password : .passcode
        }
    }

    var isBiometric: Bool { self == .faceID || self == .touchID || self == .opticID }

    /// "Face ID", "Touch ID", "passcode", "password", "PIN" (for use inside a sentence).
    var name: String {
        switch self {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        case .passcode: return "passcode"
        case .password: return "password"
        case .pin: return "PIN"
        }
    }

    /// The start of a sentence: "Face ID", "Your passcode".
    var subject: String { isBiometric ? name : "Your \(name)" }

    var icon: Icon {
        switch self {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .lock
        }
    }

    private var deviceWord: String {
        ProcessInfo.processInfo.isiOSAppOnMac ? "Mac" : (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "device")
    }

    /// The big line on a screen that is waiting for the check.
    var heading: String {
        switch self {
        case .faceID: return "Look at your \(deviceWord)"
        case .touchID: return "Use Touch ID"
        case .opticID: return "Use Optic ID"
        case .passcode: return "Enter your passcode"
        case .password: return "Enter your password"
        case .pin: return "Enter your PIN"
        }
    }

    /// A button: "Continue with Face ID", "Continue with password".
    func button(_ verb: String) -> String { "\(verb) with \(name)" }

    /// The device's own passcode, by the name that fits it: "password" on a Mac, "iPad passcode", "phone passcode".
    private var passcodeWord: String {
        if ProcessInfo.processInfo.isiOSAppOnMac { return "password" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad passcode" : "device passcode"
    }

    /// The lock choice in settings: what the device would ask, in short.
    var lockChoice: String {
        switch self {
        case .faceID, .opticID, .touchID: return "\(name) or \(passcodeWord)"
        case .passcode: return UIDevice.current.userInterfaceIdiom == .pad ? "iPad passcode" : "Device passcode"
        case .password: return "Mac password"
        case .pin: return "App PIN"
        }
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }

    /// The Recovery Key stays on this device and is cleared after 2 minutes.
    static func copySecret(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
    }
}

enum Notifications {
    /// What the Notifications screen offers for the state iOS reports.
    enum PermissionOffer: Equatable {
        /// The app has never asked, or the person said "Not now" at signup. iOS lets the app ask, so offer to.
        case turnOn
        /// The person said no to iOS. Only iOS Settings can change that.
        case openSettings
        case nothing
    }

    static func offer(for status: UNAuthorizationStatus) -> PermissionOffer {
        switch status {
        case .notDetermined: return .turnOn
        case .denied: return .openSettings
        default: return .nothing
        }
    }

    static func currentStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func requestPermission() async {
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            AppLog.info("notifications", "Permission granted: \(granted)")
            if granted { await MainActor.run { UIApplication.shared.registerForRemoteNotifications() } }
        } catch {
            AppLog.error("notifications", "Permission request failed: \(error.localizedDescription)")
        }
    }

    /// Asks Apple for a push token, if the person has allowed notifications. The token arrives in `AppDelegate`.
    @MainActor
    static func registerForApplePush() {
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// The number on the app's icon.
    static func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
    }

    /// Alerts for messages already read in the app are cleared when it opens.
    static func clearDelivered() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// Stops Apple delivering push notifications to this app.
    @MainActor
    static func unregisterFromApplePush() {
        UIApplication.shared.unregisterForRemoteNotifications()
        AppLog.info("notifications", "Unregistered from Apple push")
    }
}
