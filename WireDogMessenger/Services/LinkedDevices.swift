import CryptoKit
import Foundation
import LibSignalClient

/// What a device that is already on the account gives a new one so it can join. It travels over the secure local link
/// between the two devices (see `TransferLink`), never through the server, and is used once.
struct LinkSeed: Codable, Equatable {
    var accountID: String
    /// The account's identity: shared by every device, so contacts see no change when a device is added.
    var identityKeyPair: Data
    /// What lets people write to the account without signing in: also the account's, not the device's.
    var deliveryKey: Data
    /// The server's one-time permission to add one device, good for ten minutes.
    var token: Data
    /// Contacts and the keys they have shown. Never encryption sessions: each device has its own with everyone.
    var protocolState: Data
    var recoveryKey: Data?
}

/// A device's name and kind. Encrypted before it goes to the server, so only the person's own devices can read it.
struct DeviceNameRecord: Codable, Equatable {
    var name: String
    var kind: String
}

enum DeviceNames {
    /// A key every device of the account can make (they share the identity), and nobody else can.
    private static func key(_ identityKeyPair: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: identityKeyPair), info: Data("wpm-device-name-v1".utf8), outputByteCount: 32)
    }

    static func seal(_ record: DeviceNameRecord, identityKeyPair: Data) throws -> Data {
        try AES.GCM.seal(JSONEncoder().encode(record), using: key(identityKeyPair)).combined!
    }

    static func open(_ data: Data, identityKeyPair: Data) -> DeviceNameRecord? {
        guard let box = try? AES.GCM.SealedBox(combined: data), let plain = try? AES.GCM.open(box, using: key(identityKeyPair)),
              let record = try? JSONDecoder().decode(DeviceNameRecord.self, from: plain),
              !record.name.isEmpty, record.name.count <= 60 else { return nil }
        return record
    }
}

struct LinkAdoption: Equatable {
    var deviceNumber: Int
    /// The device signed out to make room, if there were already six.
    var removed: Int?
}

/// The account's devices: the list, removing one, and joining as a new one.
@MainActor
protocol DeviceRegistry {
    /// This device's number on the account: 1 for the phone the account was made on.
    var deviceNumber: Int { get }
    func list() async throws -> [LinkedDevice]
    func rename(_ name: String, kind: LinkedDevice.Kind) async throws
    func remove(number: Int) async throws
    /// A device on the account: what a new one needs to join. Asks the server for the one-time permission.
    func makeSeed() async throws -> LinkSeed
    /// The new device: joins the account, with keys of its own that no other device sees.
    func adopt(_ seed: LinkSeed, name: String, kind: LinkedDevice.Kind) async throws -> LinkAdoption
}

@MainActor
struct NoDeviceRegistry: DeviceRegistry {
    nonisolated init() {}
    var deviceNumber: Int { 1 }
    func list() async throws -> [LinkedDevice] { [] }
    func rename(_ name: String, kind: LinkedDevice.Kind) async throws {}
    func remove(number: Int) async throws { throw TransferError.unsupported }
    func makeSeed() async throws -> LinkSeed { throw TransferError.unsupported }
    func adopt(_ seed: LinkSeed, name: String, kind: LinkedDevice.Kind) async throws -> LinkAdoption { throw TransferError.unsupported }
}

@MainActor
struct ServerDeviceRegistry: DeviceRegistry {
    let accounts: ServerAccounts
    let messenger: ServerMessenger
    var recoveryStore: SecretStore = KeychainStore(service: "com.wiredog.messenger.recovery")

    var deviceNumber: Int { (try? accounts.savedAccount())?.device ?? 1 }

    private func account() throws -> DeviceAccount {
        guard let account = try accounts.savedAccount(), account.accountID != nil else { throw AccountError.noAccount }
        return account
    }

    func list() async throws -> [LinkedDevice] {
        let account = try account()
        struct Entry: Decodable {
            var deviceNumber: Int
            var encryptedName: Data?
            var activeMonth: String
            var you: Bool
        }
        struct Listed: Decodable { var devices: [Entry] }
        let listed = try JSONDecoder().decode(Listed.self, from: try await accounts.send("GET", "v1/devices", body: nil, as: account))
        // A device that has never said its name (the one the account was made or restored on) says it now.
        if listed.devices.contains(where: { $0.you && $0.encryptedName == nil }) {
            try? await rename(ThisDevice.name, kind: ThisDevice.kind)
        }
        return listed.devices.map { entry in
            let record = entry.you && entry.encryptedName == nil ? DeviceNameRecord(name: ThisDevice.name, kind: Self.kindText(ThisDevice.kind))
                : entry.encryptedName.flatMap { DeviceNames.open($0, identityKeyPair: account.identityKeyPair) }
            let kind: LinkedDevice.Kind = switch record?.kind { case "ipad": .ipad; case "mac": .mac; default: .iphone }
            var device = LinkedDevice(name: record?.name ?? (entry.deviceNumber == 1 ? "Main device" : "Device \(entry.deviceNumber)"), kind: kind)
            device.number = entry.deviceNumber
            device.thisDevice = entry.you
            device.activeMonth = entry.activeMonth
            return device
        }
    }

