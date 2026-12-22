import SwiftUI

/// Bottom sheet over a dimmed screen, matching the design.
struct SheetPanel<Content: View>: View {
    var horizontal: CGFloat = 16
    var bottom: CGFloat = 34
    var spacing: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: spacing) {
            Capsule().fill(WD.outline).frame(width: 40, height: 5).padding(.bottom, 4)
            content
        }
        .padding(.top, 8)
        .padding(.horizontal, horizontal)
        .padding(.bottom, bottom)
        .frame(maxWidth: .infinity)
        // On an iPad or a Mac the sheet is a panel of the usual column width, not the whole screen.
        .frame(maxWidth: WD.columnWidth)
        .background(WD.secondary,
                    in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16))
    }
}

private struct BottomSheetModifier<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder var panel: () -> Panel

    func body(content: Content) -> some View {
        content.overlay {
            ZStack(alignment: .bottom) {
                if isPresented {
                    Color.black.opacity(0.6)
                        .onTapGesture { isPresented = false }
                        .accessibilityLabel("Close")
                        .transition(.opacity)
                    panel()
                        .transition(.move(edge: .bottom))
                }
            }
            .ignoresSafeArea()
            .animation(.easeOut(duration: 0.22), value: isPresented)
        }
    }
}

struct WDAlertContent {
    /// What the debug log calls this popup. A fixed string by type, because titles can hold names.
    let logID: StaticString
    let title: String
    let message: String
    let confirmTitle: String
    var cancelTitle: String? = "Cancel"
    /// The confirming button first and Cancel at the bottom. This is the app's standard; `false` is only for a popup that
    /// should read the other way.
    var cancelLast = true
    /// A third choice, between the two.
    var otherTitle: String? = nil
}

/// The design's centered confirmation.
struct AlertPanel: View {
    let content: WDAlertContent
    var onCancel: () -> Void
    var onConfirm: () -> Void
    var onOther: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text(content.title).wdFont(18, .bold)
                Text(content.message)
                    .wdFont(15)
                    .foregroundStyle(Color(hex: 0xD5D8DF))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 18)

            if let cancel = content.cancelTitle, !content.cancelLast {
                button(cancel, color: WD.blue, weight: .regular, action: onCancel)
            }
            button(content.confirmTitle,
                   color: content.cancelTitle == nil ? WD.blue : WD.redText,
                   weight: .semibold,
                   action: onConfirm)
            if let other = content.otherTitle { button(other, color: WD.blue, weight: .regular, action: onOther) }
            if let cancel = content.cancelTitle, content.cancelLast {
                button(cancel, color: WD.blue, weight: .regular, action: onCancel)
            }
        }
        .frame(width: 290)
        .background(WD.alertBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .foregroundStyle(.white)
        .accessibilityAddTraits(.isModal)
    }

    private func button(_ title: String, color: Color, weight: Font.Weight,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .wdFont(17, weight)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
    }
}

private struct WDAlertModifier: ViewModifier {
    @Binding var isPresented: Bool
    let alert: WDAlertContent
    var onConfirm: () -> Void
    var onOther: () -> Void = {}

    func body(content: Content) -> some View {
        content.overlay {
            if isPresented {
                ZStack {
                    Color.black.opacity(0.6)
                    AlertPanel(content: alert,
                               onCancel: { AppLog.info("ui", "Alert: cancel (\(alert.logID))"); isPresented = false },
                               // The action runs first: it may need what closing the alert clears.
                               onConfirm: { AppLog.info("ui", "Alert: confirm (\(alert.logID))"); onConfirm(); isPresented = false },
                               onOther: { AppLog.info("ui", "Alert: other (\(alert.logID))"); onOther(); isPresented = false })
                }
                .ignoresSafeArea()
            }
        }
    }
}

extension View {
    func bottomSheet<Panel: View>(isPresented: Binding<Bool>,
                                  @ViewBuilder panel: @escaping () -> Panel) -> some View {
        modifier(BottomSheetModifier(isPresented: isPresented, panel: panel))
    }

    /// The usual alert: a trailing closure is what the confirming button does.
    func wdAlert(isPresented: Binding<Bool>, _ alert: WDAlertContent,
                 onConfirm: @escaping () -> Void = {}) -> some View {
        modifier(WDAlertModifier(isPresented: isPresented, alert: alert, onConfirm: onConfirm, onOther: {}))
    }

    /// With a third choice. Both are labeled and neither has a default: a second closure with a default would take over
    /// the trailing closure of every alert that has only one.
    func wdAlert(isPresented: Binding<Bool>, _ alert: WDAlertContent,
                 onConfirm: @escaping () -> Void, onOther: @escaping () -> Void) -> some View {
        modifier(WDAlertModifier(isPresented: isPresented, alert: alert, onConfirm: onConfirm, onOther: onOther))
    }
}
