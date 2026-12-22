import UIKit
import XCTest
@testable import WireDogMessenger

final class HandleTests: XCTestCase {
    func testValidHandle() {
        XCTAssertTrue(Handle.isValid("purplecow.kmtp4827"))
        XCTAssertTrue(Handle.isValid("  QuietRiver.HBXD2051 "))
    }

    func testRejectsVowelsInTheCode() {
        XCTAssertFalse(Handle.isValid("purplecow.abcd1234"))
    }

    func testRejectsWrongShapes() {
        XCTAssertFalse(Handle.isValid("purplecow"))
        XCTAssertFalse(Handle.isValid("purplecow.kmt4827"))
        XCTAssertFalse(Handle.isValid("purple cow.kmtp4827"))
    }

    func testGeneratedHandlesAreValid() {
        for _ in 0..<200 {
            XCTAssertTrue(Handle.isValid(Handle.generate(displayName: "PurpleCow")))
        }
    }

    func testSlugFallsBackForNamesWithoutLetters() {
        XCTAssertEqual(Handle.slug(from: "Purple Cow!"), "purplecow")
        XCTAssertEqual(Handle.slug(from: "🙂"), "name")
    }

    func testInviteLinkKeepsHandleInFragment() {
        let url = Handle.inviteLink(for: "purplecow.kmtp4827")
        XCTAssertEqual(url.fragment, "purplecow.kmtp4827")
        XCTAssertFalse(url.path.contains("purplecow"))
    }
}

/// Every icon is drawn from a system symbol by its name, so a wrong name shows nothing at all (a rename once took away the
/// phone icon everywhere).
final class IconTests: XCTestCase {
    func testEveryIconNameIsARealSymbol() {
        for icon in Icon.allCases {
            XCTAssertNotNil(UIImage(systemName: icon.rawValue), "\(icon) uses \"\(icon.rawValue)\", which is not a symbol")
        }
    }
}

final class RecoveryKeyEntryTests: XCTestCase {
    private func entry(_ text: String) -> RecoveryKeyEntry {
        RecoveryKeyEntry(text: text, wordList: ["maple", "marble", "market", "river", "velvet"])
    }

    func testAFinishedWordMovesOnButOneThatIsAlsoTheStartOfAnotherWaits() {
        let list = ["act", "action", "zebra", "river"]
        XCTAssertTrue(RecoveryKeyEntry.wordIsFinished("river zebra", wordList: list), "Nothing longer starts with it")
        XCTAssertTrue(RecoveryKeyEntry.wordIsFinished("action", wordList: list))
        XCTAssertFalse(RecoveryKeyEntry.wordIsFinished("river act", wordList: list), "It could still become action")
        XCTAssertFalse(RecoveryKeyEntry.wordIsFinished("river zeb", wordList: list), "Not a word yet")
        XCTAssertFalse(RecoveryKeyEntry.wordIsFinished("river ", wordList: list), "Already moved on")
    }

    func testEmpty() {
        XCTAssertEqual(entry("").state, .empty)
        XCTAssertEqual(entry("").counter, "0 of 24 words")
    }

    func testTypingOffersSuggestions() {
        let result = entry("river ma")
        XCTAssertEqual(result.state, .typing)
        XCTAssertEqual(result.words, ["river"])
        XCTAssertEqual(result.partial, "ma")
        XCTAssertEqual(result.suggestions, ["maple", "marble", "market"])
    }

    func testMistakeSuggestsClosestWord() {
        let result = entry("river velvit ")
        XCTAssertEqual(result.state, .mistake)
        XCTAssertEqual(result.mistakeIndex, 1)
        XCTAssertEqual(result.correction, "velvet")
        XCTAssertEqual(result.counter, "2 of 24 words, 1 to check")
    }

    func testCompleteNeeds24Words() {
        let words = Array(repeating: "river", count: 24).joined(separator: " ")
        XCTAssertEqual(entry(words).state, .complete)
    }
}

