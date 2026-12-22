import SwiftUI

/// The design's 48 pt navigation bar: blue back button, centered title.
struct NavBar<Trailing: View>: View {
    var title: String = ""
    var backTitle: String? = nil
    var onBack: (() -> Void)? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ZStack {
            Text(title)
                .wdFont(17, .semibold)
                .lineLimit(1)
                .padding(.horizontal, 96)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 4) {
                if let onBack {
                    Button(action: onBack) {
                        HStack(spacing: 2) {
                            WDIcon(.chevronLeft, 22, weight: .semibold)
                            if let backTitle { Text(backTitle).wdFont(17) }
                        }
                        .navButtonFrame()
                    }
                    .accessibilityLabel(backTitle ?? "Back")
                }
                Spacer(minLength: 0)
                trailing
            }
            .foregroundStyle(WD.blue)
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
    }
}

extension NavBar where Trailing == EmptyView {
    init(title: String = "", backTitle: String? = nil, onBack: (() -> Void)? = nil) {
        self.init(title: title, backTitle: backTitle, onBack: onBack) { EmptyView() }
    }
}

extension View {
    /// 44 pt minimum touch target for navigation bar buttons.
    func navButtonFrame(minWidth: CGFloat = 44) -> some View {
        self
            .padding(.horizontal, 8)
            .frame(minWidth: minWidth, minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct NavIconButton: View {
    let icon: Icon
    let label: String
    var size: CGFloat = 28
    var color: Color = WD.blue
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            WDIcon(icon, size)
                .foregroundStyle(color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

/// The top of a main tab: the title on the left, and its button (if any) on the same row on the right.
struct TabHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .wdFont(32, .bold)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing.foregroundStyle(WD.blue)
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(minHeight: 52)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }
}

extension TabHeader where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

struct LargeTitle: View {
    let title: String
    var top: CGFloat = 0

    var body: some View {
        Text(title)
            .wdFont(32, .bold)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, top)
            .padding(.bottom, 12)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Tab bar

enum MainTab: String, CaseIterable {
    case chats, calls, settings

    var title: String {
        switch self {
        case .chats: return "Chats"
        case .calls: return "Calls"
        case .settings: return "Settings"
        }
    }

    var icon: Icon {
        switch self {
        case .chats: return .chat
        case .calls: return .phone
        case .settings: return .gear
        }
    }
}

struct BottomTabBar: View {
    @Binding var selection: MainTab
    /// A number on a tab, for what is waiting there. Left out when zero.
    var badges: [MainTab: Int] = [:]
    /// 84 pt on iPhone (including the home indicator), 68 pt in the sidebar.
    var height: CGFloat = 84

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(MainTab.allCases, id: \.self) { tab in
                Button { selection = tab } label: {
                    VStack(spacing: 3) {
                        WDIcon(tab.icon, 28)
                            .overlay(alignment: .topTrailing) {
                                if let count = badges[tab], count > 0 {
                                    Text(count > 99 ? "99+" : "\(count)")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .frame(minWidth: 18, minHeight: 18)
                                        .background(WD.red, in: Capsule())
                                        .overlay { Capsule().strokeBorder(WD.bg, lineWidth: 2) }
                                        .offset(x: 12, y: -6)
                                        .accessibilityHidden(true)
                                }
                            }
                        Text(tab.title).font(.system(size: 12))
                    }
                    .foregroundStyle(selection == tab ? WD.blue : WD.text2)
                    .padding(.top, 2)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
                .accessibilityValue(badges[tab].flatMap { $0 > 0 ? "\($0) unread" : nil } ?? "")
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .frame(height: height, alignment: .top)
        .background(WD.bg)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
    }
}

/// Keeps the swipe-back gesture working while the system navigation bar is hidden.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }

    /// The swipe back runs alongside SwiftUI's own drags (a chat's message rows and list have them), so they cannot hold it up.
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === interactivePopGestureRecognizer
    }
}
