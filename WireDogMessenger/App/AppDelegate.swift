import UIKit
import UserNotifications

/// Receives what only UIKit hands out: the push token, and a say in how alerts show.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Held here because the token can arrive before the app model is ready for it.
    nonisolated(unsafe) static var latestToken: Data?
    nonisolated(unsafe) static var onToken: ((Data) -> Void)?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Readable copies an earlier launch left behind go first.
        TempFiles.clearOld()
        // Calls: Apple's call screen and the ring that can launch the app, set up before anything else.
        MainActor.assumeIsolated { CallSetup.install() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        // The token is never logged.
        AppLog.info("notifications", "Apple gave this phone a push token")
        Self.latestToken = deviceToken
        Self.onToken?(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        AppLog.error("notifications", "Couldn't get a push token, code \((error as NSError).code)")
    }

    /// The conversation on screen right now (a group id or an account), if any. Set by the app.
    nonisolated(unsafe) static var conversationInView: (@MainActor () -> String?)?

    /// A tap on a message alert: the conversation it was about (a group id or an account), opened by the main screen. Held
    /// until that screen exists, since the tap can be what launches the app.
    nonisolated(unsafe) static var pendingThread: String?
    nonisolated(unsafe) static var onOpenThread: (@MainActor () -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        // Only a plain tap on the alert; the thread id stays on this phone and names no one but the conversation.
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let thread = response.notification.request.content.threadIdentifier
        guard !thread.isEmpty else { return }
        await MainActor.run {
            Self.pendingThread = thread
            Self.onOpenThread?()
        }
    }

    /// Only the chat being read stays quiet. Anywhere else in the app (the chat list, settings, another chat) a
    /// message still gets its banner and sound, so nothing is missed.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The app already has what the push was about (the extension found nothing new), so no generic alert on top of it.
        if notification.request.content.userInfo["wdNothingNew"] != nil { return [] }
        let thread = notification.request.content.threadIdentifier
        let open = await MainActor.run { Self.conversationInView?() }
        if !thread.isEmpty, thread == open { return [] }
        return [.banner, .list, .sound, .badge]
    }
}
