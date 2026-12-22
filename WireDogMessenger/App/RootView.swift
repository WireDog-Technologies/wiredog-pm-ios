import SwiftUI

struct RootView: View {
    var body: some View {
        #if DEMO_DATA
        if let screen = LaunchOptions.screen {
            GalleryScreen(id: screen)
        } else {
            AppRootView()
        }
        #else
        AppRootView()
        #endif
    }
}

private struct AppRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    @State private var locked = false
    /// When the app went to the background, for the lock's timeout.
    @State private var backgroundedAt: Date?
    /// The Face ID prompt was dismissed or failed, so offer a way to ask again.
    @State private var failedToUnlock = false
    @State private var unlocking = false

    var body: some View {
        content
            .fullScreenCover(isPresented: Binding(get: { model.call != nil },
                                                  set: { if !$0 { model.endCall() } })) {
                // Handed down by name: on a Mac a presented screen can miss the shared app data.
                CallScreen().environment(model)
            }
            .overlay {
                // The policies changed: read and accepted before anything else.
                if model.phase == .main, model.ban == nil, let change = model.legalChange { LegalAcceptScreen(change: change) }
            }
            .overlay {
                if model.ban != nil { BannedScreen() } else if model.deviceBlocked { DeviceBlockedScreen() }
            }
            .overlay {
                // A version that is no longer allowed, or the service being down, comes before everything.
                switch model.updateDecision {
                case .required(let message): UpdateRequiredScreen(message: message)
                case .maintenance(let message): MaintenanceScreen(message: message)
                default: EmptyView()
                }
            }
            // The lock and the cover for the app switcher live in a window of their own, above everything: an open photo, the
            // camera, a share sheet or a menu cannot show through them.
            .onChange(of: locked) { _, _ in syncLockWindow() }
            .onChange(of: failedToUnlock) { _, _ in syncLockWindow() }
            .onChange(of: model.call == nil) { _, _ in syncLockWindow() }
            .onChange(of: model.hideInSwitcher) { _, _ in syncLockWindow() }
            .task { model.finishShareWipe(); model.collectShares(); await model.refreshAppConfig(); model.publishShareDirectory() }
            .onAppear {
                PINPresenter.install(on: model)
                if model.appLock && model.phase == .main {
                    locked = true
                    model.appIsLocked = true
                    Task { await unlock() }
                }
            }
            .onChange(of: locked) { _, now in
                model.appIsLocked = now
                if !now, scenePhase == .active, let open = model.openChatID { model.markRead(open) }
            }
            .onChange(of: scenePhase) { _, phase in
                AppLog.info("app", "Scene \(phase)")
                // At once, before the system takes its picture of the app.
                syncLockWindow(phase: phase)
                if phase == .active { TempFiles.clearOld() }
                // iOS stops the camera when the app is in the background: a video call pauses it and says so.
                model.callManager.appInBackground(phase == .background)
                model.callManager.appActivity(phase == .active)
                if phase == .background && model.appLock && model.phase == .main {
                    // "Immediately" locks as it leaves (so the app switcher shows the lock). Otherwise the lock waits for the
                    // timeout, counted from now.
                    if model.appLockTimeout <= 0 { locked = true } else { backgroundedAt = Date() }
                } else if phase == .active {
                    if model.appLock, model.phase == .main, !locked, let away = backgroundedAt,
                       Date().timeIntervalSince(away) >= model.appLockTimeout {
                        locked = true
                        model.appIsLocked = true
                    }
                    backgroundedAt = nil
                    if locked { Task { await unlock() } }
                }
                // Coming back to the front: whatever piled up while away already had its push alert.
                if phase == .active, !model.appIsActive { model.catchingUp = true }
                model.appIsActive = (phase == .active)
                if phase == .active {
                    Task { await model.refreshStanding(); await model.refreshAppConfig() }
                    model.finishShareWipe()
                    model.collectShares()
                    model.publishShareDirectory()
                    // The chat that was left open is in view again: what came while it wasn't is read now, not before.
                    if let open = model.openChatID, !locked { model.markRead(open) }
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .onboarding:
            OnboardingFlow()
        case .main:
            MainView()
        case .signedOut:
            SignedOutScreen(onLinkAgain: { model.startOver(link: true) },
                            onRecoveryKey: { model.startOver(restore: true) })
        }
    }

    /// What the window above the app shows: the lock, the cover for the app switcher, or nothing. A call in progress stays
    /// usable above the lock and shows nothing but the call, as before.
    private func syncLockWindow(phase: ScenePhase? = nil) {
        let phase = phase ?? scenePhase
        let showLock = locked && model.call == nil
        let showCover = !showLock && model.hideInSwitcher && phase != .active
        LockWindow.shared.present(showLock ? .lock(showRetry: failedToUnlock) : (showCover ? .cover : nil), model: model) {
            Task { await unlock() }
        }
    }

    private func unlock() async {
        // The Face ID prompt itself makes the app inactive and active again; that must not ask twice.
        guard !unlocking else { return }
        unlocking = true
        failedToUnlock = false
        defer { unlocking = false }
        if await model.authorize(reason: "Unlock your messages", cancellable: false, fresh: true) {
            locked = false
        } else {
            failedToUnlock = true
        }
    }
}

struct PrivacyCover: View {
    var body: some View {
        ZStack {
            WD.bg
            Image("LogoMessenger").resizable().scaledToFit().frame(width: 200, height: 200)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Shown while the app is locked: the logo, with Face ID asking in front of it. Only if the prompt is dismissed
/// or fails does a way to try again appear.
struct LockScreen: View {
    @Environment(AppModel.self) private var model
    var showRetry: Bool
    var onUnlock: () -> Void

    var body: some View {
        ZStack {
            WD.bg
            // The same logo, in the same place, as the cover shown in the app switcher, so nothing jumps.
            Image("LogoMessenger").resizable().scaledToFit().frame(width: 200, height: 200)
                .accessibilityLabel("WireDog Private Messenger, locked")
            if showRetry {
                VStack {
                    Spacer()
                    LinkButton(title: model.authMethod.button("Unlock"), size: 17, minHeight: 48, action: onUnlock)
                        .padding(.bottom, 48)
                }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { if showRetry { onUnlock() } }
    }
}


/// A window above the whole app (photos, the camera, share sheets and menus included) for the lock and the app switcher's cover.
@MainActor
final class LockWindow {
    enum Kind: Equatable {
        case lock(showRetry: Bool)
        case cover
    }

    static let shared = LockWindow()
    private var window: UIWindow?
    private var shown: Kind?

    /// The lock's own screen while it is up, so something that has to appear above it (the PIN screen) can open there.
    var visibleController: UIViewController? { window.flatMap { $0.isHidden ? nil : $0.rootViewController } }

    func present(_ kind: Kind?, model: AppModel, retry: @escaping () -> Void) {
        guard kind != shown || (kind != nil && window == nil) else { return }
        shown = kind
        guard let kind else {
            window?.isHidden = true
            window = nil
            return
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState != .unattached }) else { return }
        let root: AnyView
        switch kind {
        case .lock(let showRetry): root = AnyView(LockScreen(showRetry: showRetry, onUnlock: retry).environment(model))
        case .cover: root = AnyView(PrivacyCover())
        }
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        let made = window ?? UIWindow(windowScene: scene)
        made.windowLevel = UIWindow.Level.alert + 100
        made.rootViewController = host
        // Visible, but never the key window: the app's own window stays that, so what the system asks for (Face ID, the PIN
        // screen, share sheets) still opens where the person can see it.
        made.isHidden = false
        window = made
    }
}
