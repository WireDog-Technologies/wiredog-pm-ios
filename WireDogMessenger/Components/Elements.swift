import SwiftUI

// MARK: - Avatar

struct Avatar: View {
    enum Size: CGFloat {
        case xs = 30, small = 36, regular = 48, medium = 64, large = 96, xl = 140

        var fontSize: CGFloat {
            switch self {
            case .xs: return 12
            case .small: return 14
            case .regular: return 18
            case .medium: return 24
            case .large: return 36
            case .xl: return 52
            }
        }
    }

    var name: String = ""
    var tone: AvatarTone
    var size: Size = .regular
    /// Shown instead of the initial, for groups and photo pickers.
    var icon: Icon? = nil
    var iconSize: CGFloat = 24
    /// Whose photo to show, if they have one: an account ID, or `AppModel.ownPhotoKey` for our own.
    var photoOf: String? = nil
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: size.rawValue, height: size.rawValue)
            .overlay {
                if let image = model?.avatarImage(for: photoOf) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.rawValue, height: size.rawValue)
                        .clipShape(Circle())
                } else if let icon {
                    WDIcon(icon, iconSize)
                } else {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size.fontSize, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .accessibilityHidden(true)
    }
}

// MARK: - Badges

struct AgeBadge: View {
    let age: AccountAge
    var text: String? = nil
    var showsIcon = true
    var small = false

    var body: some View {
        HStack(spacing: 6) {
            if showsIcon { WDIcon(age.needsCare ? .warning : .shield, 16) }
            Text(text ?? age.longLabel).wdFont(small ? 12 : 13, .semibold)
        }
        .foregroundStyle(color)
        .padding(.horizontal, small ? 8 : 10)
        .padding(.vertical, small ? 2 : 4)
        .background(color.opacity(0.15), in: Capsule())
    }

    var color: Color { age.needsCare ? WD.yellow : WD.green }
}

struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .wdFont(13, .bold)
            .foregroundStyle(WD.ink)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 22)
            .background(WD.blue, in: Capsule())
            .accessibilityLabel("\(count) unread")
    }
}

struct Pill<Content: View>: View {
    var background: Color = WD.secondary
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .wdFont(13)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }
}

// MARK: - Banner

enum BannerKind {
    case info, warning, error, success

    var tint: Color {
        switch self {
        case .info: return WD.blue
        case .warning: return WD.yellow
        case .error: return WD.red
        case .success: return WD.green
        }
    }

    var iconColor: Color { self == .error ? WD.redText : tint }

    var icon: Icon {
        switch self {
        case .info: return .info
        case .warning, .error: return .warning
        case .success: return .checkCircle
        }
    }
}

extension View {
    func bannerBackground(_ kind: BannerKind) -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(kind.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(kind.tint.opacity(0.45), lineWidth: 1) }
    }
}

struct Banner: View {
    let kind: BannerKind
    let text: String
    var margin: CGFloat = 16

    var body: some View {
        HStack(spacing: 10) {
            WDIcon(kind.icon, 20).foregroundStyle(kind.iconColor)
            Text(text).wdFont(14).fixedSize(horizontal: false, vertical: true)
        }
        .bannerBackground(kind)
        .padding(.horizontal, margin)
    }
}

// MARK: - Progress and heroes

struct ProgressBar: View {
    /// 0 to 100.
    let percent: Int

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(WD.secondary)
                Capsule().fill(WD.blue)
                    .frame(width: proxy.size.width * CGFloat(min(max(percent, 0), 100)) / 100)
            }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityValue("\(percent) percent")
    }
}

/// Large circle with an icon, used on explanation and empty screens.
struct HeroCircle: View {
    let icon: Icon
    var color: Color = WD.blue
    var background: Color = WD.blue.opacity(0.16)
    var diameter: CGFloat = 96
    var iconSize: CGFloat = 40

    var body: some View {
        WDIcon(icon, iconSize)
            .foregroundStyle(color)
            .frame(width: diameter, height: diameter)
            .background(background, in: Circle())
    }
}

/// Centered icon, title and explanation for empty and error states.
struct EmptyStateView<Actions: View>: View {
    let icon: Icon
    var iconColor: Color = WD.text2
    var iconBackground: Color = WD.card
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            HeroCircle(icon: icon, color: iconColor, background: iconBackground, diameter: 88)
            Text(title).wdFont(24, .bold)
            Text(message)
                .wdFont(16)
                .lineSpacing(4)
                .foregroundStyle(WD.textSoft)
                .frame(maxWidth: 270)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(icon: Icon, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Loading placeholder

struct SpinningIcon: View {
    let icon: Icon
    var size: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turned = false

    init(icon: Icon, size: CGFloat = 22) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        WDIcon(icon, size)
            .rotationEffect(.degrees(turned ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turned = true }
            }
    }
}

struct Skeleton: View {
    var width: CGFloat
    var height: CGFloat
    var radius: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var dim = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(dim ? WD.card : Color(hex: 0x2A323F))
            .frame(width: width, height: height)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}