#if DEMO_DATA
@MainActor
final class AppModelTests: XCTestCase {
    private func makeModel() -> AppModel {
        let suite = "tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppModel(backend: DemoBackend(), defaults: defaults)
    }

    func testDefaultsMatchTheRequirements() {
        let model = makeModel()
        XCTAssertTrue(model.readReceipts)
        XCTAssertTrue(model.typingIndicators)
        XCTAssertEqual(model.defaultTimer, .off)
        XCTAssertFalse(model.maximumPrivacy)
        XCTAssertEqual(model.phase, .onboarding)
    }

    func testAcceptingARequestCreatesAChat() {
        let model = makeModel()
        let request = model.requests[0]
        let id = model.accept(request)
        XCTAssertNotNil(model.chat(id))
        XCTAssertFalse(model.requests.contains { $0.id == request.id })
    }

    func testResetHandleChangesTheHandle() {
        let model = makeModel()
        let old = model.profile.handle
        model.resetHandle()
        XCTAssertNotEqual(model.profile.handle, old)
    }
}
#endif

#if DEMO_DATA
final class LogStoreTests: XCTestCase {
    private func makeStore(maxBytes: Int = 1_000_000) -> LogStore {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/app.log")
        let store = LogStore(file: file, maxBytes: maxBytes, vault: LocalVault(keyStore: MemoryKeyStore()))
        addTeardownBlock { store.clear() }
        return store
    }

    func testAppendsOneLinePerEntryAndClears() {
        let store = makeStore()
        store.append(level: "INFO", category: "test", message: "first")
        store.append(level: "ERROR", category: "test", message: "second\nline")
        XCTAssertEqual(store.lines().count, 2)
        XCTAssertTrue(store.lines()[1].hasSuffix("ERROR [test] second line"))
        store.clear()
        XCTAssertTrue(store.lines().isEmpty)
    }

    func testTheFileIsEncryptedAndLeftOutOfBackups() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/app.log")
        let store = LogStore(file: file, vault: LocalVault(keyStore: MemoryKeyStore()))
        addTeardownBlock { store.clear() }
        store.append(level: "INFO", category: "test", message: "recognisable")
        store.flush()
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("recognisable".utf8)))
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertTrue(store.lines().first?.hasSuffix("recognisable") ?? false)
    }

    func testTakesOutAddressesHandlesAndIdentifiers() {
        for secret in ["https://example.com/a?b=c", "purplecow.kmtp4827", "6F9619FF-8B86-D011-B42D-00C04FC964FF",
                       "192.168.1.20", "fe80::1c2a:3bff", "9f86d081884c7d659a2feaa0c55ad015"] {
            XCTAssertFalse(LogStore.scrub("failed for \(secret) now").contains(secret), secret)
        }
        for kept in ["POST /v1/devices/link HTTP 401", "Connection failed, code -1009", "Alert: confirm (block)", "at 12:30:05"] {
            XCTAssertEqual(LogStore.scrub(kept), kept)
        }
    }

    func testDropsOldestWholeLinesWhenFull() {
        let store = makeStore(maxBytes: 1_000)
        for index in 0..<100 {
            store.append(level: "INFO", category: "test", message: "entry \(index)")
        }
        let lines = store.lines()
        XCTAssertTrue(lines.last?.hasSuffix("entry 99") ?? false)
        XCTAssertTrue(lines.allSatisfy { $0.contains(" INFO [test] entry ") && $0.hasPrefix("20") })
        XCTAssertLessThanOrEqual(lines.joined(separator: "\n").utf8.count, 1_000)
    }
}
#endif

final class ScannedCodeTests: XCTestCase {
    func testReadsAHandleOrAnInviteLink() {
        XCTAssertEqual(Handle.fromScanned("purplecow.kmtp4827"), "purplecow.kmtp4827")
        XCTAssertEqual(Handle.fromScanned(" PurpleCow.KMTP4827\n"), "purplecow.kmtp4827")
        XCTAssertEqual(Handle.fromScanned("https://wiredogvpn.com/invite#purplecow.kmtp4827"), "purplecow.kmtp4827")
    }

