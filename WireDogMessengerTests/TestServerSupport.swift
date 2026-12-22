import Foundation
import LibSignalClient
@testable import WireDogMessenger

/// What every test that talks to a local test server (not included in this repository) needs: the test server signs the public key list with a
/// throwaway key, so the app is told to trust that one instead of the real one. (Without this, a proof from the test
/// server fails its signature check, and the app correctly refuses to send.)
enum TestServer {
    static let transparencyLogKey = "BWLGEB3AANGZSFZnShNLPraXMH8vYVwbS2F53PiPaOBr"

    static func trustTheTestLog() {
        TransparencyTrust.override = try? PublicKey(Data(base64Encoded: transparencyLogKey)!)
    }
}
