import Foundation

/// The parts of the app's state that only the device services know how to read and write: the account, the
/// encryption sessions and the Recovery Key. They travel as they are kept, then each phone seals them for itself.
struct DeviceState: Equatable {
    /// The account as the Keychain holds it: identity, keys, the secret this device signs in with.
    var account: Data
    /// The encryption sessions and what has been seen of each person's keys.
    var protocolState: Data
    /// The 32 bytes behind the Recovery Key, if there is one.
    var recoveryKey: Data?
}

@MainActor
protocol DeviceTransfer {
    func exportState() throws -> DeviceState
    func importState(_ state: DeviceState) throws
    /// This phone no longer holds the account: its account, sessions and key are removed. Nothing is sent anywhere.
    func eraseState()
}

struct NoDeviceTransfer: DeviceTransfer {
    nonisolated init() {}
    func exportState() throws -> DeviceState { throw TransferError.unsupported }
    func importState(_ state: DeviceState) throws { throw TransferError.unsupported }
    func eraseState() {}
}

/// For tests and previews: the state in memory.
@MainActor
final class MemoryDeviceTransfer: DeviceTransfer {
    var state: DeviceState?
    var failImport = false
    init(state: DeviceState? = nil) { self.state = state }
    func exportState() throws -> DeviceState {
        guard let state else { throw TransferError.unsupported }
        return state
    }
    func importState(_ state: DeviceState) throws {
        if failImport { throw TransferError.refused("It couldn't be saved on this device.") }
        self.state = state
    }
    func eraseState() { state = nil }
}

@MainActor
struct ServerDeviceTransfer: DeviceTransfer {
    let accounts: ServerAccounts
    let messenger: ServerMessenger
    var recoveryStore: SecretStore = KeychainStore(service: "com.wiredog.messenger.recovery")

    func exportState() throws -> DeviceState {
        guard let account = try accounts.store.load() else { throw TransferError.refused("There's no account on this device to move.") }
        return DeviceState(account: account, protocolState: try messenger.exportProtocolState(), recoveryKey: try recoveryStore.load())
    }

    func importState(_ state: DeviceState) throws {
        // The account must be a real one before anything is written.
        guard let account = try? JSONDecoder().decode(DeviceAccount.self, from: state.account), account.accountID != nil else {
            throw TransferError.refused("What the old device sent isn't an account.")
        }
        try accounts.store.save(state.account)
        try messenger.importProtocolState(state.protocolState)
        if let key = state.recoveryKey { try recoveryStore.save(key) }
    }

    func eraseState() {
        messenger.reset()
        try? accounts.store.delete()
        try? recoveryStore.delete()
        try? KeychainStore(service: ServerRecovery.changesService).delete()
    }
}

/// Everything that moves from the old phone to the new one.
struct TransferBundle: Codable, Equatable {
    static let currentVersion = 1
    /// The most a transfer may carry. Chats are text and pointers (photos and files are fetched again), so this is generous.
    static let largest = 256 * 1024 * 1024

    var version = TransferBundle.currentVersion
    var account: Data
    var protocolState: Data
    var recoveryKey: Data?
    var archive: ArchiveData
    var avatars: [String: Data]
    var settings: TransferSettings
    /// True when this is for LINKING a device (an iPad, a Mac): `account` then holds a `LinkSeed`, the sender keeps the
    /// account, and nothing is wiped. Optional so a bundle made before linking existed still reads.
    var linking: Bool? = nil
}

struct TransferSettings: Codable, Equatable {
    var displayName: String
    var handle: String
    var readReceipts: Bool
    var typingIndicators: Bool
    var defaultTimer: String
    var appLock: Bool
    var hideInSwitcher: Bool
    var maximumPrivacy: Bool
    var backupsOn: Bool
    var linkPreviewsOn: Bool
    var notificationPreview: String
}

/// What the new phone sends back once it holds everything, and then what the old phone says when it is done.
struct TransferReply: Codable, Equatable {
    enum Status: String, Codable { case imported, failed, wiped }
    var status: Status
    var reason: String?
}