    func rename(_ name: String, kind: LinkedDevice.Kind) async throws {
        let account = try account()
        let sealed = try DeviceNames.seal(DeviceNameRecord(name: name, kind: Self.kindText(kind)), identityKeyPair: account.identityKeyPair)
        let body = try JSONSerialization.data(withJSONObject: ["encryptedName": sealed.base64EncodedString()])
        _ = try await accounts.send("PUT", "v1/devices/name", body: body, as: account)
    }

    func remove(number: Int) async throws {
        _ = try await accounts.send("DELETE", "v1/devices/\(number)", body: nil, as: try account())
    }

    func makeSeed() async throws -> LinkSeed {
        let account = try account()
        guard let accountID = account.accountID else { throw AccountError.noAccount }
        struct Made: Decodable { var token: Data }
        let made = try JSONDecoder().decode(Made.self, from: try await accounts.send("POST", "v1/devices/link", body: nil, as: account))
        return LinkSeed(accountID: accountID, identityKeyPair: account.identityKeyPair, deliveryKey: account.registration.deliveryKey,
                        token: made.token, protocolState: try messenger.exportLinkState(), recoveryKey: try recoveryStore.load())
    }

    func adopt(_ seed: LinkSeed, name: String, kind: LinkedDevice.Kind) async throws -> LinkAdoption {
        guard seed.token.count == 32, seed.deliveryKey.count == 16 else { throw TransferError.refused("What the device sent isn't a link.") }
        // Keys are made here and kept here: the phone never sees them. Held in memory until the server has accepted them,
        // so a failed attempt leaves nothing on this device.
        var account = try DeviceAccount.generateLinked(accountID: seed.accountID, identityKeyPair: seed.identityKeyPair, deliveryKey: seed.deliveryKey)
        let sealedName = try DeviceNames.seal(DeviceNameRecord(name: name, kind: Self.kindText(kind)), identityKeyPair: seed.identityKeyPair)
        struct Body: Encodable {
            var accountId: String
            var token: Data
            var deviceSecret: Data
            var registrationId: UInt32
            var signedKey: UploadKey
            var lastResortKey: UploadKey
            var oneTimeKeys: [UploadKey]
            var postQuantumKeys: [UploadKey]
            var encryptedName: Data
        }
        let r = account.registration
        let body = Body(accountId: seed.accountID, token: seed.token, deviceSecret: r.deviceSecret, registrationId: r.registrationId,
                        signedKey: r.signedKey, lastResortKey: r.lastResortKey, oneTimeKeys: r.oneTimeKeys, postQuantumKeys: r.postQuantumKeys,
                        encryptedName: sealedName)
        let (status, data) = try await accounts.request("POST", "v1/devices", body: JSONEncoder().encode(body), as: nil)
        switch status {
        case 201: break
        case 401: throw TransferError.refused("The device's permission to link had run out. Start again on both devices.")
        case 409: throw TransferError.refused("This account already has the most devices it can. Remove one first.")
        default: throw accounts.error(for: status)
        }
        struct Created: Decodable {
            var deviceNumber: Int
            var removed: Int?
        }
        let created = try JSONDecoder().decode(Created.self, from: data)
        account.deviceNumber = created.deviceNumber
        // Linking again after a reinstall: the entry this device had before goes once the new one is saved.
        let before = try? accounts.savedAccount()
        try accounts.store.save(JSONEncoder().encode(account))
        if let before, before.accountID == seed.accountID, before.device != 1, before.device != created.deviceNumber {
            _ = try? await accounts.send("DELETE", "v1/devices/\(before.device)", body: nil, as: account)
        }
        try messenger.adoptLinkState(seed.protocolState)
        if let key = seed.recoveryKey { try recoveryStore.save(key) }
        AppLog.info("devices", "This device joined the account as device \(created.deviceNumber)")
        return LinkAdoption(deviceNumber: created.deviceNumber, removed: created.removed)
    }

    static func kindText(_ kind: LinkedDevice.Kind) -> String {
        switch kind { case .iphone: "iphone"; case .ipad: "ipad"; case .mac: "mac" }
    }
}
