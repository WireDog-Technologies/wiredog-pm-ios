import SwiftUI

/// Rounded bubble with a tighter corner on the sender's side.
func bubbleShape(outgoing: Bool) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(topLeadingRadius: 18,
                           bottomLeadingRadius: outgoing ? 18 : 6,
                           bottomTrailingRadius: outgoing ? 6 : 18,
                           topTrailingRadius: 18)
}

/// Sent (one check), delivered (two), read (two filled).
struct StatusChecks: View {
    let status: MessageStatus
    /// Drawn on a coloured bubble (light marks) rather than on the plain background.
    var onBubble = false

    var body: some View {
        if status == .failed {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(WD.redText)
                .accessibilityLabel(status.label)
        } else if status == .sending {
            Image(systemName: "clock")
                .font(.system(size: 13))
                .foregroundStyle(onBubble ? .white.opacity(0.75) : WD.text2)
                .frame(width: 15, height: 15)
                .accessibilityLabel(status.label)
        } else if onBubble {
            OnBubbleMark(double: status == .delivered || status == .read, filled: status == .read)
                .accessibilityElement()
                .accessibilityLabel(status.label)
        } else {
            checks
        }
    }

    private var checks: some View {
        HStack(spacing: -7) {
            check
            if status == .delivered || status == .read { check }
        }
        .accessibilityElement()
        .accessibilityLabel(status.label)
    }

    private var check: some View {
        let read = status == .read
        return AnyView(Circle()
            .fill(read ? WD.blue : WD.bg)
            .overlay { Circle().strokeBorder(read ? WD.bg : WD.text2, lineWidth: 1.5) }
            .overlay {
                Image(systemName: "checkmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(read ? WD.ink : WD.text2)
            }
            .frame(width: 15, height: 15))
    }
}

/// Delivery marks on a coloured bubble, three clearly different states: sent is one hollow circle, delivered is two hollow
/// circles, read is two filled ones. In the hollow pair the first circle's line is hidden where the second covers it, so the
/// two read as a pair and not as crossing rings.
private struct OnBubbleMark: View {
    let double: Bool
    let filled: Bool

    private let size: CGFloat = 15
    private let step: CGFloat = 8

    var body: some View {
        let width = double ? size + step : size
        ZStack(alignment: .topLeading) {
            if filled {
                Circle().fill(Color.white).frame(width: size, height: size)
                Circle().fill(Color.white).frame(width: size, height: size).offset(x: step)
            } else {
                Canvas { context, _ in
                    let inset: CGFloat = 0.75
                    let first = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
                    let second = first.offsetBy(dx: step, dy: 0)
                    let line = GraphicsContext.Shading.color(.white.opacity(0.9))
                    if double {
                        var behind = context
                        behind.clip(to: Path(ellipseIn: second), options: .inverse)
                        behind.stroke(Path(ellipseIn: first), with: line, lineWidth: 1.5)
                        context.stroke(Path(ellipseIn: second), with: line, lineWidth: 1.5)
                    } else {
                        context.stroke(Path(ellipseIn: first), with: line, lineWidth: 1.5)
                    }
                }
            }
            mark.position(x: size / 2, y: size / 2)
            if double { mark.position(x: size / 2 + step, y: size / 2) }
        }
        .frame(width: width, height: size)
    }

    private var mark: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(filled ? WD.blue : Color.white.opacity(0.9))
    }
}

/// Who is typing in a group: one circle for each of up to three people, and past three a single circle with how many.
/// Shown beside the one typing bubble, so there is only ever one bubble however many people are typing.
struct TypingPeople: View {
    let typers: [Chat.Typer]

    private let size = Avatar.Size.xs.rawValue

