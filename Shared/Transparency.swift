import CryptoKit
import Foundation
import LibSignalClient

/// Key transparency, on the phone. The server keeps a public list of which identity key belongs to which account
/// (a compressed sparse Merkle tree, with a signed head for each numbered epoch). A phone checks that the key it is
/// shown for someone is in that list, checks its own entry, shows the people it writes to a proof of its own entry,
/// and compares heads with them. A server that gave out a false key would have to keep a second, different list;
/// when two phones compare heads they notice, and anyone can audit the list from outside (see
/// the server's audit script).

/// The public key the list's heads are signed with. It is public and built into the app, so a head can only have
/// come from our server's log. Which key a build uses depends on the server it talks to, not on how it was built.
enum TransparencyTrust {
    static let prodKey = "BenR2U5xwlaeZbGH/tpGwEQypCD5ZVO5uw9HAsKUmVgn"

    // ---------------------------------------------------------------------------------------------------------
    // INT PUBLIC KEY: paste the int log's public key (base64) between the quotes. Empty means int builds skip
    // every key list check. This is the only server that may have no key.
    static let intKey = ""
    // ---------------------------------------------------------------------------------------------------------

    static let intHost = "intwpmconnect.wiredogvpn.com"

    /// For tests: a key to use instead, and a server address to act as if built for.
    nonisolated(unsafe) static var override: PublicKey?
    nonisolated(unsafe) static var serverOverride: URL?

    /// int has its own key. prod, and any address this app does not know, use the prod key.
    static func keyText(for server: URL?) -> String {
        server?.host?.lowercased() == intHost ? intKey : prodKey
    }

    static func decode(_ text: String) -> PublicKey? {
        Data(base64Encoded: text).flatMap { $0.isEmpty ? nil : try? PublicKey($0) }
    }

    /// Nil only for int while it has no key: then nothing is checked, nothing warns and no line appears.
    static var logKey: PublicKey? {
        override ?? decode(keyText(for: serverOverride ?? ServerConfig.apiBaseURL))
    }
}

struct TransparencyHead: Codable, Equatable {
    var epoch: Int
    var size: Int
    var root: Data
    var previousRoot: Data
    var signature: Data

    /// The bytes the server signed.
    var message: Data {
        var data = Data("wpm-kt-head-v1".utf8)
        data.append(0)
        withUnsafeBytes(of: UInt64(max(0, epoch)).bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(max(0, size)).bigEndian) { data.append(contentsOf: $0) }
        data.append(root)
        data.append(previousRoot)
        return data
    }

    func isSigned(by key: PublicKey?) -> Bool {
        guard let key, root.count == 32, previousRoot.count == 32, signature.count == 64, epoch >= 1, size >= 1 else { return false }
        return (try? key.verifySignature(message: message, signature: signature)) ?? false
    }
}

struct TransparencyProof: Codable, Equatable {
    var head: TransparencyHead
    var siblings: [Data]
}

enum TransparencyOutcome: Equatable {
    case verified(epoch: Int)
    /// The head is not signed by the log's key.
    case badSignature
    /// The head is genuine, but this key is not what the list says belongs to this account.
    case mismatch
}

enum TransparencyCheck {
    static let maxDepth = 128

    private static func sha(_ parts: Data...) -> Data {
        var hash = SHA256()
        for part in parts { hash.update(data: part) }
        return Data(hash.finalize())
    }

    static func label(for accountID: String) -> Data { sha(Data("wpm-kt-label-v1".utf8), Data(accountID.lowercased().utf8)) }
    static func value(for identityKey: Data) -> Data { sha(Data("wpm-kt-key-v1".utf8), identityKey) }
    private static func leaf(_ label: Data, _ value: Data) -> Data { sha(Data([0]), label, value) }
    private static func node(_ left: Data, _ right: Data) -> Data { sha(Data([1]), left, right) }
    private static func bit(_ label: Data, _ depth: Int) -> Int { Int((label[label.startIndex + depth / 8] >> UInt8(7 - depth % 8)) & 1) }

    /// Checks a proof the way the server builds it: climb from the leaf to the root.
    static func check(_ proof: TransparencyProof, accountID: String, identityKey: Data, key: PublicKey? = TransparencyTrust.logKey) -> TransparencyOutcome {
        guard proof.head.isSigned(by: key) else { return .badSignature }
        guard proof.siblings.count <= maxDepth, proof.siblings.allSatisfy({ $0.count == 32 }) else { return .mismatch }
        let label = label(for: accountID)
        var hash = leaf(label, value(for: identityKey))
        for depth in stride(from: proof.siblings.count - 1, through: 0, by: -1) {
            hash = bit(label, depth) == 1 ? node(proof.siblings[depth], hash) : node(hash, proof.siblings[depth])
        }
        return hash == proof.head.root ? .verified(epoch: proof.head.epoch) : .mismatch
    }
}

