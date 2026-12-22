import SwiftUI

/// A warning from the public key list. Shown at the top of the chat list until the person has read it.
struct TransparencyBanner: View {
    @Environment(AppModel.self) private var model
    let alert: TransparencyAlert
    @State private var showing = false

    private var text: String {
        if alert.kind == .contactKeyMismatch, let id = alert.accountID, let name = model.keyWarningName(id) {
            return "\(name)'s encryption key failed WireDog's key check. Don't share anything private with them. Contact support."
        }
        return "WireDog's key check found a problem. Contact support."
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            WDIcon(.warning, 22).foregroundStyle(WD.redText).padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                Text("Key check warning").wdFont(15, .semibold)
                Text(text).wdFont(14).foregroundStyle(WD.textSoft)
                HStack(spacing: 12) {
                    Button("Learn more") { showing = true }
                        .buttonStyle(WDButtonStyle(kind: .tonal, compact: true))
                    LinkButton(title: "Dismiss", size: 15, minHeight: 40) { model.dismissTransparencyAlert(alert.id) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(WD.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .alert("What this means", isPresented: $showing) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("WireDog keeps a list of which encryption key belongs to which account, and this device checks keys against it. This warning means what the server showed this device doesn't fit that list. It can be a real attack, or a fault. Compare safety numbers with the person in person or by another way, and contact support if it stays.")
        }
    }
}

/// On a contact's info screen: whether their key passed the key check.
struct TransparencyRow: View {
    let status: TransparencyStatus

    var body: some View {
        HStack(spacing: 12) {
            IconTile(icon: .shield, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text("Key check").wdFont(17)
                Text(detail).wdFont(13).foregroundStyle(WD.text2)
            }
            Spacer(minLength: 0)
            Text(label).wdFont(13, .semibold).foregroundStyle(color)
        }
        .listRow()
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch status { case .verified: return WD.green; case .unverified: return WD.text2; case .mismatch: return WD.redText }
    }
    private var label: String {
        switch status { case .verified: return "Verified"; case .unverified: return "Not yet"; case .mismatch: return "Doesn't match" }
    }
    private var detail: String {
        switch status {
        case .verified: return "Their encryption key passed WireDog's key check."
        case .unverified: return "Not checked yet. It is checked the next time they write to you."
        case .mismatch: return "Their key failed WireDog's key check. Don't trust this chat."
        }
    }
}
