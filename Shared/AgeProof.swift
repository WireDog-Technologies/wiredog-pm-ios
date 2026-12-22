import Foundation
import LibSignalClient

/// The public key that age vouchers are checked against. It is public, and built into the app, so what a voucher says
/// can only have come from our server. (Test builds can swap it.)
enum AgeProofTrust {
    static let signerPublicKey = "BWqfu/Uf3nSVgydaJ2nuJUe58x8RMYFQLXv8hqnzFcMm"
    nonisolated(unsafe) static var override: PublicKey?

    static var signer: PublicKey? {
        override ?? (Data(base64Encoded: signerPublicKey).flatMap { try? PublicKey($0) })
    }
}

/// A signed statement from the server that an account is in an age range, as of a moment. It travels inside the
/// encrypted request a person sends, so the server is never told who it is shown to.
struct AgeProof: Codable, Equatable {
    var age: String
    var issuedAt: Double
    var signature: Data

    static let ranges = ["under_week", "under_month", "under_year", "over_year"]
    /// How long after it was made a voucher is believed, so an account cannot keep showing an older, higher range.
    static let lifetime: TimeInterval = 3 * 86_400
    /// A little room for the two clocks to disagree.
    static let skew: TimeInterval = 600

    /// The bytes the server signed.
    static func message(accountID: String, age: String, issuedAt: Double) -> Data {
        var data = Data("wpm-age-v1".utf8)
        data.append(0)
        data.append(Data(accountID.lowercased().utf8))
        data.append(0)
        data.append(Data(age.utf8))
        data.append(0)
        withUnsafeBytes(of: UInt64(max(0, issuedAt)).bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// The range, if this is a genuine, recent voucher for this account. Otherwise nil: nothing is assumed.
    func verified(for accountID: String, now: Date = Date(), key: PublicKey? = AgeProofTrust.signer) -> AccountAge? {
        guard let key, AgeProof.ranges.contains(age), signature.count == 64,
              issuedAt <= now.timeIntervalSince1970 + AgeProof.skew,
              now.timeIntervalSince1970 - issuedAt <= AgeProof.lifetime,
              let valid = try? key.verifySignature(message: AgeProof.message(accountID: accountID, age: age, issuedAt: issuedAt), signature: signature),
              valid else { return nil }
        return AccountAge(serverValue: age)
    }
}

extension Clean {
    /// A voucher from another phone: the right shape only. Whether it is true is decided by checking it.
    static func ageProof(_ proof: AgeProof?) -> AgeProof? {
        guard let proof, AgeProof.ranges.contains(proof.age), proof.signature.count == 64, proof.issuedAt.isFinite, proof.issuedAt > 0 else { return nil }
        return proof
    }
}
