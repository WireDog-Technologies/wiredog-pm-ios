import SwiftUI

/// The app icons a person can choose between. The first is the one the app ships with.
struct AppIconChoice: Identifiable, Equatable {
    /// The asset catalog name of the icon, or nil for the original one.
    let alternateName: String?
    let title: String
    let detail: String
    /// A small picture of it for the list (icons themselves can't be shown from the catalog).
    let preview: String

    var id: String { alternateName ?? "default" }

    /// The icon in use. A name the app no longer has (White was once an alternate) means the default.
    static func known(_ name: String?) -> String? {
        all.contains { $0.alternateName == name } ? name : nil
    }

    static let all = [
        AppIconChoice(alternateName: nil, title: "White", detail: "Light background, dark bubble", preview: "IconPreviewWhite"),
        AppIconChoice(alternateName: "AppIconClassic", title: "Classic", detail: "The original", preview: "IconPreviewClassic"),
        AppIconChoice(alternateName: "AppIconNavy", title: "Navy", detail: "Dark background, light bubble", preview: "IconPreviewNavy"),
        AppIconChoice(alternateName: "AppIconOutline", title: "Outline", detail: "Light background, outlined bubble", preview: "IconPreviewOutline"),
    ]
}

/// Settings, Appearance: sender and recipient chat colors, wallpaper and the app icon.
struct AppearanceScreen: View {
    @Environment(Router.self) private var router
    @Environment(AppModel.self) private var model
    @State private var current: String? = AppIconChoice.known(UIApplication.shared.alternateIconName)
    private let look = ChatAppearance.shared

    var body: some View {
        SettingsPage(title: "Appearance", spacing: 14) {
            ChatPreview(incoming: "Here's how your chats look.", outgoing: "Your color and wallpaper apply to every chat.")
            ListGroup {
                appearanceRow("Sender Chat Color", .chatColor) {
                    Circle().fill(look.color.style).frame(width: 26, height: 26)
                        .overlay { Circle().strokeBorder(WD.border, lineWidth: 1) }
                }
                appearanceRow("Recipient Chat Color", .recipientChatColor) {
                    Circle().fill(look.incomingColor.style).frame(width: 26, height: 26)
                        .overlay { Circle().strokeBorder(WD.border, lineWidth: 1) }
                }
                appearanceRow("Wallpaper", .wallpaper) {
                    ZStack {
                        WallpaperView().ignoresSafeArea(.all).frame(width: 20, height: 32)
                    }
                    .frame(width: 20, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(WD.border, lineWidth: 1) }
                }
                // A Mac (the iPad app running there) cannot change its icon, so the row is not offered.
                if UIApplication.shared.supportsAlternateIcons {
                    // Opened from this screen, so it is pushed on top (and has a way back), not swapped in for it.
                    Button { router.push(.appIcon) } label: {
                        HStack(spacing: 12) {
                            Text("App Icon").wdFont(17)
                            Spacer(minLength: 0)
                            // The icon in use now, so the row shows what is chosen.
                            if let choice = AppIconChoice.all.first(where: { $0.alternateName == current }) {
                                Image(choice.preview)
                                    .resizable()
                                    .frame(width: 32, height: 32)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WD.border, lineWidth: 1) }
                                    .accessibilityHidden(true)
                            }
                            WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
                        }
                        .listRow()
                    }
                    .buttonStyle(.plain)

                }
            }
            ListGroup {
                ToggleRow(title: "Send photos and videos in high quality", isOn: Binding(get: { model.sendHighQuality }, set: { model.sendHighQuality = $0 }))
            }
            Footnote(text: "Photos and videos are made smaller before they are sent, so chats take less room on every device. High quality keeps more detail and makes bigger files: photos up to 4096 pixels (3 MB) and videos at a higher bit rate, still at 720p at most.")
        }
        .onAppear { current = UIApplication.shared.alternateIconName }
    }

    private func appearanceRow<Preview: View>(_ title: String, _ route: Route, @ViewBuilder preview: () -> Preview) -> some View {
        Button { router.push(route) } label: {
            HStack(spacing: 12) {
                Text(title).wdFont(17)
                Spacer(minLength: 0)
                preview().accessibilityHidden(true)
                WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
            }
            .listRow()
        }
        .buttonStyle(.plain)
    }
}

/// Settings, Appearance, App icon: pick which icon shows on the home screen.
struct AppIconScreen: View {
    @State private var current: String? = AppIconChoice.known(UIApplication.shared.alternateIconName)
    @State private var failed = false

    var body: some View {
        SettingsPage(title: "App Icon", spacing: 8) {
            ListGroup {
                ForEach(AppIconChoice.all) { choice in
                    Button { choose(choice) } label: { row(choice) }
                        .buttonStyle(.plain)
                }
            }
            Text("The icon changes on your home screen only. Messages, alerts and the app itself look the same.")
                .wdFont(13)
                .foregroundStyle(WD.text2)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Couldn't change the icon", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }

    private func row(_ choice: AppIconChoice) -> some View {
        HStack(spacing: 14) {
            Image(choice.preview)
                .resizable()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(WD.border, lineWidth: 1) }
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.title).wdFont(17)
                Text(choice.detail).wdFont(13).foregroundStyle(WD.text2)
            }
            Spacer(minLength: 0)
            if choice.alternateName == current {
                WDIcon(.check, 20).foregroundStyle(WD.blue)
            }
        }
        .listRow()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(choice.alternateName == current ? [.isButton, .isSelected] : .isButton)
    }

    private func choose(_ choice: AppIconChoice) {
        guard choice.alternateName != current else { return }
        UIApplication.shared.setAlternateIconName(choice.alternateName) { error in
            Task { @MainActor in
                if error == nil { current = choice.alternateName } else { failed = true }
            }
        }
    }
}
