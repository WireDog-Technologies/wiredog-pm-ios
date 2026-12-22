import Foundation

/// A handle is a name plus 4 random consonants and 4 random digits,
/// for example `purplecow.kmtp4827`. No vowels, so the code can't spell words.
enum Handle {
    static let consonants = Array("bcdfghjkmnpqrstvwxz")
    static let digits = Array("0123456789")
    private static let pattern = "^[a-z0-9_]{3,20}\\.[bcdfghjkmnpqrstvwxz]{4}[0-9]{4}$"

    static func slug(from displayName: String) -> String {
        let allowed = displayName.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return allowed.count < 3 ? "name" : String(allowed.prefix(20))
    }

    static func normalize(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isValid(_ input: String) -> Bool {
        normalize(input).range(of: pattern, options: .regularExpression) != nil
    }

    /// Where someone typing a handle has got to. Used so a half-typed handle is not called wrong: it is "wrong" only once no
    /// more typing could make it right.
    enum Progress: Equatable {
        case empty
        /// Not a handle yet, but it could still become one.
        case typing
        case valid
        case wrong(Problem)
    }

    enum Problem: Equatable { case character, vowel, tooLong, shortName, format }

    static func progress(_ input: String) -> Progress {
        let text = normalize(input)
        if text.isEmpty { return .empty }
        if isValid(text) { return .valid }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 2 { return .wrong(.format) }
        let name = parts[0]
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        if name.contains(where: { !allowed.contains($0) }) { return .wrong(.character) }
        if name.count > 20 { return .wrong(.tooLong) }
        // No dot yet: the name is still being typed.
        guard parts.count == 2 else { return .typing }
        if name.count < 3 { return .wrong(.shortName) }
        let code = Array(parts[1])
        if code.count > 8 { return .wrong(.tooLong) }
        for (index, letter) in code.enumerated() {
            if index < 4 {
                if !consonants.contains(letter) { return .wrong("aeiou".contains(letter) ? .vowel : .format) }
            } else if !digits.contains(letter) {
                return .wrong(.format)
            }
        }
        return .typing
    }

    /// The name part of a handle, until profiles carry real display names.
    static func displayName(from handle: String) -> String {
        String(handle.split(separator: ".").first ?? "").capitalized
    }

    /// The same handle always gets the same colour.
    static func tone(for handle: String) -> AvatarTone {
        let sum = handle.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return AvatarTone.allCases[sum % AvatarTone.allCases.count]
    }

    /// The handle in a scanned code: either the handle itself or one of our invite links.
    static func fromScanned(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = trimmed
        if let url = URL(string: trimmed), url.scheme == "https",
           url.host == "wiredogvpn.com" || url.host == "www.wiredogvpn.com",
           let fragment = url.fragment {
            candidate = fragment
        }
        return isValid(candidate) ? normalize(candidate) : nil
    }

    /// Letters a code must not contain in a row: it has no vowels, but it can still make a rude abbreviation.
    static let rudeFragments = ["wtf", "ffs", "fck", "fkn", "sht", "cnt", "dck", "dkk", "bch", "fgt", "ngr", "kkk", "tts", "pss", "btch"]

    /// `SystemRandomNumberGenerator` is cryptographically secure on Apple platforms.
    static func generate(displayName: String) -> String {
        var generator = SystemRandomNumberGenerator()
        var letters: String
        repeat {
            letters = String((0..<4).map { _ in consonants.randomElement(using: &generator)! })
        } while rudeFragments.contains { letters.contains($0) }
        let numbers = (0..<4).map { _ in digits.randomElement(using: &generator)! }
        return slug(from: displayName) + "." + letters + String(numbers)
    }

    /// What "Share my handle" sends. The handle is written plainly so it can be pasted into the app,
    /// and the link opens the invite page.
    static func shareMessage(for handle: String) -> String {
        "Look me up on WireDog Private Messenger. My handle is \(handle)\n\(inviteLink(for: handle).absoluteString)"
    }

    /// The handle sits after "#", which browsers never send to a server.
    static func inviteLink(for handle: String) -> URL {
        URL(string: "https://www.wiredogvpn.com/wpm/invite#\(handle)")!
    }
}

/// Suggested adjective-plus-noun display names.
/// Placeholder lists: the full lists need the automated pair check before release.
enum NameGenerator {
    static let adjectives = [
        "Purple", "Quiet", "Brave", "Maple", "Silver", "Cool", "Tiny", "Calm", "Quick", "Sunny",
        "Amber", "Misty", "Golden", "Bright", "Gentle", "Crimson", "Snowy", "Breezy", "Lucky", "Green",
        "Azure", "Bold", "Cosmic", "Dusty", "Eager", "Fuzzy", "Glad", "Happy", "Icy", "Jolly",
        "Keen", "Lively", "Mellow", "Noble", "Olive", "Plucky", "Rosy", "Swift", "Teal", "Velvet",
        "Wild", "Witty", "Zesty", "Coral", "Ivory", "Mossy", "Rustic", "Stormy", "Sleepy", "Cheery",
        "Dapper", "Fancy", "Hazel", "Indigo", "Jade", "Lunar", "Nimble", "Opal", "Proud", "Sandy",
    ]
    static let nouns = [
        "Cow", "River", "Eagle", "Fox", "Falcon", "Meadow", "Lantern", "Otter", "Cedar", "Comet",
        "Harbor", "Willow", "Badger", "Canyon", "Pebble", "Heron", "Acorn", "Summit", "Robin", "Kite",
        "Aspen", "Beacon", "Bison", "Brook", "Clover", "Coyote", "Dune", "Ember", "Fern", "Finch",
        "Glacier", "Grove", "Hawk", "Island", "Juniper", "Koala", "Lark", "Lynx", "Marsh", "Moose",
        "Orchid", "Owl", "Panda", "Pine", "Quail", "Raven", "Reef", "Sparrow", "Thistle", "Tulip",
        "Valley", "Wolf", "Wren", "Yak", "Zephyr", "Cricket", "Dolphin", "Gecko", "Lotus", "Mango",
    ]

    static func suggest(excluding current: String = "") -> String {
        var name = current
        while name == current {
            name = (adjectives.randomElement() ?? "Purple") + (nouns.randomElement() ?? "Cow")
        }
        return name
    }
}
