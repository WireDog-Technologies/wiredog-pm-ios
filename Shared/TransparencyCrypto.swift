import Foundation

extension MessageCrypto {
    /// The identity key this phone holds for a person: the one their sessions were made with.
    func identityKeyData(for accountID: String) -> Data? {
        snapshot.identities[accountID]
    }

    func updateTransparency(_ change: (inout TransparencyState) -> Void) {
        var state = snapshot.transparency ?? TransparencyState()
        change(&state)
        snapshot.transparency = state
    }

    /// Checks a proof against a key and remembers what it showed: a contact whose key is in the public list is
    /// marked, and anything that does not match becomes an alert.
    @discardableResult
    func recordTransparency(_ proof: TransparencyProof, accountID: String, identityKey: Data, now: Date = Date()) -> TransparencyOutcome {
        // With no key for this server there is nothing to check against, and nothing to warn about.
        guard TransparencyTrust.logKey != nil else { return .badSignature }
        let outcome = TransparencyCheck.check(proof, accountID: accountID, identityKey: identityKey)
        updateTransparency { state in
            switch outcome {
            case .verified(let epoch):
                state.verified[accountID] = max(state.verified[accountID] ?? 0, epoch)
                state.see(proof.head, now: now)
                state.waiting?[accountID] = nil
                state.mismatched?.remove(accountID)
                state.alerts.removeAll { $0.kind == .contactKeyMismatch && $0.accountID == accountID }
            case .badSignature:
                state.alert(.badHead, accountID, now: now)
            case .mismatch:
                state.alert(.contactKeyMismatch, accountID, now: now)
                state.mismatched = (state.mismatched ?? []).union([accountID])
                // Asked about again daily, so that a fault on the list's side does not stay for good. No line in the
                // chat: there is already a warning.
                state.askDaily(about: accountID, now: now)
            }
        }
        return outcome
    }

    /// A proof a contact sent for its own account, checked against the key this phone has for them.
    @discardableResult
    func noteTransparency(_ proof: TransparencyProof, from accountID: String, now: Date = Date()) -> TransparencyOutcome? {
        guard TransparencyTrust.logKey != nil, let identity = identityKeyData(for: accountID) else { return nil }
        return recordTransparency(proof, accountID: accountID, identityKey: identity, now: now)
    }

    // MARK: First contacts whose check has not finished

    /// Starts waiting on a contact whose key this version saved for the first time and the list has not yet confirmed.
    func awaitKeyCheck(of accountID: String, now: Date = Date()) {
        guard TransparencyTrust.logKey != nil, snapshot.newKeys?.contains(accountID) == true, !keyIsConfirmed(accountID),
              snapshot.transparency?.waiting?[accountID] == nil, snapshot.transparency?.mismatched?.contains(accountID) != true else { return }
        updateTransparency { state in
            var waiting = state.waiting ?? [:]
            waiting[accountID] = .init(since: now, next: now.addingTimeInterval(TransparencyState.delay(after: 0)))
            state.waiting = waiting
        }
    }

    /// The contacts to ask about now, a few at most, each given its next time.
    func dueKeyChecks(now: Date) -> [String] {
        // Every contact the list blocks is on the daily round, however they came to be blocked.
        let missing = (snapshot.transparency?.mismatched ?? []).filter { listBlocks($0) && snapshot.transparency?.waiting?[$0] == nil }
        if !missing.isEmpty { updateTransparency { state in missing.forEach { state.askDaily(about: $0, now: now) } } }
        guard let waiting = snapshot.transparency?.waiting else { return [] }
        let due = waiting.filter { $0.value.next <= now }.sorted { $0.value.next < $1.value.next }
            .prefix(TransparencyState.roundLimit).map(\.key)
        guard !due.isEmpty else { return [] }
        updateTransparency { state in
            for contact in due {
                guard var entry = state.waiting?[contact] else { continue }
                entry.tries += 1
                entry.next = now.addingTimeInterval(TransparencyState.delay(after: entry.tries))
                state.waiting?[contact] = entry
            }
        }
        return due
    }

    func keyCheckLine(for accountID: String, now: Date = Date()) -> Bool {
        guard TransparencyTrust.logKey != nil, let entry = snapshot.transparency?.waiting?[accountID], !entry.dismissed else { return false }
        return now.timeIntervalSince(entry.since) >= TransparencyState.lineAfter && !keyIsConfirmed(accountID)
    }
}
