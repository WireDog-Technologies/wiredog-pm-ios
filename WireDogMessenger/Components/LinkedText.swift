import SwiftUI

/// Message text with its web addresses tappable. Only http and https addresses become links, so a message can't put a phone call,
/// an email or another app's address behind a tap.
enum LinkedText {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func attributed(_ text: String, linkColor: Color) -> AttributedString {
        var result = AttributedString(text)
        guard let detector else { return result }
        let whole = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, options: [], range: whole) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let range = Range(match.range, in: text),
                  let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[start..<end].link = url
            result[start..<end].underlineStyle = .single
            result[start..<end].foregroundColor = linkColor
        }
        return result
    }

    /// Whether the text is nothing but one web address, so a card can stand in for it.
    static func isOnlyLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let detector, !trimmed.isEmpty,
              let match = detector.firstMatch(in: trimmed, options: [], range: NSRange(trimmed.startIndex..., in: trimmed)) else { return false }
        return match.range == NSRange(trimmed.startIndex..., in: trimmed)
    }

    static func hasLink(_ text: String) -> Bool {
        guard let detector else { return false }
        return detector.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))?.url != nil
    }
}
