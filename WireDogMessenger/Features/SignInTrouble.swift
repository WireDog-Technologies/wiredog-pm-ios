import SwiftUI

// MARK: - Sign-in refused

/// At the top of the chat list while the server refuses this device's sign-in without saying it was signed out. After a day
/// it offers ways out. Nothing is erased unless the person chooses a new account and confirms it.
struct SignInTroubleBanner: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingLinkedRestore = false
    @State private var confirmingNewAccount = false

    static let linkedRestoreWarning = WDAlertContent(
        logID: "restore-signs-out-main",
        title: "This signs out your main device",
        message: "Your account moves here, and your main device erases its chats. Linking again is usually better. Words for a different account replace the chats here.",
        confirmTitle: "Continue")

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                WDIcon(.info, 20).foregroundStyle(WD.yellow).padding(.top, 1)
                Text("Can't sign in right now. Your chats are safe on this device.")
                    .wdFont(14).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if model.signInStuck {
                VStack(alignment: .leading, spacing: 0) {
                    if model.isLinkedDevice {
                        LinkButton(title: "Link this device again", size: 15) { model.signInFix = .link }
                    }
                    LinkButton(title: "Use my Recovery Key", size: 15) {
                        if model.isLinkedDevice { confirmingLinkedRestore = true } else { model.signInFix = .recoveryKey }
                    }
                    LinkButton(title: "Start a new account", size: 15) { confirmingNewAccount = true }
                }
                .padding(.leading, 30)
            }
        }
        .bannerBackground(.warning)
        .padding(.horizontal, 16)
        .wdAlert(isPresented: $confirmingLinkedRestore, Self.linkedRestoreWarning) {
            model.signInFix = .recoveryKey
        }
        .sheet(isPresented: $confirmingNewAccount) { StartNewAccountSheet().environment(model) }
    }
}

/// The confirmation for "Start a new account", with a way to save the chats first.
struct StartNewAccountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var exported: URL?
    @State private var showShare = false
    @State private var exporting = false
    @State private var exportFailed = false

    var body: some View {
        // Scrolls, so that nothing is cut off or out of reach with large text on a small screen.
        FillScroll {
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                Text("Start a new account?").wdFont(22, .bold)
                    .fixedSize(horizontal: false, vertical: true)
                Text("The chats on this device will be erased. Export them first if you want to keep a copy.\n\nYour old account is not deleted. If you wrote down its Recovery Key, those words still work. If you haven't, do that first in Settings, Recovery Key.")
                    .wdFont(16).foregroundStyle(WD.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { export(withMedia: true) } label: { label(exporting ? "Exporting..." : "Export chats first") }
                    .buttonStyle(.wdPrimary).disabled(exporting)
                Button { export(withMedia: false) } label: { label("Export without photos and files").wdFont(16, .semibold) }
                    .foregroundStyle(WD.redText).frame(minHeight: 44).disabled(exporting)
                Button {
                    Task {
                        guard await model.authorize(reason: "Start a new account", fresh: true) else { return }
                        dismiss()
                        model.startNewAccount()
                    }
                } label: { label("Erase and start a new account") }
                    .buttonStyle(.wdSecondary).disabled(exporting)
                LinkButton(title: "Cancel") { dismiss() }
            }
            .multilineTextAlignment(.center)
            .padding(24)
        }
        .wdScreen()
        .sheet(isPresented: $showShare) { ShareSheet(items: exported.map { [$0] } ?? []) }
        .alert("Couldn't make the export", isPresented: $exportFailed) { Button("OK", role: .cancel) {} }
    }

    /// A button's words, on as many lines as they need.
    private func label(_ text: String) -> some View {
        Text(text).lineLimit(nil).fixedSize(horizontal: false, vertical: true).padding(.vertical, 10).padding(.horizontal, 8)
    }

    private func export(withMedia: Bool) {
        Task {
            guard await model.authorize(reason: "Export your chats") else { return }
            exporting = true
            defer { exporting = false }
            do {
                exported = try await model.makeChatsExport(withMedia: withMedia)
                showShare = true
            } catch {
                exportFailed = true
            }
        }
    }
}

/// The restore or link screens, over the app, so the chats stay where they are until one of them succeeds.
struct SignInFixScreen: View {
    @Environment(AppModel.self) private var model
    let fix: SignInFix

    var body: some View {
        switch fix {
        case .recoveryKey:
            RestoreFlow(onBack: { model.signInFix = nil }, onFinish: { model.signInFix = nil })
        case .link:
            LinkThisDeviceScreen(deviceName: ThisDevice.name, onSkip: { model.signInFix = nil },
                                 onDone: { model.signInFix = nil })
        }
    }
}
