import SwiftUI

// MARK: - Buttons

struct WDButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, tonal, destructive }

    var kind: Kind
    /// 40 pt tall, 15 pt text, hugging its label.
    var compact = false
    var height: CGFloat? = nil
    var tint: Color? = nil

    @Environment(\.isEnabled) var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(WDButtonLabelStyle())
            .wdFont(compact ? 15 : 17, .semibold)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 16 : 0)
            .frame(maxWidth: compact ? nil : .infinity)
            .frame(minHeight: height ?? (compact ? 40 : 50))
            .background { background }
            .overlay {
                if kind == .secondary {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(WD.outline, lineWidth: 1.5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }

    private var foreground: Color {
        if let tint { return tint }
        return kind == .destructive ? WD.redText : .white
    }

    @ViewBuilder private var background: some View {
        switch kind {
        case .primary: WD.primaryGradient
        case .secondary: Color.clear
        case .tonal: WD.secondary
        case .destructive: WD.red.opacity(0.16)
        }
    }
}

private struct WDButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            configuration.title
        }
    }
}

extension ButtonStyle where Self == WDButtonStyle {
    static var wdPrimary: WDButtonStyle { .init(kind: .primary) }
    static var wdSecondary: WDButtonStyle { .init(kind: .secondary) }
    static var wdTonal: WDButtonStyle { .init(kind: .tonal) }
    static var wdDestructive: WDButtonStyle { .init(kind: .destructive) }
}

/// A button label with a leading icon.
struct IconLabel: View {
    let title: String
    let icon: Icon
    var size: CGFloat = 20

    var body: some View {
        Label {
            Text(title)
        } icon: {
            WDIcon(icon, size)
        }
    }
}

/// Red gradient text link.
struct LinkButton: View {
    let title: String
    var size: CGFloat = 16
    var minHeight: CGFloat = 44
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .wdFont(size, .semibold)
                .foregroundStyle(WD.linkGradient)
                .frame(minWidth: 44, minHeight: minHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Toggle and checkbox

/// The design's 51 x 31 switch.
struct WDToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            Capsule()
                .fill(configuration.isOn ? WD.green : WD.divider)
                .frame(width: 51, height: 31)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 27, height: 27).padding(2)
                }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.18)) { configuration.isOn.toggle() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

struct CheckboxRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(isOn ? WD.blue : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(isOn ? WD.blue : Color(hex: 0x6C7482), lineWidth: 2)
                    }
                    .overlay {
                        if isOn { WDIcon(.check, 18, weight: .bold).foregroundStyle(WD.ink) }
                    }
                    .frame(width: 26, height: 26)
                Text(title).wdFont(16)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "Checked" : "Not checked")
    }
}

/// Round selection mark used when picking group members.
struct SelectionDot: View {
    let isOn: Bool

    var body: some View {
        Circle()
            .fill(isOn ? WD.blue : .clear)
            .overlay { Circle().strokeBorder(isOn ? WD.blue : Color(hex: 0x6C7482), lineWidth: 2) }
            .overlay { if isOn { WDIcon(.check, 14, weight: .bold).foregroundStyle(WD.ink) } }
            .frame(width: 26, height: 26)
    }
}

// MARK: - Fields

enum FieldState {
    case normal, focused, valid, invalid

    var borderColor: Color {
        switch self {
        case .normal: return WD.border
        case .focused: return WD.blue
        case .valid: return WD.green
        case .invalid: return WD.red
        }
    }
}

extension View {
    func wdField(_ state: FieldState = .normal, minHeight: CGFloat = 50) -> some View {
        self
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(WD.secondary, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(state.borderColor, lineWidth: 1) }
    }
}
