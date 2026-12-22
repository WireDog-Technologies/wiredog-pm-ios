import SwiftUI

// MARK: - 30 Link this device (iPad and Mac)

/// First launch on an iPad or Mac: this device joins the account on the phone. It shows a code; the phone scans it, the
/// person approves with Face ID, and the account crosses over the local network. The new device makes keys of its own.
struct LinkThisDeviceScreen: View {
    @Environment(AppModel.self) private var model
    var deviceName: String
    /// Back to the first screen, to start a new account instead.
    var onSkip: () -> Void
    /// Set when this is shown over the app, to close it once the device has joined.
    var onDone: (() -> Void)? = nil

    @State private var session = IncomingLink()

    let steps = [
        "Open the app on the device that has your account",
        "Go to Settings, then Devices",
        "Tap Link a new device and scan this code",
    ]

    var body: some View {
        FillScroll {
            VStack(spacing: 20) {
                Image("LogoMessenger").resizable().scaledToFit().frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("Add this \(ThisDevice.kind == .mac ? "Mac" : (ThisDevice.kind == .ipad ? "iPad" : "iPhone")) to your account")
                    .wdFont(28, .bold)
                stageView
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .wdFont(14, .bold)
                                .frame(width: 28, height: 28)
                                .background(WD.secondary, in: Circle())
                            Text(step).wdFont(16).foregroundStyle(WD.textSoft)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                Spacer(minLength: 0)
                Text("This device will be called \(deviceName). Both devices need to be on the same Wi-Fi.").wdFont(14).foregroundStyle(WD.text2)
                LinkButton(title: "Back", size: 15, minHeight: 44) { onSkip() }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 492)
            .padding(.horizontal, 48)
            .padding(.top, 44)
            .padding(.bottom, 40)
        }
        .wdScreen()
        .task { session.start(model: model) }
        .onChange(of: session.stage) { if session.stage == .done { onDone?() } }
        .onDisappear { session.cancel() }
    }

    @ViewBuilder private var stageView: some View {
        switch session.stage {
        case .starting:
            ProgressView().frame(width: 300, height: 300)
        case .waiting(let code):
            QRCard(payload: code, side: 300)
            Text("Scan with the app on your device").wdFont(20, .semibold)
        case .receiving(let fraction):
            progress("Receiving your chats", Int(fraction * 100))
        case .joining:
            progress("Joining your account", 100)
        case .done:
            progress("Done", 100)
        case .failed(let why):
            VStack(spacing: 12) {
                Text("It didn't work").wdFont(20, .semibold)
                Text(why).wdFont(15).foregroundStyle(WD.textSoft)
                Button("Try again") { session.cancel(); session.start(model: model) }.buttonStyle(.wdPrimary)
            }
            .frame(width: 300)
        }
    }

    private func progress(_ text: String, _ percent: Int) -> some View {
        VStack(spacing: 14) {
            ProgressBar(percent: percent).frame(width: 260)
            Text("\(text)...").wdFont(18, .semibold)
        }
        .frame(width: 300, height: 300)
    }
}

// MARK: - 31 Approve on the phone

