import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Design tokens from the v1 design. Dark theme only.
enum WD {
    /// The widest a screen's content gets on an iPad or a Mac. (Wider than any iPhone, so a phone is unaffected.)
    static let columnWidth: CGFloat = 560
    static let bg = Color(hex: 0x0F141A)
    static let card = Color(hex: 0x1A1F29)
    static let secondary = Color(hex: 0x242B36)
    static let border = Color(hex: 0x2B3640)
    static let divider = Color(hex: 0x3A4350)
    static let blue = Color(hex: 0x4A91E3)
    static let green = Color(hex: 0x2ECC71)
    static let red = Color(hex: 0xE84C3C)
    /// Lighter red for text, so it passes contrast on dark backgrounds.
    static let redText = Color(hex: 0xFF6B5C)
    static let yellow = Color(hex: 0xF29C12)
    static let text2 = Color(hex: 0x8F949F)
    static let textSoft = Color(hex: 0xC9CDD6)
    /// Dark text used on blue and green fills.
    static let ink = Color(hex: 0x0B1017)
    static let outline = Color(hex: 0x4A5563)
    static let callBackground = Color(hex: 0x121820)
    static let videoBackground = Color(hex: 0x1B2430)
    static let scannerBackground = Color(hex: 0x05080B)
    static let alertBackground = Color(hex: 0x2A313D)

    static let primaryGradient = LinearGradient(
        stops: [.init(color: Color(hex: 0xFF0000), location: 0),
                .init(color: Color(hex: 0xE60000), location: 0.5),
                .init(color: Color(hex: 0x690202), location: 1)],
        startPoint: .top, endPoint: .bottom)

    static let linkGradient = LinearGradient(
        colors: [Color(hex: 0xFF5A4A), Color(hex: 0xFF1F1F)],
        startPoint: .top, endPoint: .bottom)

    static let monoFontName = "Iosevka Term Extended"
}

/// Avatar background colors.
extension AvatarTone {
    var color: Color {
        switch self {
        case .violet: return Color(hex: 0x6A4BC4)
        case .ocean: return Color(hex: 0x2F6F9F)
        case .rust: return Color(hex: 0xA8501C)
        case .plum: return Color(hex: 0x8B3A6B)
        case .amber: return Color(hex: 0x9A5B14)
        case .pine: return Color(hex: 0x1F7A5C)
        case .slate: return Color(hex: 0x5A6372)
        }
    }

    /// Color of the sender's name in group conversations.
    var nameColor: Color {
        switch self {
        case .violet: return Color(hex: 0xB9A2FF)
        case .ocean: return Color(hex: 0xF08FC4)
        case .rust: return Color(hex: 0x7FC0F0)
        case .amber: return Color(hex: 0xF2A36B)
        case .plum, .pine, .slate: return Color(hex: 0x6FDBA8)
        }
    }
}

// MARK: - Type

/// Design point sizes that still grow with Dynamic Type.
private struct WDFontModifier: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let mono: Bool

    init(size: CGFloat, weight: Font.Weight, mono: Bool) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.mono = mono
    }

    func body(content: Content) -> some View {
        content.font(mono
            ? Font.custom(WD.monoFontName, fixedSize: size).weight(weight)
            : Font.system(size: size, weight: weight))
    }
}

extension View {
    func wdFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(WDFontModifier(size: size, weight: weight, mono: false))
    }

    /// Monospace for handles, the Recovery Key and safety numbers.
    func wdMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(WDFontModifier(size: size, weight: weight, mono: true))
    }
}
