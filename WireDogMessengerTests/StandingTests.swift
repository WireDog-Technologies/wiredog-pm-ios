import XCTest
@testable import WireDogMessenger

private final class MemoryBanStore: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

private struct FixedStanding: StandingFetching {
    var result: Result<AccountStanding, Error>
    func fetch() async throws -> AccountStanding { try result.get() }
}

/// Suspensions and bans, as the phone sees them.
@MainActor
final class StandingTests: XCTestCase {
    private func makeModel(_ store: MemoryBanStore = MemoryBanStore()) -> AppModel {
        let suite = "standing-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "onboarded")
        let model = AppModel(backend: UnconnectedBackend(), archive: NoArchive(), defaults: defaults)
        model.banStore = store
        model.phase = .main
        return model
    }

    func testABanIsKeptOnThePhoneAndSurvivesTheServerDeletingTheAccount() async {
        let store = MemoryBanStore()
        let model = makeModel(store)
        model.standingService = FixedStanding(result: .success(.banned(reason: "scam", deleteOn: "2026-12-21")))
        await model.refreshStanding()
        XCTAssertEqual(model.ban?.reason, "scam")
        XCTAssertEqual(model.ban?.deleteOn, "2026-12-21")

        // A restart still knows.
        let restarted = makeModel(store)
        restarted.ban = BanNote.load(from: store)
        XCTAssertEqual(restarted.ban?.reason, "scam")

        // A week later the server has deleted the account: refused as unknown, and signing out is not what the person sees.
        model.standingService = FixedStanding(result: .failure(AccountError.unauthorized))
        await model.refreshStanding()
        model.signedOutByServer()
        XCTAssertEqual(model.phase, .main, "The ban screen stays")
        XCTAssertNotNil(model.ban)
    }

    func testAStandingCheckErasesOnlyForAClearSignedOut() async {
        let model = makeModel()
        model.standingService = FixedStanding(result: .failure(AccountError.unauthorized))
        await model.refreshStanding()
        XCTAssertEqual(model.phase, .main)
        XCTAssertTrue(model.signInRefused)
        model.standingService = FixedStanding(result: .failure(AccountError.signedOut))
        await model.refreshStanding()
        XCTAssertEqual(model.phase, .signedOut)
    }

    func testErasingThePhoneLeavesTheBanScreen() async {
        let store = MemoryBanStore()
        let model = makeModel(store)
        model.apply(standing: .banned(reason: "harassment", deleteOn: nil))
        model.eraseAfterBan()
        XCTAssertNil(model.ban)
        XCTAssertNil(BanNote.load(from: store), "The note is removed too")
        XCTAssertEqual(model.phase, .onboarding)
    }

    func testALiftedBanGoesAwayWhenTheAccountAnswersAgain() async {
        let store = MemoryBanStore()
        let model = makeModel(store)
        model.apply(standing: .banned(reason: "spam", deleteOn: "2026-12-21"))
        XCTAssertNotNil(model.ban)
        model.apply(standing: .ok)
        XCTAssertNil(model.ban)
        XCTAssertNil(BanNote.load(from: store))
    }

    func testASuspensionStopsSendingAndSaysWhyUntilItEnds() {
        let model = makeModel()
        XCTAssertNil(model.suspensionNote)
        model.apply(standing: .suspended(reason: "spam", until: Date().addingTimeInterval(86_400 * 3)))
        XCTAssertNotNil(model.suspensionNote)
        model.apply(standing: .suspended(reason: "spam", until: Date().addingTimeInterval(-60)))
        XCTAssertNil(model.suspensionNote, "Over")
        model.apply(standing: .ok)
        XCTAssertNil(model.suspensionNote)
    }

    func testCallsAreRefusedWhileSuspended() async {
        let model = makeModel()
        model.apply(standing: .suspended(reason: "scam", until: Date().addingTimeInterval(86_400)))
        model.callProblem = nil
        model.startCall(in: UUID(), video: false)
        XCTAssertNotNil(model.callProblem)
    }
}