/// Something the key list showed that the person should know about.
struct TransparencyAlert: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        /// The key we were shown for a contact is not the one in the public list.
        case contactKeyMismatch
        /// The public list holds a different key for OUR account than this phone has.
        case ownKeyMismatch
        /// Two genuine heads for the same epoch disagree: someone is being shown a different list.
        case splitView
        /// The server showed an older list than one it had already shown.
        case rollback
        /// A head that is not signed by the log's key.
        case badHead
    }

    var kind: Kind
    var accountID: String?
    var date: Date
    var id: String { kind.rawValue + (accountID ?? "") }
}

enum TransparencyStatus: Equatable {
    /// The contact's key is in the public list and matches.
    case verified(epoch: Int)
    /// Not checked yet: new account, or nothing shown yet.
    case unverified
    /// The key is not what the list says.
    case mismatch
}

/// What a phone remembers about the key list. Kept with the encryption sessions, so a move to a new phone carries it.
struct TransparencyState: Codable, Equatable {
    var latest: TransparencyHead?
    /// Contacts whose key was checked, and the epoch it was checked against.
    var verified: [String: Int] = [:]
    var alerts: [TransparencyAlert] = []
    /// The epoch of the proof of our own entry that we last sent to each person.
    var sentEpoch: [String: Int] = [:]
    /// When we last showed each person that proof. Optional so older saved state still loads.
    var sentAt: [String: Date]?
    var ownProof: TransparencyProof?
    var ownCheckedAt: Date?
    /// First contacts whose check has not passed yet, to be asked about again. Optional so older saved state loads.
    var waiting: [String: Waiting]?
    /// Contacts whose key the list does not agree with. Kept when the warning is dismissed.
    var mismatched: Set<String>?

    struct Waiting: Codable, Equatable {
        var since: Date
        var next: Date
        var tries = 0
        /// "Not now" on the line in the chat: it is not shown again.
        var dismissed = false
    }

    /// How long a check may stay unfinished before the chat says so.
    static let lineAfter: TimeInterval = 24 * 3_600
    /// The most contacts asked about in one round, so joining a large group sends no burst.
    static let roundLimit = 5

    /// When to ask again: after about 10 minutes, then an hour, then daily, each spread out at random.
    static func delay(after tries: Int) -> TimeInterval {
        let base: TimeInterval = tries == 0 ? 600 : (tries == 1 ? 3_600 : 86_400)
        return base * Double.random(in: 1.0...1.5)
    }

    /// Puts a contact the list disagrees about on a once-a-day round, without a line in the chat.
    mutating func askDaily(about accountID: String, now: Date) {
        var entry = waiting?[accountID] ?? Waiting(since: now, next: now)
        entry.tries = max(entry.tries, 2)
        entry.next = max(entry.next, now.addingTimeInterval(Self.delay(after: 2)))
        entry.dismissed = true
        waiting = (waiting ?? [:]).merging([accountID: entry]) { _, new in new }
    }

    mutating func alert(_ kind: TransparencyAlert.Kind, _ accountID: String? = nil, now: Date = Date()) {
        let new = TransparencyAlert(kind: kind, accountID: accountID, date: now)
        if !alerts.contains(where: { $0.id == new.id }) { alerts.append(new) }
    }

    /// A head that is genuine (signed by the log's key). Takes the newer one; two for the same epoch must agree.
    mutating func see(_ head: TransparencyHead, now: Date = Date()) {
        guard let latest else { self.latest = head; return }
        if head.epoch > latest.epoch {
            self.latest = head
        } else if head.epoch == latest.epoch, head.root != latest.root || head.size != latest.size {
            alert(.splitView, nil, now: now)
        }
    }

    func status(for accountID: String) -> TransparencyStatus {
        if mismatched?.contains(accountID) == true
            || alerts.contains(where: { $0.kind == .contactKeyMismatch && $0.accountID == accountID }) { return .mismatch }
        if let epoch = verified[accountID] { return .verified(epoch: epoch) }
        return .unverified
    }
}

extension Clean {
    /// A proof from another phone: only the right shape. Whether it is true is decided by checking it.
    static func transparency(_ proof: TransparencyProof?) -> TransparencyProof? {
        guard let proof, proof.head.root.count == 32, proof.head.previousRoot.count == 32, proof.head.signature.count == 64,
              proof.head.epoch >= 1, proof.head.size >= 1, proof.siblings.count <= TransparencyCheck.maxDepth,
              proof.siblings.allSatisfy({ $0.count == 32 }) else { return nil }
        return proof
    }
}
