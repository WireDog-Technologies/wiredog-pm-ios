import SwiftUI

/// Nothing works until the app is updated.
struct UpdateRequiredScreen: View {
    let message: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            HeroCircle(icon: .download)
            Text("Update required").wdFont(26, .bold)
            Text("This version of WireDog Private Messenger is no longer supported. Update to keep messaging.")
                .wdFont(16).foregroundStyle(WD.textSoft).multilineTextAlignment(.center).frame(maxWidth: 320)
            if !message.isEmpty {
                Text(message).wdFont(15).foregroundStyle(WD.text2).multilineTextAlignment(.center).frame(maxWidth: 320)
            }
            Spacer()
            Button("Update") { if let url = AppConfig.inviteURL { openURL(url) } }
                .buttonStyle(.wdPrimary)
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WD.bg.ignoresSafeArea())
        .foregroundStyle(.white)
    }
}

struct MaintenanceScreen: View {
    @Environment(AppModel.self) private var model
    let message: String
    @State private var checking = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            HeroCircle(icon: .warning, color: WD.yellow, background: WD.yellow.opacity(0.16))
            Text("Down for maintenance").wdFont(26, .bold)
            Text(message).wdFont(16).foregroundStyle(WD.textSoft).multilineTextAlignment(.center).frame(maxWidth: 320)
            Spacer()
            Button(checking ? "Checking..." : "Try again") {
                Task {
                    checking = true
                    await model.refreshAppConfig(force: true)
                    checking = false
                }
            }
            .buttonStyle(.wdPrimary)
            .disabled(checking)
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WD.bg.ignoresSafeArea())
        .foregroundStyle(.white)
    }
}

/// A newer version is out, at the top of the chat list.
struct UpdateAvailableBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        if case .available(let message) = model.updateDecision, !model.updateBannerClosed {
            // One line: what, an Update link, and a way to close it.
            HStack(spacing: 10) {
                WDIcon(.download, 18).foregroundStyle(WD.blue)
                Text(message.isEmpty ? "A new version is available" : message)
                    .wdFont(15, .semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Button { if let url = AppConfig.inviteURL { openURL(url) } } label: {
                    Text("Update").wdFont(15, .semibold).foregroundStyle(WD.linkGradient)
                        .frame(minWidth: 44, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { model.updateBannerClosed = true } label: {
                    WDIcon(.close, 14).foregroundStyle(WD.text2).frame(width: 32, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(WD.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
    }
}

/// The Privacy Policy or the Terms changed: they are read and accepted again before the app goes on.
struct LegalAcceptScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let change: LegalChange

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("LogoDog").resizable().scaledToFit().frame(width: 120, height: 120)
                .accessibilityHidden(true)
            Text("Terms of Service\n& Privacy Policy Updates").wdFont(24, .bold).multilineTextAlignment(.center)
            if !change.summary.isEmpty {
                Text(change.summary).wdFont(16).foregroundStyle(WD.textSoft).multilineTextAlignment(.center).frame(maxWidth: 320)
            }
            Text("By tapping Agree, you agree to WireDog's Terms of Service and acknowledge that you have read our Privacy Policy.")
                .wdFont(15).foregroundStyle(WD.text2).multilineTextAlignment(.center).frame(maxWidth: 320)
            VStack(spacing: 2) {
                if let url = AppConfig.termsURL { externalLink("Terms of Service", url) }
                if let url = AppConfig.privacyPolicyURL { externalLink("Privacy Policy", url) }
            }
            Spacer()
            Button("Agree") { model.acceptLegal() }
                .buttonStyle(.wdPrimary)
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WD.bg.ignoresSafeArea())
        .foregroundStyle(.white)
    }

    /// A link that opens in the browser, with the arrow that says so.
    private func externalLink(_ title: String, _ url: URL) -> some View {
        Button { openURL(url) } label: {
            (Text(title) + Text(" ") + Text(Image(systemName: "arrow.up.right")))
                .wdFont(16, .semibold)
                .foregroundStyle(WD.linkGradient)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), opens in your browser")
    }
}
