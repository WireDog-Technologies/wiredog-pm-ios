import XCTest
@testable import WireDogMessenger

@MainActor
final class ChatNoticeTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
    private func message(_ at: Date?) -> Message {
        var message = Message(body: .text("hi"), time: "")
        message.sentAt = at
        return message
    }

    func testDayLinesNameTodayYesterdayAWeekdayOrTheDate() {
        let now = date(2026, 12, 14)
        XCTAssertEqual(DayLabel.text(for: date(2026, 12, 14, 1), now: now, calendar: calendar), "Today")
        XCTAssertEqual(DayLabel.text(for: date(2026, 12, 13, 23), now: now, calendar: calendar), "Yesterday")
        XCTAssertEqual(DayLabel.text(for: date(2026, 12, 11), now: now, calendar: calendar), "Friday")
        XCTAssertEqual(DayLabel.text(for: date(2026, 11, 1), now: now, calendar: calendar), "Sun, Nov 1")
        XCTAssertEqual(DayLabel.text(for: date(2025, 11, 1), now: now, calendar: calendar), "Nov 1, 2025")
    }

    func testALineAppearsOnlyWhereANewDayStarts() {
        let now = date(2026, 12, 14)
        let messages = [message(date(2026, 12, 13, 9)), message(date(2026, 12, 13, 22)), message(date(2026, 12, 14, 8)), message(date(2026, 12, 14, 9))]
        let lines = DayLabel.dividers(for: messages, now: now, calendar: calendar)
        XCTAssertEqual(lines[messages[0].id], "Yesterday")
        XCTAssertNil(lines[messages[1].id])
        XCTAssertEqual(lines[messages[2].id], "Today")
        XCTAssertNil(lines[messages[3].id])
    }

    func testMessagesWithNoDateGetNoLineAndDontSplitADay() {
        let now = date(2026, 12, 14)
        let old = message(nil)
        let first = message(date(2026, 12, 14, 8)), second = message(date(2026, 12, 14, 9))
        let lines = DayLabel.dividers(for: [old, first, message(nil), second], now: now, calendar: calendar)
        XCTAssertNil(lines[old.id])
        XCTAssertEqual(lines[first.id], "Today")
        XCTAssertNil(lines[second.id])
    }

    func testCallLinesSayWhatHappenedAndHowLong() {
        func record(_ direction: CallRecord.Direction, video: Bool = false, seconds: TimeInterval? = nil) -> CallRecord {
            CallRecord(name: "Ana", tone: .violet, direction: direction, isVideo: video, time: "", duration: seconds)
        }
        XCTAssertEqual(AppModel.callNotice(record(.missed)), "Missed voice call")
        XCTAssertEqual(AppModel.callNotice(record(.missed, video: true)), "Missed video call")
        XCTAssertEqual(AppModel.callNotice(record(.outgoing)), "Outgoing voice call")
        XCTAssertEqual(AppModel.callNotice(record(.incoming, video: true, seconds: 35)), "Incoming video call, 35 seconds")
        XCTAssertEqual(AppModel.callNotice(record(.outgoing, seconds: 252)), "Outgoing voice call, 4 minutes")
        XCTAssertEqual(AppModel.callNotice(record(.incoming, seconds: 3900)), "Incoming voice call, 1 hour 5 minutes")
    }

    func testAnAcceptedInvitationSaysSoInsteadOfAdded() {
        let me = "11111111-1111-4111-8111-111111111111", ana = "22222222-2222-4222-8222-222222222222"
        let old = GroupState(id: "g", version: 1, title: "Trip", members: [GroupPerson(accountID: me, name: "Me", role: .admin, deliveryKey: nil)], timer: 0)
        let new = old.adding(GroupPerson(accountID: ana, name: "Ana", role: .member, deliveryKey: nil))
        XCTAssertEqual(AppModel.describe(old: old, new: new, actor: me, me: me), ["You added Ana"])
        XCTAssertEqual(AppModel.describe(old: old, new: new, actor: me, me: me, accepted: [ana]), ["Ana accepted the invitation"])
    }

    func testTheEmojiListHasTheCommonOnesAndNoFragments() {
        let all = EmojiCatalog.all
        XCTAssertGreaterThan(all.count, 800, "Every single emoji this iOS knows")
        for wanted in ["😀", "😂", "👍", "🙏", "❤️", "🎉", "🔥"] { XCTAssertTrue(all.contains(wanted), wanted) }
        XCTAssertEqual(Set(all).count, all.count, "No emoji twice")
        // Skin tone swatches and flag letters only make sense inside another emoji.
        XCTAssertFalse(all.contains("\u{1F3FB}"))
        XCTAssertFalse(all.contains("\u{1F1E6}"))
        // A heart that would show as a plain symbol is asked to show as a picture.
        XCTAssertFalse(all.contains("\u{2764}"))
    }

    func testEachGroupHoldsWhatItShould() {
        func has(_ group: EmojiGroup, _ emoji: String) -> Bool {
            EmojiCatalog.groups.first { $0.group == group }?.items.contains { $0.emoji == emoji } ?? false
        }
        XCTAssertTrue(has(.people, "😀")); XCTAssertTrue(has(.people, "👍"))
        XCTAssertTrue(has(.animals, "🐶")); XCTAssertTrue(has(.animals, "🌸"))
        XCTAssertTrue(has(.food, "🍕")); XCTAssertTrue(has(.food, "☕"))
        XCTAssertTrue(has(.activity, "⚽")); XCTAssertTrue(has(.activity, "🎉"))
        XCTAssertTrue(has(.travel, "🚗")); XCTAssertTrue(has(.travel, "🌙"))
        XCTAssertTrue(has(.objects, "💡")); XCTAssertTrue(has(.objects, "📱"))
        XCTAssertTrue(has(.symbols, "❤️")); XCTAssertTrue(has(.symbols, "✅"))
        for entry in EmojiCatalog.groups { XCTAssertFalse(entry.items.isEmpty, entry.group.title) }
        let flags = EmojiCatalog.groups.first { $0.group == .flags }!.items
        XCTAssertGreaterThan(flags.count, 200)
        XCTAssertTrue(flags.contains { $0.emoji == "🇺🇸" })
    }

    func testSearchFindsEmojiByWhatTheyAreCalled() {
        let heart = EmojiCatalog.search("heart").map(\.emoji)
        XCTAssertTrue(heart.contains("❤️")); XCTAssertTrue(heart.contains("😍"))
        XCTAssertTrue(EmojiCatalog.search("smile").map(\.emoji).contains("😊"), "A word and its -ing form match")
        XCTAssertTrue(EmojiCatalog.search("heart eyes").map(\.emoji).contains("😍"), "Every word has to match")
        XCTAssertTrue(EmojiCatalog.search("THUMBS up").map(\.emoji).contains("👍"), "Case doesn't matter")
        XCTAssertTrue(EmojiCatalog.search("united states").map(\.emoji).contains("🇺🇸"), "Flags by country")
        XCTAssertTrue(EmojiCatalog.search("flag").count > 200)
        XCTAssertTrue(EmojiCatalog.search("").isEmpty)
        XCTAssertTrue(EmojiCatalog.search("zzzzqq").isEmpty)
    }

    func testRecentEmojiComeFirstAndStayShort() {
        UserDefaults.standard.removeObject(forKey: "recentReactions")
        EmojiRecents.add("😀"); EmojiRecents.add("🎉"); EmojiRecents.add("😀")
        XCTAssertEqual(EmojiRecents.all, ["😀", "🎉"], "Newest first, no repeats")
        for emoji in EmojiCatalog.all.prefix(40) { EmojiRecents.add(emoji) }
        XCTAssertEqual(EmojiRecents.all.count, EmojiRecents.most)
        UserDefaults.standard.removeObject(forKey: "recentReactions")
    }
}
