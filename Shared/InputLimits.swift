import Foundation

/// How big things may be, and what is let in from other people. Everything a contact or the server sends is
/// untrusted: it goes through here before the app uses it.
enum Limits {
    /// What a person may send in one message: at most 2,048 bytes of text (about 2,000
    /// letters).
    static let messageBytes = 2_048
    /// The most text taken from someone else's message. The server's own limit is 64 KB for the whole sealed message.
    static let incomingBytes = 60_000
    static let displayName = 40
    static let reactionCharacters = 8
    /// Receipts name messages by identifier; a real batch is a handful.
    static let receiptIDs = 500

    static func fits(_ text: String) -> Bool { text.utf8.count <= messageBytes }
    /// How many bytes are left in a draft. Negative when it is too long.
    static func remaining(_ text: String) -> Int { messageBytes - text.utf8.count }
}

enum Clean {
    /// A display name from someone else: plain, one line, a sensible length. Hidden formatting characters are
    /// removed (they can reverse text or add invisible letters to pass one name off as another). Nil if nothing
    /// usable is left or it is too long.
    static func name(_ raw: String?, limit: Int = Limits.displayName) -> String? {
        guard let raw else { return nil }
        // Tabs, line breaks and other separators are spaces; everything else invisible is removed.
        let spaced = raw.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            case .lineSeparator, .paragraphSeparator, .spaceSeparator: return " "
            default: return scalar == "\t" || scalar == "\n" || scalar == "\r" ? " " : scalar
            }
        }
        let visible = String(String.UnicodeScalarView(spaced.filter(keepsInName)))
        let words = visible.split(separator: " ").joined(separator: " ")
        guard (1...limit).contains(words.count) else { return nil }
        return words
    }

    private static func keepsInName(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse, .surrogate:
            return false
        case .format:
            // Joiners are part of emoji and some scripts; everything else (direction marks and overrides,
            // zero-width spaces, word joiners, tag characters) goes.
            return scalar.value == 0x200C || scalar.value == 0x200D
        default:
            return true
        }
    }

    /// A group's name: like a display name but longer.
    static func title(_ raw: String?) -> String? {
        guard let cleaned = name(raw, limit: GroupState.maxTitle) else { return nil }
        return cleaned
    }

    /// A group from outside, made safe or refused. Names and the title are cleaned, the size and the identifiers
    /// are checked, and a member with no usable name gets a plain stand-in.
    static func groupState(_ raw: GroupState?) -> GroupState? {
        guard let raw, UUID(uuidString: raw.id) != nil, (0...10_000_000).contains(raw.version),
              let title = title(raw.title), (1...GroupState.maxMembers).contains(raw.members.count) else { return nil }
        var state = raw
        state.title = title
        var seen = Set<String>()
        var members: [GroupPerson] = []
        for person in raw.members {
            guard UUID(uuidString: person.accountID) != nil, seen.insert(person.accountID).inserted else { return nil }
            var clean = person
            clean.name = name(person.name) ?? "Someone"
            if let key = person.deliveryKey, key.count != 16 { clean.deliveryKey = nil }
            members.append(clean)
        }
        state.members = members
        // A real time between a second and a year, or off.
        state.timer = raw.timer.flatMap { seconds($0) }.flatMap { $0 >= 1 ? min($0.rounded(), 365 * 86_400) : nil }
        return state
    }

    /// The text of a message from someone else. Newlines and tabs stay; other control characters and the
    /// characters that force text direction are removed; and it is cut to a sane size.
    static func body(_ raw: String?) -> String {
        guard let raw else { return "" }
        var scalars = String.UnicodeScalarView()
        var bytes = 0
        for scalar in raw.unicodeScalars {
            var kept = scalar
            if scalar == "\u{2028}" || scalar == "\u{2029}" { kept = "\n" }
            if kept != "\n" && kept != "\t" {
                if scalar.properties.generalCategory == .control { continue }
                if (0x202A...0x202E).contains(scalar.value) { continue }
                if scalar.properties.generalCategory == .unassigned || scalar.properties.generalCategory == .surrogate { continue }
            }
            bytes += String(kept).utf8.count
            if bytes > Limits.incomingBytes { break }
            scalars.append(kept)
        }
        return String(scalars)
    }

    /// A reaction: a few emoji, nothing else.
    static func reaction(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= Limits.reactionCharacters else { return nil }
        // A keycap (1 with U+20E3) is an emoji too, though its first character is a plain digit.
        let looksLikeEmoji = raw.unicodeScalars.contains {
            $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0xFF) || $0.value == 0x20E3
        }
        let onlyEmojiParts = raw.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isEmoji || scalar.properties.isEmojiModifier || scalar.value == 0x200D
                || scalar.value == 0xFE0F || scalar.value == 0x20E3 || (0xE0020...0xE007F).contains(scalar.value)
        }
        return looksLikeEmoji && onlyEmojiParts ? raw : nil
    }

    /// Identifiers are UUIDs. Anything else is dropped, and a notice can't name more than a sane number.
    static func ids(_ raw: [String]?) -> [String]? {
        guard let raw else { return nil }
        return Array(raw.prefix(Limits.receiptIDs).filter { UUID(uuidString: $0) != nil })
    }

    /// A disappearing time: a real number of seconds or nothing.
    static func seconds(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite else { return nil }
        return raw
    }

    /// Mentions that make sense: a few, each naming an account, each inside the text, none overlapping.
    static func mentions(_ raw: [Mention]?, in text: String?) -> [Mention]? {
        guard let raw, let text, !raw.isEmpty else { return nil }
        let count = text.count
        var kept: [Mention] = []
        for mention in raw.prefix(20).sorted(by: { $0.start < $1.start }) {
            guard mention.id.count >= 8, mention.id.count <= 64, mention.start >= 0, mention.length > 0,
                  mention.length <= 64, mention.start + mention.length <= count,
                  mention.start >= (kept.last.map { $0.start + $0.length } ?? 0) else { continue }
            kept.append(mention)
        }
        return kept.isEmpty ? nil : kept
    }

    /// The same message with every field made safe to use.
    static func payload(_ payload: Payload) -> Payload {
        var clean = payload
        clean.recoveryKey = payload.recoveryKey?.count == 32 ? payload.recoveryKey : nil
        clean.name = name(payload.name)
        clean.text = payload.kind == .react ? reaction(payload.text) : body(payload.text)
        clean.id = payload.id.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
        clean.ids = ids(payload.ids)
        clean.quoteID = payload.quoteID.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
        clean.quoteText = payload.quoteText.map(body)
        clean.expires = seconds(payload.expires)
        clean.mentions = mentions(payload.mentions, in: clean.text)
        clean.state = groupState(payload.state)
        clean.attachments = attachments(payload.attachments)
        clean.avatar = avatar(payload.avatar)
        clean.linkPreview = linkPreview(payload.linkPreview, in: clean.text)
        clean.ageProof = ageProof(payload.ageProof)
        clean.transparency = transparency(payload.transparency)
        clean.call = callSignal(payload.call, kind: payload.kind)
        if let group = payload.group {
            clean.group = UUID(uuidString: group.id) != nil && (0...10_000_000).contains(group.version)
                ? GroupRef(id: group.id, version: group.version, hash: group.hash.flatMap { $0.count <= 16 && $0.allSatisfy(\.isHexDigit) ? $0 : nil })
                : nil
        }
        clean.peer = payload.peer.flatMap { peer in
            guard let cleaned = Clean.name(peer.name), !cleaned.isEmpty, peer.handle.count <= 60,
                  !peer.handle.contains(where: \.isNewline) else { return nil }
            return SyncPeer(name: cleaned, handle: peer.handle)
        }
        clean.preferences = payload.preferences.map { changes in
            changes.prefix(60).filter { $0.key.count <= 90 && $0.value.count <= 200 && !$0.key.contains(where: \.isNewline) && $0.at.isFinite && $0.at > 0 }
        }
        clean.synced = payload.synced == true ? true : nil
        clean.syncedTo = payload.syncedTo.flatMap { UUID(uuidString: $0) != nil ? $0.lowercased() : nil }
        clean.at = seconds(payload.at)
        if let key = payload.deliveryKey, key.count != 16 { clean.deliveryKey = nil }
        return clean
    }
}
