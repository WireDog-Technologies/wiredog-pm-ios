import Foundation
import LibSignalClient

/// The public key that vouches for the server's sender certificates. It is public: the matching private
/// key is kept offline and is never on a server or in a repository. A message whose sender certificate
/// does not trace back to this key is thrown away.
enum SealedSenderTrust {
    static let rootPublicKey = "BQpKI5853scXJIQosQrwWqGrnvLu9TrjX1f0XXgK7thB"

    static var root: PublicKey {
        // A fixed value in this file, so a failure here is a mistake in the file, caught by the first test run.
        try! PublicKey(Data(base64Encoded: rootPublicKey)!)
    }
}
