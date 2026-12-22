import SwiftUI

@main
struct WireDogMessengerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppConfig.shared

    init() {
        let info = Bundle.main.infoDictionary
        AppLog.info("app", "Launched \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?")), "
            + "\(ProcessInfo.processInfo.operatingSystemVersionString), "
            + "server \(AppConfig.apiBaseURL?.host() ?? "not set")")
    }

    @State private var voicePlayer = VoicePlayer()


    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(voicePlayer)
                .preferredColorScheme(.dark)
                .tint(WD.blue)
                .task {
                    // The platform side of notifications, which tests leave out.
                    model.registerForPush = { Notifications.registerForApplePush() }
                    model.unregisterFromPush = { Notifications.unregisterFromApplePush() }
                    model.setBadge = { Notifications.setBadge($0) }
                    model.updateBadge()
                    AppDelegate.onToken = { model.pushTokenArrived($0) }
                    AppDelegate.conversationInView = { model.conversationInView }
                    if let token = AppDelegate.latestToken { model.pushTokenArrived(token) }
                }
        }
    }
}
