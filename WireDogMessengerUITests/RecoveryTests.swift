import XCTest

final class RecoveryTests: ATSCase {
    /// The Recovery Key screen shows 24 numbered words and the warning, offers Copy, does not change when reopened,
    /// and never replaces the key by itself ("Create a new Recovery Key" is only checked to be there, not tapped).
    func testRecoveryKeyShownAndSaved() throws {
        try ensureHome()
        app.buttons["Settings"].tap()
        let first = words(afterOpening: true)
        XCTAssertEqual(first.count, 24, "Recovery Key shows \(first.count) words, not 24: \(first)")
        XCTAssertEqual(Set(first).count, first.count > 0 ? 24 : 0, "Recovery Key repeats a word: \(first)")
        for (i, w) in first.enumerated() { XCTAssertTrue(w.range(of: "^[a-z]{3,10}$", options: .regularExpression) != nil, "Word \(i + 1) looks wrong: '\(w)'") }
        XCTAssertTrue(hasText("Anyone with these words can take over your account"), "The warning about sharing the key is missing")
        XCTAssertTrue(app.buttons["Copy all 24 words"].exists, "No 'Copy all 24 words' button")
        XCTAssertTrue(app.buttons["Create a new Recovery Key"].exists, "No way to create a new Recovery Key")
        shot("recovery-key")
        app.buttons["Copy all 24 words"].tap(); sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App left the foreground after Copy")
        goBack(to: "Recovery Key")
        let second = words(afterOpening: true)
        XCTAssertEqual(first, second, "The Recovery Key changed between two views")
    }

    /// The 24 words in order, read from an immutable snapshot of the screen. Opens the screen first if asked.
    private func words(afterOpening open: Bool) -> [String] {
        if open { let b = app.buttons["Recovery Key"]; if b.waitForExistence(timeout: 5) { b.tap() } }
        _ = app.buttons["Copy all 24 words"].waitForExistence(timeout: 10)
        sleep(1)
        guard let root = try? app.snapshot() else { return [] }
        var texts: [String] = []
        func walk(_ n: XCUIElementSnapshot) { if n.elementType == .staticText, !n.label.isEmpty { texts.append(n.label) }; n.children.forEach(walk) }
        walk(root)
        var out: [String] = []
        var i = 0
        while i < texts.count - 1 {
            if let n = Int(texts[i]), n == out.count + 1, n <= 24 { out.append(texts[i + 1]); i += 2 } else { i += 1 }
        }
        return out
    }
}
