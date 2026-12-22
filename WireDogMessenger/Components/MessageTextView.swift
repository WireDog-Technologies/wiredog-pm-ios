import GameController
import SwiftUI
import UIKit

/// How tall the attach panel must be to match a full keyboard. Measured the first time the system keyboard shows and kept;
/// until then, the sizes the system keyboard is known to have on each kind of screen.
enum KeyboardHeight {
    private static var measured: [String: CGFloat] = [:]

    private static func key(for window: UIWindow) -> String {
        let screen = window.windowScene?.screen ?? UIScreen.main
        return "\(window.traitCollection.userInterfaceIdiom.rawValue)-\(Int(screen.bounds.width))x\(Int(screen.bounds.height))"
    }

    static func remember(_ height: CGFloat, in window: UIWindow) {
        // A height that small is the keyboard hiding or something floating, not a real keyboard.
        guard height > 170 else { return }
        if measured[key(for: window)] == nil { measured[key(for: window)] = height }
    }

    static func current(in window: UIWindow?) -> CGFloat {
        guard let window else { return 335 }
        if let known = measured[key(for: window)] { return known }
        let screen = window.windowScene?.screen ?? UIScreen.main
        if window.traitCollection.userInterfaceIdiom == .pad { return screen.bounds.height > screen.bounds.width ? 337 : 422 }
        if window.traitCollection.verticalSizeClass == .compact { return 208 }
        switch Int(screen.nativeBounds.height) {
        case 1136, 1334, 1792, 1920, 2208: return 260
        case 2688, 2736, 2778, 2796, 2868, 2992: return 345
        default: return 335
        }
    }
}

/// The attach panel, standing where the keyboard would be. It is the text view's own input view, so when the panel and the
/// keyboard are swapped the system moves nothing: one takes the place of the other, with the keyboard's animation.
final class PanelInputView: UIInputView {
    private let host: UIHostingController<AnyView>
    private var heightConstraint: NSLayoutConstraint!

    init(content: AnyView, height: CGFloat) {
        host = UIHostingController(rootView: content)
        super.init(frame: .zero, inputViewStyle: .default)
        heightConstraint = heightAnchor.constraint(equalToConstant: height)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        // The panel reaches the bottom edge, as the keyboard does.
        host.safeAreaRegions = []
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightConstraint,
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(content: AnyView, height: CGFloat) {
        host.rootView = content
        if heightConstraint.constant != height { heightConstraint.constant = height }
    }
}

/// The message box: a real text view that grows to five lines, with a placeholder. Being a text view is what lets the
/// attach panel be its input view.
struct MessageTextView: UIViewRepresentable {
    @Binding var text: String
    /// Whether the box has the cursor (and so the keyboard or the panel is up).
    @Binding var focused: Bool
    /// The attach panel. When set it is shown where the keyboard goes.
    var panel: AnyView?
    var placeholder: String
    /// Tapping the box while the panel is up asks for the keyboard instead.
    var onTapWhilePanelUp: () -> Void
    /// Return on a keyboard with real keys (a Mac, or an iPad or phone with a keyboard attached) sends. Shift+Return starts a
    /// new line. The on-screen keyboard is not affected: there, Return is a new line and the send button sends.
    var onReturn: () -> Void = {}

    final class Box: UITextView {
        let hint = UILabel()
        var onReturn: (() -> Void)?
        var maxHeight: CGFloat = 120

        /// Return is a keyboard shortcut taken before the text gets it, so it works where key presses go through the text
        /// system instead (an iPad app on a Mac). Shift+Return is its own shortcut that writes the new line itself, so the
        /// key is never also handed to the text (which would put a copy of a just-sent message back in the box).
        override var keyCommands: [UIKeyCommand]? {
            guard onReturn != nil else { return super.keyCommands }
            let send = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(returnPressed))
            send.wantsPriorityOverSystemBehavior = true
            let newLine = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(shiftReturnPressed))
            newLine.wantsPriorityOverSystemBehavior = true
            return (super.keyCommands ?? []) + [send, newLine]
        }

        /// Some keyboards report Shift+Return as plain Return to the first shortcut, so the Shift key is also asked directly.
        private var shiftIsDown: Bool {
            guard let keyboard = GCKeyboard.coalesced?.keyboardInput else { return false }
            return keyboard.button(forKeyCode: .leftShift)?.isPressed == true || keyboard.button(forKeyCode: .rightShift)?.isPressed == true
        }

        @objc private func shiftReturnPressed() { insertText("\n") }