    func testRefusesOtherCodes() {
        XCTAssertNil(Handle.fromScanned("https://example.com/invite#purplecow.kmtp4827"))
        XCTAssertNil(Handle.fromScanned("https://wiredogvpn.com/invite#nothing"))
        XCTAssertNil(Handle.fromScanned("wiredog-link:sample"))
        XCTAssertNil(Handle.fromScanned(""))
    }

    func testServerAgeRanges() {
        XCTAssertEqual(AccountAge(serverValue: "under_week"), .new)
        XCTAssertEqual(AccountAge(serverValue: "under_month"), .underAMonth)
        XCTAssertEqual(AccountAge(serverValue: "under_year"), .underAYear)
        XCTAssertEqual(AccountAge(serverValue: "over_year"), .overAYear)
        XCTAssertEqual(AccountAge(serverValue: nil), .new)
        XCTAssertTrue(AccountAge.underAMonth.needsCare)
        XCTAssertFalse(AccountAge.underAYear.needsCare)
    }
}

final class DisappearingTimerTests: XCTestCase {
    func testTheChoicesAreTheOnesChosen() {
        XCTAssertEqual(DisappearingTimer.presets.map(\.label),
                       ["30 seconds", "5 minutes", "1 hour", "8 hours", "1 day", "1 week", "1 month"])
        XCTAssertEqual(DisappearingTimer.presets.map(\.seconds),
                       [30, 300, 3_600, 28_800, 86_400, 604_800, 2_592_000])
        XCTAssertEqual(DisappearingTimer.off.title, "Off")
    }

    func testCustomTimesReadNaturally() {
        XCTAssertEqual(DisappearingTimer(seconds: 259_200).label, "3 days")
        XCTAssertEqual(DisappearingTimer(seconds: 5_400).label, "90 minutes")
        XCTAssertEqual(DisappearingTimer(seconds: 7).label, "7 seconds")
        XCTAssertEqual(DisappearingTimer(seconds: 1_209_600).label, "2 weeks")
        XCTAssertTrue(DisappearingTimer(seconds: 259_200).isCustom)
        XCTAssertFalse(DisappearingTimer.hours8.isCustom)
        XCTAssertFalse(DisappearingTimer.off.isCustom)
    }

    func testLimits() {
        XCTAssertTrue(DisappearingTimer(seconds: 0).isOff)
        XCTAssertTrue(DisappearingTimer(seconds: nil).isOff)
        XCTAssertTrue(DisappearingTimer(seconds: 0.4).isOff)
        XCTAssertEqual(DisappearingTimer(seconds: 99 * 604_800).seconds, DisappearingTimer.longest, "A year at most")
    }

    func testSavingAndReadingBack() {
        for timer in DisappearingTimer.presets + [.off, DisappearingTimer(seconds: 259_200)] {
            XCTAssertEqual(DisappearingTimer(stored: timer.stored), timer)
        }
        // What earlier versions saved.
        XCTAssertEqual(DisappearingTimer(stored: "seconds30"), .seconds30)
        XCTAssertEqual(DisappearingTimer(stored: "minutes5"), .minutes5)
        XCTAssertEqual(DisappearingTimer(stored: "hour"), .hour)
        XCTAssertEqual(DisappearingTimer(stored: "day"), .day)
        XCTAssertEqual(DisappearingTimer(stored: "week"), .week)
        XCTAssertEqual(DisappearingTimer(stored: nil), .off)
        XCTAssertEqual(DisappearingTimer(stored: "nonsense"), .off)
    }
}

final class ChatRowStatusTests: XCTestCase {
    private func chat(_ messages: [Message]) -> Chat {
        Chat(kind: .direct(Contact(name: "Mom", tone: .violet)),
             title: "Mom", tone: .violet, messages: messages)
    }

