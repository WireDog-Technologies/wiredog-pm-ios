import Foundation

/// Checks what has been typed or pasted into the Recovery Key field.
struct RecoveryKeyEntry {
    enum State: Equatable { case empty, typing, mistake, complete }

    static let wordCount = 24

    let words: [String]
    /// The word still being typed (no space after it yet).
    let partial: String?
    private let wordList: [String]

    init(text: String, wordList: [String]) {
        var parts = text.lowercased()
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
        var partial: String? = nil
        if let last = parts.last, text.last?.isLetter == true, !wordList.contains(last) {
            // Still typing if the fragment can grow into a known word.
            if wordList.contains(where: { $0.hasPrefix(last) }) {
                partial = last
                parts.removeLast()
            }
        }
        self.words = Array(parts.prefix(Self.wordCount))
        self.partial = words.count < Self.wordCount ? partial : nil
        self.wordList = wordList
    }

    /// Whether the word just typed is finished, so the entry can move on to the next one by itself: it is a known word and
    /// no longer word starts with it. "act" waits for a space, because "action" is a word too.
    static func wordIsFinished(_ text: String, wordList: [String]) -> Bool {
        guard text.last?.isLetter == true,
              let last = text.lowercased().split(whereSeparator: { !$0.isLetter }).last.map(String.init) else { return false }
        return wordList.contains(last) && !wordList.contains { $0 != last && $0.hasPrefix(last) }
    }

    /// Index of the first word that isn't in the list.
    var mistakeIndex: Int? { words.firstIndex { !wordList.contains($0) } }

    var state: State {
        if words.isEmpty && partial == nil { return .empty }
        if mistakeIndex != nil { return .mistake }
        return words.count == Self.wordCount && partial == nil ? .complete : .typing
    }

    var counter: String {
        let base = "\(words.count) of \(Self.wordCount) words"
        let mistakes = words.filter { !wordList.contains($0) }.count
        return mistakes > 0 ? "\(base), \(mistakes) to check" : base
    }

    var suggestions: [String] {
        guard let partial else { return [] }
        return Array(wordList.filter { $0.hasPrefix(partial) }.prefix(3))
    }

    /// Closest known word to a mistyped one, if it is close.
    var correction: String? {
        guard let index = mistakeIndex else { return nil }
        let wrong = words[index]
        let best = wordList.map { ($0, Self.distance(wrong, $0)) }.min { $0.1 < $1.1 }
        guard let best, best.1 <= 2 else { return nil }
        return best.0
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = a[i - 1] == b[j - 1] ? diagonal : 1 + min(diagonal, above, row[j - 1])
                diagonal = above
            }
        }
        return row[b.count]
    }
}
