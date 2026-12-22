import Foundation

/// The day lines in a conversation. A message with no date (from before dates were kept) gets none and doesn't split a day.
enum DayLabel {
    /// The line to show above each message that starts a new day: the first dated message, or one on a different day from the
    /// dated message before it. One pass over the chat.
    static func dividers(for messages: [Message], now: Date = Date(), calendar: Calendar = .current) -> [Message.ID: String] {
        var found: [Message.ID: String] = [:]
        var previous: Date?
        for message in messages {
            guard let sent = message.sentAt else { continue }
            if previous == nil || !calendar.isDate(previous!, inSameDayAs: sent) {
                found[message.id] = text(for: sent, now: now, calendar: calendar)
            }
            previous = sent
        }
        return found
    }

    static func text(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        if days > 0 && days < 7 { return date.formatted(Date.FormatStyle(calendar: calendar).weekday(.wide)) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(Date.FormatStyle(calendar: calendar).weekday(.abbreviated).month(.abbreviated).day())
        }
        return date.formatted(Date.FormatStyle(calendar: calendar).month(.abbreviated).day().year())
    }
}