    func testTheRowShowsHowFarOurLastMessageGot() {
        for status in [MessageStatus.sending, .sent, .delivered, .read, .failed] {
            let made = chat([Message(body: .text("hi"), outgoing: false), Message(body: .text("yo"), outgoing: true, status: status)])
            XCTAssertEqual(made.lastSentStatus, status)
        }
    }

    func testNothingIsShownWhenTheLastMessageCameFromThem() {
        let made = chat([Message(body: .text("mine"), outgoing: true, status: .read), Message(body: .text("theirs"), outgoing: false)])
        XCTAssertNil(made.lastSentStatus)
        XCTAssertNil(chat([]).lastSentStatus)
    }

    func testNoticesDoNotCountAsTheLastMessage() {
        let ours = chat([Message(body: .text("mine"), outgoing: true, status: .delivered),
                         Message(body: .notice("You set disappearing messages to 1 day")),
                         Message(body: .safetyNumberChanged)])
        XCTAssertEqual(ours.lastSentStatus, .delivered)
        let theirs = chat([Message(body: .text("mine"), outgoing: true, status: .delivered),
                           Message(body: .text("theirs"), outgoing: false),
                           Message(body: .notice("A notice"))])
        XCTAssertNil(theirs.lastSentStatus)
    }

    func testADeletedMessageShowsNothing() {
        XCTAssertNil(chat([Message(body: .deleted, outgoing: true, status: .read)]).lastSentStatus)
    }
}

/// What the Help and Licenses screens say, and the random names, checked as data.
final class ContentTests: XCTestCase {
    func testHelpAnswersEveryQuestionAndKeepsToWhatIsTrue() {
        let topics = HelpContent.topics
        XCTAssertGreaterThanOrEqual(topics.count, 8)
        XCTAssertEqual(Set(topics.map(\.id)).count, topics.count)
        for topic in topics {
            XCTAssertTrue(topic.question.hasSuffix("?") || topic.question.count > 8, topic.question)
            XCTAssertGreaterThan(topic.answer.count, 40, topic.question)
        }
        // Claims are only made once they are live and tested. Words that promise too much stay out.
        // (Help text never names other products.)
        let text = topics.map { $0.question + " " + $0.answer }.joined(separator: " ").lowercased()
        for banned in ["no logs", "zero logs", "untraceable", "anonymous", "unhackable", "military", "100%", "100 percent"] {
            XCTAssertFalse(text.contains(banned), banned)
        }
        XCTAssertTrue(text.contains("recovery key"))
        XCTAssertTrue(text.contains("can't read it"), "Says plainly what WireDog can't do")
    }

    func testLicensesNameWhatTheAppIsMadeFromWithRealLinks() {
        let names = LicenseContent.entries.map(\.name)
        XCTAssertTrue(names.contains("libsignal"))
        XCTAssertTrue(names.contains("WebRTC"))
        XCTAssertTrue(names.contains("BIP-39 word list"))
        XCTAssertTrue(names.contains { $0.contains("Iosevka") })
        for entry in LicenseContent.entries {
            XCTAssertEqual(entry.source.scheme, "https", entry.name)
            XCTAssertEqual(entry.licenseText.scheme, "https", entry.name)
            XCTAssertFalse(entry.license.isEmpty)
        }
        XCTAssertTrue(LicenseContent.entries.first { $0.name == "libsignal" }!.license.contains("Affero"))
    }

    func testAboutLinksStayHiddenUntilTheyHaveAnAddress() {
        // Each is either a real https address or nothing: never a button that goes nowhere.
        for url in [AppConfig.openSourceURL, AppConfig.privacyPolicyURL, AppConfig.termsURL] {
            if let url { XCTAssertEqual(url.scheme, "https") }
        }
    }

    func testEveryRandomNameIsAValidDisplayName() {
        for _ in 0..<500 {
            let name = NameGenerator.suggest()
            XCTAssertEqual(Clean.name(name), name)
            XCTAssertTrue(Handle.isValid(Handle.generate(displayName: name)))
        }
    }
}
