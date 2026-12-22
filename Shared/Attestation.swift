import CryptoKit
import DeviceCheck
import Foundation

/// Apple's proof that this is a genuine copy of the app on a real Apple device, made for one challenge.
struct AttestationProof: Encodable, Equatable {
    /// The key's ID: 32 bytes, the hash of its public half.
    var keyId: Data
    var object: Data
    /// What the server asked Apple to sign into the proof, so it knows the proof is fresh.
    var challenge: Data
}

/// Something that can make that proof. The real one asks the device; tests use a stand-in.
protocol DeviceAttester {
    func prove(challenge: Data) async throws -> AttestationProof
}

/// Asks the device and Apple. Only a real iPhone or iPad can: the simulator and some Macs can't.
struct AppAttester: DeviceAttester {
    func prove(challenge: Data) async throws -> AttestationProof {
        let service = DCAppAttestService.shared
        guard service.isSupported else { throw AccountError.deviceNotSupported }
        do {
            // A new key each time: it is used once, to prove this one signup, and then forgotten.
            let keyID = try await service.generateKey()
            let hash = Data(SHA256.hash(data: challenge))
            let object = try await service.attestKey(keyID, clientDataHash: hash)
            guard let key = Data(base64Encoded: keyID) else { throw AccountError.attestationFailed }
            return AttestationProof(keyId: key, object: object, challenge: challenge)
        } catch let error as DCError {
            // Apple unreachable, or busy: worth another try. Anything else is a refusal.
            AppLog.error("attest", "Apple couldn't attest, code \(error.code.rawValue)")
            throw AccountError.attestationFailed
        }
    }
}

/// The body of `POST /v1/accounts`: the registration, and the proof when the server asks for one.
struct SignupBody: Encodable {
    var registration: Registration
    var attestation: AttestationProof?
    /// Apple's DeviceCheck token, so a device a ban marked can be told no. Absent where the device can't make one.
    var device: DeviceTokenInfo?

    private enum Key: String, CodingKey { case attestation, deviceToken, deviceSandbox }

    func encode(to encoder: Encoder) throws {
        try registration.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        if let attestation { try container.encode(attestation, forKey: .attestation) }
        if let device {
            try container.encode(device.token, forKey: .deviceToken)
            try container.encode(device.sandbox, forKey: .deviceSandbox)
        }
    }
}