struct LinkApprovalFlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Stage { case scan, confirm, transfer, failed(String) }
    @State private var stage: Stage = .scan
    @State private var invite: TransferInvite?
    @State private var scanned = ""
    @State private var rejected = false
    @State private var session = OutgoingLink()

    var body: some View {
        screen.task { await checkNetwork() }
    }

    @ViewBuilder private var screen: some View {
        switch stage {
        case .scan:
            ScannerScreen(title: "Link a new device",
                          message: rejected ? "That isn't a code from a device that wants to join. Open the app on the iPad or Mac."
                                            : "Point your camera at the code on your iPad or Mac.",
                          onClose: { dismiss() },
                          onScanned: { code in
                              if let found = OutgoingLink.invite(from: code) {
                                  invite = found
                                  scanned = code
                                  stage = .confirm
                              } else {
                                  rejected = true
                              }
                          })
        case .confirm:
            LinkConfirmScreen(deviceName: invite?.deviceName ?? "a new device", kind: invite?.deviceKind,
                              onApprove: approve, onCancel: { dismiss() })
        case .transfer:
            TransferProgressScreen(icon: .tablet, percent: percent,
                                   message: session.slow && session.stage == .connecting
                                       ? "Still trying. Both devices must be on the same Wi-Fi (not a guest network), and Local Network must be on for this app in Settings, Privacy & Security."
                                       : "Keep the app open on both devices, on the same Wi-Fi, until this finishes.",
                                   title: "Linking",
                                   status: session.stage == .connecting ? "Connecting to \(invite?.deviceName ?? "the new device")..." : nil,
                                   onCancel: { dismiss() })
        case .failed(let why):
            VStack(spacing: 16) {
                Text("It didn't work").wdFont(24, .bold)
                Text(why).wdFont(16).foregroundStyle(WD.textSoft).multilineTextAlignment(.center)
                // The code on the other device is still showing, so the same one can be tried again.
                Button("Try again") { stage = .confirm }.buttonStyle(.wdPrimary)
                Button("Close") { dismiss() }.buttonStyle(.wdSecondary)
            }
            .padding(28)
            .wdScreen()
        }
    }

    /// Said before the camera opens, so nobody scans a code on a device that can't reach the other one anyway.
    private func checkNetwork() async {
        if await !LocalNetwork.check() { stage = .failed(TransferError.notOnWiFi.errorDescription ?? "") }
    }

    private var percent: Int {
        switch session.stage {
        case .sending(let fraction): return Int(fraction * 100)
        case .finishing, .done: return 100
        default: return 0
        }
    }

    /// Face ID (or the passcode) first, every time, even if it passed a moment ago.
    private func approve() {
        Task {
            guard await model.authorize(reason: "Link a new device", fresh: true) else { return }
            stage = .transfer
            if await session.send(code: scanned, model: model) { dismiss() }
            else if case .failed(let why) = session.stage { stage = .failed(why) }
        }
    }
}

/// 31a and 35b: the camera screen. Steps that need a second device are still
/// samples: they use no camera and continue when the viewfinder is tapped.
struct ScannerScreen: View {
    let title: String
    let message: String
    var sample = false
    var onClose: () -> Void
    var onScanned: (String) -> Void

    @StateObject private var scanner = QRScanner()

    var body: some View {
        ZStack {
            if !sample && scanner.state == .running {
                CameraPreview(session: scanner.session).ignoresSafeArea()
                Color.black.opacity(0.3).ignoresSafeArea()
            }
            content
        }
        .wdScreen(WD.scannerBackground)
        .task {
            guard !sample else { return }
            scanner.onCode = onScanned
            await scanner.start()
        }
        .onDisappear { scanner.stop() }
    }

    private var content: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).wdFont(17, .semibold)
                HStack {
                    NavIconButton(icon: .close, label: "Close", size: 22, color: .white, action: onClose)
                    Spacer()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            Spacer()
            VStack(spacing: 28) {
                Viewfinder()
                    .contentShape(Rectangle())
                    .onTapGesture { if sample { onScanned("") } }
                Text(notice ?? message)
                    .wdFont(18)
                    .lineSpacing(4)
                    .foregroundStyle(Color(hex: 0xD5D8DF))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            Spacer()
            if scanner.state == .denied {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.wdPrimary)
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
    }

    /// Replaces the instructions when the camera can't be used.
    private var notice: String? {
        guard !sample else { return nil }
        switch scanner.state {
        case .denied: return "Camera access is off. Turn it on in Settings to scan codes."
        case .unavailable: return "This device has no camera to scan with."
        default: return nil
        }
    }
}

/// Scanning someone else's handle code.
struct AddByQRScreen: View {
    var onHandle: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rejected = false

