import XCTest

final class MuteTests: ATSCase {
    private func openInfo(_ name: String) {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch.tap(); sleep(2)
    }
    private var muteRow: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mute'")).firstMatch }

    /// Timed mute: muting for 8 hours shows in Chat info and in the chat list, and unmuting puts everything back.
    /// (Whether alerts really stay quiet needs push on the phone; that is a separate two-device case.)
    func testTimedMuteSettings() throws {
        try ensureHome()
        guard let name = openFirstChat() else { XCTFail("The phone has no conversation to use"); return }
        addTeardownBlock { [self] in   // never leave a chat muted
            app.activate()
            if openFirstChat() != nil {
                openInfo(name)
                if muteRow.exists, !muteRow.label.hasSuffix("Off") { unmute() }
            }
        }
        openInfo(name)
        XCTAssertTrue(muteRow.waitForExistence(timeout: 10), "Chat info has no Mute row")
        XCTAssertTrue(muteRow.label.hasSuffix("Off"), "The chat was already muted before the test: \(muteRow.label)")
        let options = ["For 8 hours", "For 1 day", "For 1 week", "Until I turn it off"]
        muteRow.tap(); sleep(1)
        for o in options { XCTAssertTrue(app.buttons[o].exists, "Mute option '\(o)' is missing") }
        XCTAssertTrue(app.buttons["Cancel"].exists, "Mute sheet has no Cancel")
        app.buttons["For 8 hours"].tap(); sleep(2)
        let after = muteRow.label
        NSLog("ATS-MUTE row after muting: \(after)")
        XCTAssertFalse(after.hasSuffix("Off"), "Mute row still says Off after muting for 8 hours: \(after)")
        shot("mute-on")
        // The chat list shows it.
        let back = app.buttons.matching(NSPredicate(format: "label IN {'Back','Chat'}")).firstMatch
        for _ in 0..<2 where back.exists { back.tap(); sleep(1) }
        toChatsList(); sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        NSLog("ATS-MUTE list row: \(row.label)")
        shot("mute-list"); dump("mute-list")
        let icon = app.images.matching(NSPredicate(format: "identifier CONTAINS[c] 'bell.slash' OR label CONTAINS[c] 'mute'")).firstMatch
        NSLog("ATS-MUTE list icon exists: \(icon.exists) \(icon.exists ? icon.identifier : "")")
        XCTAssertTrue(row.label.localizedCaseInsensitiveContains("mute") || icon.exists, "The chat list shows nothing that says the chat is muted (row: \(row.label))")
        // The row must also say it is muted to VoiceOver (this was the gap).
        XCTAssertTrue(row.label.localizedCaseInsensitiveContains("muted"), "The muted state is not in the chat row's accessibility label (VoiceOver cannot tell): \(row.label)")
        // Unmute.
        row.tap(); sleep(2); openInfo(name)
        unmute()
        XCTAssertTrue(muteRow.label.hasSuffix("Off"), "Mute row did not go back to Off: \(muteRow.label)")
        shot("mute-off")
    }

    private func unmute() {
        muteRow.tap(); sleep(1)
        let candidates = ["Unmute", "Turn off mute", "Turn off", "Off"]
        if let c = candidates.map({ app.buttons[$0] }).first(where: { $0.exists }) { c.tap() } else { dump("unmute-options"); XCTFail("No way to unmute was offered: \(app.buttons.allElementsBoundByIndex.map { $0.label })") }
        sleep(2)
    }
}
