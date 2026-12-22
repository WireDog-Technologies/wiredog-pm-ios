import SwiftUI

/// On the OLD phone: scan the code on the new phone, send the account, and let go once the new phone has it.
struct MoveToNewPhoneFlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Step { case intro, scan, confirm, moving }
    @State private var step: Step = .intro
    @State private var outgoing = OutgoingTransfer()
    @State private var scanned = ""
    @State private var rejected = false

    var body: some View {
        switch step {
        case .intro:
            intro
        case .scan:
            ScannerScreen(title: "Scan the new device",
                          message: rejected ? "That isn't a code from the new device. Open the app on the new device."
                                            : "Point your camera at the code on your new device.",
                          onClose: { dismiss() },
                          onScanned: { code in
                              guard step == .scan else { return }
                              // Nothing is sent from here: scanning only leads to the question.
                              guard TransferInvite(code: code)?.purpose == .move else { rejected = true; return }
                              scanned = code
                              step = .confirm
                          })
        case .confirm:
            confirm
        case .moving:
            progress
        }
    }

    private var intro: some View {
        VStack(spacing: 0) {
            NavBar(backTitle: "Cancel", onBack: { dismiss() })
            FillScroll {
                VStack(spacing: 16) {
                    HeroCircle(icon: .iphone)
                    Text("Transfer data to new device").wdFont(28, .bold)
                    Text("Your account, chats, contacts and settings move to your new device. Photos and files that are still available download there again.")
                        .wdFont(17).lineSpacing(4).foregroundStyle(WD.textSoft).frame(maxWidth: 310)
                    VStack(alignment: .leading, spacing: 10) {
                        point("On the new device, install the app, tap Get started, then Move from another device.")
                        point("This device is signed out and erased when it finishes. Nobody you chat with is told.")
                        point("Both devices must be on the same Wi-Fi network. Keep them unlocked and close together until it is done.")
                    }
                    .frame(maxWidth: 310, alignment: .leading)
                    .padding(.top, 6)
                    Spacer(minLength: 0)
                    Button("Continue") { step = .scan }.buttonStyle(.wdPrimary)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }

    private var confirm: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                HeroCircle(icon: .warning, color: WD.yellow, background: WD.yellow.opacity(0.15))
                Text("Move your account?").wdFont(26, .bold)
                Text("Your account, chats and Recovery Key go to the device whose code you scanned. This device is then erased.")
                    .wdFont(17).lineSpacing(4).foregroundStyle(WD.textSoft).frame(maxWidth: 310)
                Text("Only continue if that device is yours and next to you. Never scan a code someone sent you.")
                    .wdFont(17, .semibold).lineSpacing(4).frame(maxWidth: 310)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
            VStack(spacing: 12) {
                Button { approve() } label: {
                    IconLabel(title: model.authMethod.button("Transfer"), icon: model.authMethod.icon, size: 22)
                }
                .buttonStyle(.wdPrimary)
                Button("Cancel") { dismiss() }.buttonStyle(.wdSecondary)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 40)
        .wdScreen()
    }

    /// Face ID (or the passcode) every time: after this the account leaves and this device is erased.
    private func approve() {
        Task {
            guard await model.authorize(reason: "Move your account to a new device", fresh: true), step == .confirm else { return }
            step = .moving
            await outgoing.send(code: scanned, model: model)
        }
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            WDIcon(.check, 16).foregroundStyle(WD.blue).padding(.top, 3)
            Text(text).wdFont(15).foregroundStyle(WD.textSoft).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var progress: some View {
        switch outgoing.stage {
        case .failed(let reason):
            VStack(spacing: 0) {
                VStack(spacing: 16) {
                    HeroCircle(icon: .warning, color: WD.redText, background: WD.red.opacity(0.14))
                    Text("Couldn't move your account").wdFont(26, .bold)
                    Text(reason).wdFont(17).lineSpacing(4).foregroundStyle(WD.textSoft).frame(maxWidth: 300)
                    Text("Nothing was changed on this device.").wdFont(15).foregroundStyle(WD.text2)
                }
                .multilineTextAlignment(.center)
                .frame(maxHeight: .infinity)
                VStack(spacing: 12) {
                    Button("Try again") { outgoing = OutgoingTransfer(); step = .scan }.buttonStyle(.wdPrimary)
                    Button("Close") { dismiss() }.buttonStyle(.wdSecondary)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 40)
            .wdScreen()
        case .sending(let fraction):
            TransferProgressScreen(icon: .iphone, percent: Int(fraction * 100),
                                   message: "Keep both devices close together and unlocked until this finishes. This device is signed out when it is done.",
                                   onCancel: {})
        default:
            TransferProgressScreen(icon: .iphone, percent: 0,
                                   message: "Connecting to your new device. Keep both devices close together and unlocked.",
                                   onCancel: {})
        }
    }
}