    var body: some View {
        Group {
            if typers.count > 3 {
                Circle()
                    .fill(WD.secondary)
                    .frame(width: size, height: size)
                    .overlay { Text("\(typers.count)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
            } else {
                HStack(spacing: -8) {
                    ForEach(Array(typers.enumerated()), id: \.offset) { _, typer in
                        Avatar(name: typer.name, tone: typer.tone, size: .xs)
                            .overlay { Circle().strokeBorder(WD.bg, lineWidth: 2) }
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(AppModel.typingLine(typers.map(\.name)))
    }
}

struct TypingBubble: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = reduceMotion ? 0 : max(0, sin((time - Double(index) * 0.2) * .pi / 0.6))
                    Circle()
                        .fill(WD.text2)
                        .frame(width: 8, height: 8)
                        .opacity(0.35 + 0.65 * wave)
                        .offset(y: -3 * wave)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(WD.card, in: bubbleShape(outgoing: false))
        .accessibilityElement()
        .accessibilityLabel("Typing")
    }
}

extension Message {
    /// The time under a message, in the phone's own clock format (12 or 24 hour). Worked out when it is shown, so changing
    /// the clock setting changes older messages too. Falls back to the saved text for a message with no exact time.
    var clockText: String { sentAt?.formatted(date: .omitted, time: .shortened) ?? time }

    /// Whether this is a real message that can carry a time (a notice or a deleted message doesn't).
    var hasFooter: Bool {
        if case .notice = body { return false }
        return body != .safetyNumberChanged && body != .deleted
    }
}

/// A voice note's wave: its bars, with the part played so far lit. Uses the note's own wave when it has one, and a plain
/// pattern for older notes that have none.
struct VoiceWaveform: View {
    let wave: Data?
    var progress: Double = 0
    var lit: Color = .white
    var dim: Color = .white.opacity(0.4)
    /// A set width, or nil to fill the room there is.
    var width: CGFloat? = 110

    private static let pattern: [Double] = [0.2, 0.5, 0.35, 0.85, 0.4, 1, 0.55, 0.7, 0.3, 0.45, 0.25]

    var body: some View {
        Group {
            if let width {
                bars(count: max(8, Int(width / 5)))
            } else {
                GeometryReader { proxy in bars(count: max(8, Int(proxy.size.width / 5))).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 24)
            }
        }
        .accessibilityHidden(true)
    }

    private func bars(count: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(Double(index) / Double(count) < progress ? lit : dim)
                    .frame(width: 3, height: max(4, 24 * level(index, of: count)))
            }
        }
        .frame(height: 24)
    }

    private func level(_ index: Int, of count: Int) -> CGFloat {
        if let wave, !wave.isEmpty { return CGFloat(wave[min(wave.count - 1, index * wave.count / count)]) / 255 }
        return CGFloat(Self.pattern[index % Self.pattern.count])
    }
}

/// Which messages get a time under them. The usual rule: a run of messages from one person in the same minute shows the time
/// once, under the last of them. A new minute, a new sender, a new day, or a change in how far our message got shows it again,
/// and a message that is edited or disappearing always has its line.
enum MessageFooter {
    static func shown(in messages: [Message], dividers: [Message.ID: String]) -> Set<Message.ID> {
        var shown = Set<Message.ID>()
        for (index, message) in messages.enumerated() where message.hasFooter {
            if index + 1 < messages.count {
                let next = messages[index + 1]
                let sameRun = next.hasFooter && dividers[next.id] == nil && next.outgoing == message.outgoing
                    && next.senderID == message.senderID && next.clockText == message.clockText
                let plain = message.expiresIn == nil && !message.edited
                let sameState = !message.outgoing || (message.status == next.status && message.status != .sending && message.status != .failed)
                if sameRun && plain && sameState { continue }
            }
            shown.insert(message.id)
        }
        return shown
    }
}

/// Voice note waveform bars.
struct Waveform: View {
    var width: CGFloat = 110

    let heights: [CGFloat] = [0.2, 0.5, 0.35, 0.85, 0.4, 1, 0.55, 0.7, 0.3, 0.45, 0.25]

    var body: some View {
        let count = Int(width / 6)
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                Rectangle()
                    .frame(width: 3, height: max(4, 24 * heights[index % heights.count]))
            }
        }
        .frame(width: width, height: 24)
        .foregroundStyle(WD.textSoft)
        .accessibilityHidden(true)
    }
}

/// Everything about one message: sender, bubble, reaction and status line.
struct MessageView: View {
    let message: Message
    /// Width available to the message column.
    let width: CGFloat
    var maxFraction: CGFloat = 0.78
    var showStatus = false
    /// The delivery marks beside the time (not wanted in a chat with no one else in it).
    var showChecks = true
    var highlighted = false
    var contactName = ""
    var chatID: Chat.ID? = nil
    var onVerify: () -> Void = {}
    /// A tap on the quoted message above a reply.
    var onQuoteTap: (Message.Quote) -> Void = { _ in }

    var maxWidth: CGFloat { max(0, width * maxFraction) }

