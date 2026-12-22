import DeviceCheck
import Foundation

/// Asks the phone for a DeviceCheck token. The simulator and some devices can't make one, and then there is none.
struct AppDeviceTokens: DeviceTokenSource {
    func token() async -> DeviceTokenInfo? {
        guard DCDevice.current.isSupported else { return nil }
        return await withCheckedContinuation { continuation in
            DCDevice.current.generateToken { data, _ in
                continuation.resume(returning: data.map { DeviceTokenInfo(token: $0.base64EncodedString(), sandbox: Self.isDevelopmentBuild) })
            }
        }
    }

    /// A build installed from Xcode is signed for Apple's test services; TestFlight and the store are not. The server tries the
    /// other of Apple's two services if this is wrong.
    private static var isDevelopmentBuild: Bool { BuildEnvironment.usesAppleTestServices }
}
