import Foundation

/// The live app: nothing is invented. There are no chats until someone writes,
/// and handle lookups ask the server.
struct ServerBackend: MessengerBackend {
    let accounts: ServerAccounts

    var isAvailable: Bool { true }
    var canSendMessages: Bool { true }

    func snapshot() -> MessengerSnapshot { MessengerSnapshot() }

    /// The Recovery Key is made by `RecoveryService`, not here.
    func recoveryWords() -> [String] { [] }

    /// The words a Recovery Key can contain, for suggestions while typing.
    var recoveryWordList: [String] { RecoveryKey.wordList }

    func lookUp(handle: String) async throws -> HandleLookup? {
        try await accounts.lookUp(handle: handle)
    }
}
