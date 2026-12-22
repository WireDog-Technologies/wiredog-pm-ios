import XCTest

/// Two-device cases. The test runner starts one test on the phone and one on the iPad simulator at the same time
/// and passes them the other side's identity and a shared nonce (TEST_RUNNER_ATS_*).
final class PairTests: ATSCase {

    /// Prints this device's display name and handle for the runner. Changes nothing.
    func testIdentity() throws {
        try ensureHome()
        app.buttons["Settings"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label MATCHES %@", ".+, [a-z0-9]+\\.[a-z0-9]+")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "No profile row in Settings")
        let parts = row.label.components(separatedBy: ", ")
        XCTAssertEqual(parts.count, 2, "Profile row is not 'Name, handle': \(row.label)")
        NSLog("ATS-IDENTITY \(parts.first ?? "")|\(parts.last ?? "")")
    }

    /// First messages, iPad side: says hello to the phone, then waits for the reply and checks the delivery status moves on.
    func testP1Initiator() throws {
        let nonce = env("ATS_NONCE"), peerName = env("ATS_PEER_NAME"), peerHandle = env("ATS_PEER_HANDLE")
        XCTAssertFalse(nonce.isEmpty || peerHandle.isEmpty, "The runner did not pass ATS_NONCE and ATS_PEER_HANDLE")
        try ensureHome()
        let hello = "ats-\(nonce) hello from the iPad", reply = "ats-\(nonce) reply from the phone"

        if openContactChat(peerName) {
            // Already contacts: the usual case after the first run.
        } else {
            // First contact: a message request by handle.
            toChatsList()
            // With no chats the "Enter a handle" button is on the empty screen; otherwise it is in the New chat menu.
            let enter = app.buttons.matching(NSPredicate(format: "label == 'Enter a handle'")).firstMatch
            if !enter.exists, app.buttons["New chat"].exists { app.buttons["New chat"].tap(); sleep(1) }
            XCTAssertTrue(enter.waitForExistence(timeout: 5), "No 'Enter a handle' button")
            enter.tap()
            let field = app.textFields["name.abcd1234"]
            XCTAssertTrue(field.waitForExistence(timeout: 10), "No handle box")
            field.tap(); field.typeText(peerHandle + "\n")
            XCTAssertTrue(app.buttons["Send request"].waitForExistence(timeout: 20), "The handle was not found")
        }
        let started = Date()
        if app.buttons["Send request"].exists {
            let box = app.textViews.firstMatch; box.tap(); box.typeText(hello); sleep(1); app.buttons["Send request"].tap()
            sleep(3)
            _ = openChat(containing: peerHandle) || openChat(containing: peerName)
        } else {
            sendMessage(hello)
        }
        shot("p1-sent")
        let end = Date().addingTimeInterval(240)
        var seen = [String]()
        while Date() < end, !hasText(reply) {
            let s = deliveryState(forMessage: hello) ?? ""
            if !s.isEmpty, seen.last != s { seen.append(s); NSLog("ATS-STATUS ipad hello \(s) at \(Int(Date().timeIntervalSince(started)))s") }
            if !hasText(hello) { _ = openChat(containing: reply) }
            sleep(2)
        }
        XCTAssertTrue(hasText(reply), "The phone's reply did not arrive within 240 s")
        NSLog("ATS-TIMING ipad reply after \(Int(Date().timeIntervalSince(started)))s")
        shot("p1-reply")
        // The phone has read the hello by now: it should show two ticks. Stay in the chat a little so the phone's reply gets its receipt too.
        if !hasText(hello) || app.textViews.firstMatch.exists == false { _ = openChat(containing: peerName.isEmpty ? peerHandle : peerName) }
        var helloRank = deliveryRank(deliveryState(forMessage: hello))
        let tickWait = Date().addingTimeInterval(30)
        while helloRank < 2, Date() < tickWait { sleep(2); helloRank = deliveryRank(deliveryState(forMessage: hello)) }
        NSLog("ATS-STATUS-LIST ipad \(seen) final \(deliveryState(forMessage: hello) ?? "none")")
        XCTAssertGreaterThanOrEqual(helloRank, 2, "The hello never showed Delivered or Read on the iPad (last: \(deliveryState(forMessage: hello) ?? "none"))")
        sleep(20)   // keep the chat open so the phone's reply is marked as seen
    }

    /// First messages, phone side: waits for the iPad's hello (a request on first contact, a normal chat afterwards), answers it.
    func testP1Responder() throws {
        let nonce = env("ATS_NONCE")
        XCTAssertFalse(nonce.isEmpty, "The runner did not pass ATS_NONCE")
        try ensureHome()
        let hello = "ats-\(nonce) hello from the iPad", reply = "ats-\(nonce) reply from the phone"
        let started = Date(), end = Date().addingTimeInterval(300)
        var opened = false
        while Date() < end, !opened {
            toChatsList()
            let row = button(containing: hello)
            if row.exists { row.tap(); opened = true; break }
            let req = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Message request from'")).firstMatch
            if req.exists {
                req.tap(); sleep(2)
                if hasText(hello), app.buttons["Accept"].exists { app.buttons["Accept"].tap(); opened = true; break }
                toChatsList()
            }
            sleep(3)
        }
        XCTAssertTrue(opened, "The iPad's hello did not arrive within 300 s")
        NSLog("ATS-TIMING phone hello after \(Int(Date().timeIntervalSince(started)))s")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", hello)).firstMatch.waitForExistence(timeout: 20), "Hello is not shown in the conversation")
        shot("p1-received")
        sendMessage(reply)
        var seen = [String]()
        let watch = Date().addingTimeInterval(90)
        var rank = 0
        while Date() < watch, rank < 2 {
            let st = deliveryState(forMessage: reply) ?? ""
            if !st.isEmpty, seen.last != st { seen.append(st); NSLog("ATS-STATUS phone reply \(st)") }
            rank = deliveryRank(st)
            sleep(2)
        }
        NSLog("ATS-STATUS-LIST phone \(seen)")
        XCTAssertFalse(seen.isEmpty, "No delivery status on the reply")
        XCTAssertGreaterThanOrEqual(rank, 2, "The reply never showed Delivered or Read on the phone (states seen: \(seen))")
        shot("p1-replied")
    }

    /// Housekeeping, not a case: puts the disappearing-messages timer of the first chat back to Off.
    func testResetTimers() throws {
        try ensureHome()
        guard let name = openFirstChat() else { return }
        setDisappearing("Off", chatName: name)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Disappearing:'")).firstMatch.exists, "Timer is still on")
    }

    // MARK: Disappearing messages

    /// Phone side: sets a 30 second timer in the chat with the iPad, sends a message, and checks it vanishes about 30 s later.
    func testP4Setter() throws {
        let nonce = env("ATS_NONCE")
        XCTAssertFalse(nonce.isEmpty, "The runner did not pass ATS_NONCE")
        try ensureHome()
        guard let chatName = openFirstChat() else { XCTFail("The phone has no conversation to use"); return }
        addTeardownBlock { [self] in   // always put the timer back to Off, even after a failure
            app.activate(); toChatsList()
            if openFirstChat() != nil { setDisappearing("Off", chatName: chatName) }
        }
        setDisappearing("30 seconds", chatName: chatName)
        shot("p4-timer-set")
        XCTAssertTrue(hasText("disappear") || hasText("30 seconds"), "No notice in the chat that the timer changed")
        let msg = "ats-\(nonce) vanish"
        sendMessage(msg)
        let sent = Date()
        XCTAssertTrue(hasText(msg), "The message is not shown after sending")
        shot("p4-sent")
        while Date().timeIntervalSince(sent) < 120, hasText(msg) { sleep(1) }
        let gone = Int(Date().timeIntervalSince(sent))
        NSLog("ATS-TIMING phone message vanished after \(gone)s")
        XCTAssertFalse(hasText(msg), "The message was still on the phone after 120 s")
        XCTAssertTrue(gone >= 20 && gone <= 75, "The message vanished after \(gone) s, expected about 30")
        shot("p4-gone")
    }

    /// iPad side: waits for the message, which must vanish about 30 s after the iPad opens it.
    func testP4Viewer() throws {
        let nonce = env("ATS_NONCE"), peerName = env("ATS_PEER_NAME")
        try ensureHome()
        let msg = "ats-\(nonce) vanish"
        let end = Date().addingTimeInterval(300)
        var opened: Date?
        while Date() < end, opened == nil {
            if openContactChat(peerName), hasText(msg) { opened = Date(); break }
            sleep(3)
        }
        guard let seen = opened else { XCTFail("The message did not arrive on the iPad within 300 s"); return }
        shot("p4-ipad-seen")
        XCTAssertTrue(hasText("disappear") || hasText("30 seconds"), "The iPad chat shows no notice that the other side set a timer")
        while Date().timeIntervalSince(seen) < 120, hasText(msg) { sleep(1) }
        let gone = Int(Date().timeIntervalSince(seen))
        NSLog("ATS-TIMING ipad message vanished \(gone)s after opening")
        XCTAssertFalse(hasText(msg), "The message was still on the iPad 120 s after opening it")
        XCTAssertTrue(gone >= 20 && gone <= 90, "On the iPad the message vanished \(gone) s after opening, expected about 30")
        shot("p4-ipad-gone")
    }

    // MARK: Alerts with the app closed

    /// Phone side: closes the app, waits on the home screen, and checks that an alert arrives showing who wrote and what.
    func testP2Receiver() throws {
        let nonce = env("ATS_NONCE")
        XCTAssertFalse(nonce.isEmpty, "The runner did not pass ATS_NONCE")
        try ensureHome()
        guard let senderName = openFirstChat() else { throw XCTSkip("The phone has no conversation yet: run the first-messages case first") }
        let body = "ats-\(nonce) alert text"
        app.terminate()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let started = Date()
        func found(_ text: String) -> XCUIElement { springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch }
        var sawBody = false, sawGeneric = false
        while Date().timeIntervalSince(started) < 300, !sawBody {
            if found(body).exists { sawBody = true; break }
            if found("You have a new message").exists { sawGeneric = true }
            if Int(Date().timeIntervalSince(started)) % 20 == 0 { XCUIDevice.shared.press(.home) }   // wake the phone if Auto-Lock kicked in
            usleep(400_000)
        }
        if !sawBody {   // the banner may have come and gone: look in Notification Center
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.0)).press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
            sleep(2)
            sawBody = found(body).exists
            sawGeneric = sawGeneric || found("You have a new message").exists
        }
        let seenAt = Int(Date().timeIntervalSince(started))
        // Only the alert itself is captured, never the whole screen (the lock screen can show a personal wallpaper).
        if sawBody { let a = XCTAttachment(screenshot: found(body).screenshot()); a.name = "p2-alert"; a.lifetime = .keepAlways; add(a) }
        NSLog("ATS-TIMING alert seen after \(seenAt)s body=\(sawBody) generic=\(sawGeneric)")
        XCTAssertTrue(sawBody || sawGeneric, "No alert arrived within 300 s with the app closed (is the Apple push key set on int?)")
        XCTAssertTrue(sawBody, "Only the generic alert 'You have a new message' arrived: the notification extension did not replace it with the sender and text")
        XCTAssertTrue(found(senderName).exists, "The alert does not show who wrote (\(senderName))")
        found(body).tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "Tapping the alert did not open the app")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", body)).firstMatch.waitForExistence(timeout: 20), "The app opened but the message is not shown in the chat")
        shot("p2-opened")
    }

    /// iPad side: sends the message that should alert the phone.
    func testP2Sender() throws {
        let nonce = env("ATS_NONCE"), peerName = env("ATS_PEER_NAME")
        try ensureHome()
        guard openContactChat(peerName) else { throw XCTSkip("The iPad has no conversation with the phone: run the first-messages case first") }
        sleep(15)   // the phone has closed its app by now
        sendMessage("ats-\(nonce) alert text")
        shot("p2-sent")
        sleep(20)
    }
}