        @objc private func returnPressed() {
            if shiftIsDown { insertText("\n"); return }
            // While a word is being composed (Japanese, Chinese and the like) Return accepts it, as everywhere.
            if markedTextRange != nil { unmarkText(); return }
            onReturn?()
        }
        override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Box {
        let view = Box()
        view.delegate = context.coordinator
        context.coordinator.view = view
        view.backgroundColor = .clear
        view.font = Self.font
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .white
        view.tintColor = UIColor(WD.blue)
        view.keyboardAppearance = .dark
        view.textContainer.lineFragmentPadding = 0
        let vertical = max(0, (44 - Self.font.lineHeight) / 2)
        view.textContainerInset = UIEdgeInsets(top: vertical, left: 16, bottom: vertical, right: 16)
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = false
        view.setContentHuggingPriority(.required, for: .vertical)
        view.accessibilityLabel = placeholder
        view.hint.text = placeholder
        view.hint.font = Self.font
        view.hint.textColor = UIColor(WD.text2)
        view.hint.translatesAutoresizingMaskIntoConstraints = false
        view.hint.isAccessibilityElement = false
        view.addSubview(view.hint)
        NSLayoutConstraint.activate([
            view.hint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            view.hint.centerYAnchor.constraint(equalTo: view.topAnchor, constant: 22),
        ])
        return view
    }

    private static var font: UIFont { UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17)) }

    func updateUIView(_ view: Box, context: Context) {
        context.coordinator.parent = self
        view.onReturn = onReturn
        if view.text != text {
            view.text = text
            view.invalidateIntrinsicContentSize()
        }
        view.hint.isHidden = !text.isEmpty
        view.maxHeight = ceil(Self.font.lineHeight * 5) + view.textContainerInset.top + view.textContainerInset.bottom

        // The panel stands in for the keyboard.
        if let panel {
            let height = KeyboardHeight.current(in: view.window)
            if let existing = view.inputView as? PanelInputView {
                existing.update(content: panel, height: height)
            } else {
                view.inputView = PanelInputView(content: panel, height: height)
                view.reloadInputViews()
            }
            view.inputAssistantItem.leadingBarButtonGroups = []
            view.inputAssistantItem.trailingBarButtonGroups = []
            // While the panel is up the box already has the cursor, so a tap on it is how the keyboard is asked for.
            if context.coordinator.panelTap == nil {
                let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
                tap.cancelsTouchesInView = false
                view.addGestureRecognizer(tap)
                context.coordinator.panelTap = tap
            }
        } else {
            if let tap = context.coordinator.panelTap {
                view.removeGestureRecognizer(tap)
                context.coordinator.panelTap = nil
            }
            if view.inputView != nil {
                view.inputView = nil
                view.reloadInputViews()
            }
        }

        // Focus follows the binding, but only when the binding itself changed. The text view also takes the cursor on its
        // own (a tap), and a stale pass here must never take it back.
        if focused != context.coordinator.lastFocus {
            context.coordinator.lastFocus = focused
            let wantsFocus = focused
            DispatchQueue.main.async {
                if wantsFocus, !view.isFirstResponder { view.becomeFirstResponder() }
                else if !wantsFocus, view.isFirstResponder { view.resignFirstResponder() }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: Box, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let fitted = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(44, fitted), view.maxHeight)
        let scrolls = fitted > view.maxHeight
        if view.isScrollEnabled != scrolls { DispatchQueue.main.async { view.isScrollEnabled = scrolls } }
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MessageTextView
        weak var view: UITextView?
        /// The last value of the binding that was acted on, or that the text view itself reported.
        var lastFocus = false
        var panelTap: UITapGestureRecognizer?
        init(_ parent: MessageTextView) {
            self.parent = parent
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardShown(_:)),
                                                   name: UIResponder.keyboardDidShowNotification, object: nil)
        }

        deinit { NotificationCenter.default.removeObserver(self) }

        /// The system keyboard's real height is what the panel is made to match.
        @objc private func keyboardShown(_ note: Notification) {
            guard let view, view.isFirstResponder, view.inputView == nil, let window = view.window,
                  let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            KeyboardHeight.remember(max(0, (window.windowScene?.screen ?? UIScreen.main).bounds.height - end.minY), in: window)
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            (textView as? Box)?.hint.isHidden = !textView.text.isEmpty
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            lastFocus = true
            DispatchQueue.main.async { self.parent.focused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            lastFocus = false
            DispatchQueue.main.async { self.parent.focused = false }
        }

        @objc func tapped() {
            if parent.panel != nil { parent.onTapWhilePanelUp() }
        }
    }
}