    var body: some View {
        ScannerScreen(title: "Scan QR code",
                      message: rejected ? "That isn't a WireDog handle. Try another code."
                                        : "Point your camera at their code.",
                      onClose: { dismiss() },
                      onScanned: { code in
                          if let handle = Handle.fromScanned(code) {
                              onHandle(handle)
                          } else {
                              rejected = true
                          }
                      })
    }
}

/// 31b.
struct LinkConfirmScreen: View {
    @Environment(AppModel.self) private var model
    let deviceName: String
    var kind: String? = nil
    var onApprove: () -> Void
    var onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.55).ignoresSafeArea()
            SheetPanel(horizontal: 20, bottom: 40, spacing: 14) {
                HeroCircle(icon: kind == "mac" ? .laptop : (kind == "iphone" ? .iphone : .tablet), background: WD.card, diameter: 72, iconSize: 32)
                Text("Link \"\(deviceName)\"?").wdFont(24, .bold)
                Text("It will get your chats and all new messages. Only link a device that is yours and next to you. Never scan a code someone sent you.")
                    .wdFont(16)
                    .lineSpacing(4)
                    .foregroundStyle(WD.textSoft)
                    .frame(maxWidth: 290)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onApprove) { IconLabel(title: model.authMethod.button("Link"), icon: model.authMethod.icon, size: 22) }
                    .buttonStyle(.wdPrimary)
                    .padding(.top, 6)
                Button("Cancel", action: onCancel).buttonStyle(.wdSecondary)
            }
            .multilineTextAlignment(.center)
        }
        .wdScreen()
    }
}

// MARK: - 32 Alert on other devices

struct DeviceAlertBanner: View {
    @Environment(AppModel.self) var model
    let alert: DeviceAlert

    var body: some View {
        Group {
            switch alert {
            case .newDeviceLinked(let kind):
                linked(kind)
            case .oldestSignedOut(let name):
                signedOut(name)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func linked(_ kind: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            WDIcon(.warning, 22).foregroundStyle(WD.yellow).padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                Text("A new \(kind) was linked to your account. Not you?").wdFont(15)
                HStack(spacing: 12) {
                    Button("It was me") { model.deviceAlert = nil }
                        .buttonStyle(WDButtonStyle(kind: .tonal, compact: true))
                    LinkButton(title: "Remove it", size: 15, minHeight: 40) {
                        // The newest device is the one just linked.
                        Task {
                            await model.loadDevices()
                            if let newest = model.devices.last(where: { !$0.thisDevice && $0.number != 1 }) { try? await model.removeDevice(newest) }
                            model.deviceAlert = nil
                        }
                    }
                }
            }
        }
        .bannerBackground(.warning)
    }

    private func signedOut(_ name: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            WDIcon(.info, 22).foregroundStyle(WD.blue).padding(.top, 2)
            Text("\(name) was signed out to make room.").wdFont(15)
            Spacer(minLength: 0)
            NavIconButton(icon: .close, label: "Dismiss", size: 18) { model.deviceAlert = nil }
        }
        .bannerBackground(.info)
    }
}

// MARK: - 33 Signed-out device

struct SignedOutScreen: View {
    var onLinkAgain: () -> Void
    var onRecoveryKey: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                HeroCircle(icon: .devices, color: WD.yellow, background: WD.yellow.opacity(0.15))
                Text("You were signed out").wdFont(28, .bold)
                Text("This device was signed out because a newer one was added. App data on this device has been erased.")
                    .wdFont(17)
                    .lineSpacing(4)
                    .foregroundStyle(WD.textSoft)
                    .frame(maxWidth: 300)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
            VStack(spacing: 8) {
                Button("Link this device again", action: onLinkAgain).buttonStyle(.wdPrimary)
                LinkButton(title: "I have a Recovery Key", action: onRecoveryKey)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 40)
        .wdScreen()
    }
}