    var body: some View {
        VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
            if message.body == .safetyNumberChanged {
                safetyLine
            } else if case .notice(let text) = message.body {
                Text(text)
                    .wdFont(13)
                    .foregroundStyle(WD.text2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            } else if let sender = message.sender {
                HStack(alignment: .bottom, spacing: 8) {
                    Avatar(name: sender.name, tone: sender.tone, size: .xs, photoOf: message.senderID)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sender.name)
                            .wdFont(13, .semibold)
                            .foregroundStyle(sender.tone.nameColor)
                            .padding(.leading, 6)
                        bubble
                    }
                    .frame(maxWidth: maxWidth, alignment: .leading)
                }
            } else {
                bubble.frame(maxWidth: maxWidth, alignment: message.outgoing ? .trailing : .leading)
            }

            if (showStatus && !inlineFooter) || (!showStatus && (message.expiresIn != nil || message.edited)) {
                HStack(spacing: 6) {
                    // Just the small timer: how long it lasts is in the message's info, not on every message.
                    if message.expiresIn != nil { WDIcon(.timer, 12, label: "Disappearing message") }
                    if message.edited { Text("Edited") }
                    if showStatus {
                        // The time in the phone's own clock format; the check marks are ours only.
                        Text(message.clockText)
                        if message.outgoing && showChecks { StatusChecks(status: message.status) }
                    }
                }
                .wdFont(12)
                .foregroundStyle(WD.text2)
                // Under the bubble, not the little photo beside it, in a group.
                .padding(.leading, message.sender != nil ? 4 + Avatar.Size.xs.rawValue + 8 : 4)
                .padding(.trailing, 4)
                .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    private var alignment: Alignment {
        if message.body == .safetyNumberChanged { return .center }
        if case .notice = message.body { return .center }
        return message.outgoing ? .trailing : .leading
    }

    var fill: AnyShapeStyle { message.outgoing ? ChatAppearance.shared.outgoingStyle : ChatAppearance.shared.incomingStyle }

    /// The bubble, with its reaction hanging off the bottom corner: the left one on our messages, the right one on theirs, only
    /// just touching the bubble, so it never lands on the time.
    private var bubble: some View {
        let reaction = message.reactionLabel
        return bubbleBody
            .overlay(alignment: message.outgoing ? .bottomLeading : .bottomTrailing) {
                if let reaction {
                    Text(reaction)
                        .wdFont(14)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(WD.secondary, in: Capsule())
                        .overlay { Capsule().strokeBorder(WD.bg, lineWidth: 1.5) }
                        .padding(.horizontal, 10)
                        // Tucked into the bubble's bottom corner: about a third of it inside, the rest hanging below.
                        .offset(y: 13)
                }
            }
            .padding(.bottom, reaction == nil ? 0 : 15)
    }

    @ViewBuilder private var bubbleBody: some View {
        switch message.body {
        case .text(let text) where mediaOnly(text):
            // A picture or video on its own: no bubble, just the picture.
            mediaStack(cornerRadius: 18)
                .overlay { highlight }
        case .text(let text) where mediaWithCaption(text):
            // A picture with words: one bubble, the picture edge to edge on top, the words under it.
            VStack(alignment: .leading, spacing: 0) {
                mediaStack(cornerRadius: 0)
                captionText(text)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .frame(width: 230, alignment: .leading)
                    .overlay(alignment: .bottomTrailing) { inlineFooterView.padding(.trailing, 13).padding(.bottom, 9) }
            }
            .background(fill, in: bubbleShape(outgoing: message.outgoing))
            .clipShape(bubbleShape(outgoing: message.outgoing))
            .overlay { highlight }
        case .text(let text) where message.linkPreview != nil && message.quote == nil && message.attachments.isEmpty
                                   && LinkedText.isOnlyLink(text):
            // Only a link was sent: the card stands in for it.
            LinkPreviewCard(preview: message.linkPreview!, light: message.outgoing, large: true)
                .background(fill, in: bubbleShape(outgoing: message.outgoing))
                .clipShape(bubbleShape(outgoing: message.outgoing))
                .overlay { highlight }
        case .text(let text):
            VStack(alignment: .leading, spacing: 6) {
                if let quote = message.quote { quoteView(quote) }
                if let chatID {
                    ForEach(message.attachments) { AttachmentTile(attachment: $0, outgoing: message.outgoing, messageID: message.id, chatID: chatID) }
                }
                if !text.isEmpty || message.attachments.isEmpty {
                    captionText(text)
                }
                if let preview = message.linkPreview { LinkPreviewCard(preview: preview, light: message.outgoing, large: true) }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            // The time sits at the end of the last line of the words.
            .overlay(alignment: .bottomTrailing) { inlineFooterView.padding(.trailing, 13).padding(.bottom, 9) }
            .background(fill, in: bubbleShape(outgoing: message.outgoing))
            .overlay { highlight }
        case .photo(let progress):
            PhotoPlaceholder(progress: progress)
                .padding(4)
                .background(fill, in: bubbleShape(outgoing: message.outgoing))
        case .voice(let duration):
            HStack(spacing: 10) {
                WDIcon(.play, 16)
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.2), in: Circle())
                Waveform()
                Text(duration).wdFont(14).foregroundStyle(message.outgoing ? .white : WD.text2)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(fill, in: bubbleShape(outgoing: message.outgoing))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Voice note, \(duration)")
        case .deleted:
            Text(message.outgoing ? "You deleted this message" : "This message was deleted")
                .wdFont(15)
                .italic()
                .foregroundStyle(WD.text2)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .overlay { bubbleShape(outgoing: message.outgoing).stroke(WD.border, lineWidth: 1) }
        case .safetyNumberChanged, .notice:
            EmptyView()
        }
    }

    /// The time (and for ours the check marks) goes inside the bubble, at the end of the last line, when the message is words.
    private var inlineFooter: Bool {
        guard showStatus, case .text(let text) = message.body, !text.isEmpty, message.linkPreview == nil else { return false }
        return true
    }

    private static let footerFont = UIFont.systemFont(ofSize: 12)

    /// How much room the time line needs, so the words leave a gap for it at the end of their last line.
    private var footerWidth: CGFloat {
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: Self.footerFont]).width }
        var total = width(message.clockText)
        if message.outgoing && showChecks { total += 4 + 15 }
        if message.edited { total += 4 + width("Edited") }
        if message.expiresIn != nil { total += 4 + 12 }
        return total
    }

    /// The text with its links, and the people it names in bold.
    private func attributedBody(_ text: String) -> AttributedString {
        var result = LinkedText.attributed(text, linkColor: message.outgoing ? .white : WD.blue)
        for mention in message.mentions where mention.start >= 0 && mention.start + mention.length <= text.count {
            let from = result.index(result.startIndex, offsetByCharacters: mention.start)
            let to = result.index(from, offsetByCharacters: mention.length)
            result[from..<to].inlinePresentationIntent = .stronglyEmphasized
            result[from..<to].foregroundColor = message.outgoing ? Color.white : WD.blue
        }
        return result
    }

    /// The words, with blank space after them where the time line will sit.
    private func captionText(_ text: String) -> some View {
        let words = Text(attributedBody(text))
        guard inlineFooter else { return AnyView(words.wdFont(16)) }
        // Blank space for the time line, ending in an invisible letter. Trailing blanks alone are allowed to hang off the end of
        // a line, so a full last line would run under the time; with a letter after them the space must fit or move down.
        let space = ("\u{00A0}" as NSString).size(withAttributes: [.font: Self.footerFont]).width
        let letter = ("I" as NSString).size(withAttributes: [.font: Self.footerFont]).width
        let count = Int(ceil((footerWidth + 10 - letter) / max(space, 2)))
        let gap = Text(" " + String(repeating: "\u{00A0}", count: count) + "I").font(.system(size: 12)).foregroundColor(.clear)
        return AnyView((words + gap).wdFont(16).accessibilityLabel(text))
    }

    @ViewBuilder private var inlineFooterView: some View {
        if inlineFooter {
            HStack(spacing: 4) {
                if message.expiresIn != nil { WDIcon(.timer, 12, label: "Disappearing message") }
                if message.edited { Text("Edited") }
                Text(message.clockText)
                if message.outgoing && showChecks { StatusChecks(status: message.status, onBubble: true) }
            }
            .wdFont(12)
            .foregroundStyle(message.outgoing ? Color.white.opacity(0.75) : WD.text2)
            .fixedSize()
        }
    }

    private var pictures: [Attachment] { message.attachments.filter { $0.pointer.kind == .image || $0.pointer.kind == .video } }

    /// Only pictures and videos, no words, no reply, no link card.
    private func mediaOnly(_ text: String) -> Bool {
        chatID != nil && !pictures.isEmpty && pictures.count == message.attachments.count
            && text.isEmpty && message.quote == nil && message.linkPreview == nil
    }

    /// Only pictures and videos, with words and nothing else around them.
    private func mediaWithCaption(_ text: String) -> Bool {
        chatID != nil && !pictures.isEmpty && pictures.count == message.attachments.count
            && !text.isEmpty && message.quote == nil && message.linkPreview == nil
    }

    @ViewBuilder private func mediaStack(cornerRadius: CGFloat) -> some View {
        if let chatID {
            VStack(alignment: .leading, spacing: cornerRadius == 0 ? 1 : 4) {
                ForEach(pictures) {
                    AttachmentTile(attachment: $0, outgoing: message.outgoing, messageID: message.id, chatID: chatID, cornerRadius: cornerRadius)
                }
            }
        }
    }

    @ViewBuilder private var highlight: some View {
        if highlighted {
            bubbleShape(outgoing: message.outgoing).stroke(.white, lineWidth: 2)
        }
    }

    private func quoteView(_ quote: Message.Quote) -> some View {
        quoteContent(quote)
            .contentShape(Rectangle())
            .onTapGesture { onQuoteTap(quote) }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Goes to the message")
    }

    private func quoteContent(_ quote: Message.Quote) -> some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(message.outgoing ? .white.opacity(0.6) : WD.blue)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 0) {
                Text(quote.author).wdFont(14, .semibold)
                Text(quote.text).wdFont(14).lineLimit(2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(message.outgoing ? .black.opacity(0.22) : WD.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var safetyLine: some View {
        HStack(alignment: .top, spacing: 6) {
            WDIcon(.warning, 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(message.sender?.name ?? contactName)'s safety number didn't match what this device has. Check it with them before sharing anything private.")
                    .wdFont(13)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onVerify) {
                    Text("Verify").wdFont(13, .semibold).underline().frame(minHeight: 28)
                }
            }
        }
        .foregroundStyle(WD.yellow)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(WD.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .padding(.vertical, 6)
    }
}

/// The automatic check on a first contact has not finished. Tapping opens the safety number.
struct KeyCheckLine: View {
    let name: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                WDIcon(.shield, 18).padding(.top, 1)
                Text("Security check didn't finish for this chat. Tap to check it with \(name).")
                    .wdFont(14)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(WD.yellow)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(WD.yellow.opacity(0.12))
        }
        .buttonStyle(.plain)
    }
}

/// Stands in for a photo until attachments exist.
struct PhotoPlaceholder: View {
    let progress: Int

    var body: some View {
        ZStack {
            Color(hex: 0x2C3948)
            WDIcon(.image, 40).foregroundStyle(Color(hex: 0x8FA3B8))
            if progress < 100 {
                WD.bg.opacity(0.55)
                ZStack {
                    Circle().stroke(.white.opacity(0.25), lineWidth: 4)
                    Circle()
                        .trim(from: 0, to: CGFloat(progress) / 100)
                        .stroke(.white, lineWidth: 4)
                        .rotationEffect(.degrees(-90))
                    WDIcon(.close, 18)
                }
                .frame(width: 40, height: 40)
            }
        }
        .frame(width: 230, height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement()
        .accessibilityLabel(progress < 100 ? "Photo, downloading, \(progress) percent" : "Photo")
    }
}


/// The level of the voice being recorded, bar by bar. Fills the room it is given: it grows from the left as the note goes on,
/// and once it is full the oldest bars scroll off the left. Moves with the microphone.
struct LiveWaveform: View {
    /// Between 0 (quiet) and 1 (loud), oldest first.
    let levels: [Float]
    /// A fixed number of bars, or nil for as many as fit.
    var bars: Int? = nil

    var body: some View {
        if let bars {
            row(count: bars)
        } else {
            GeometryReader { proxy in
                row(count: max(8, Int((proxy.size.width + 2) / 5)))
                    .frame(width: proxy.size.width, alignment: .leading)
            }
            .frame(height: 24)
        }
    }

    private func row(count: Int) -> some View {
        let shown = Array(levels.suffix(count))
        let padded = shown + Array(repeating: Float(0), count: max(0, count - shown.count))
        return HStack(spacing: 2) {
            ForEach(Array(padded.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .frame(width: 3, height: max(3, 24 * CGFloat(level)))
            }
        }
        .frame(height: 24)
        .foregroundStyle(WD.textSoft)
        .animation(.linear(duration: 0.06), value: levels.count)
        .accessibilityHidden(true)
    }
}
