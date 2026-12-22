import Foundation

/// What Apple's DeviceCheck gives the phone: a one-use token the server hands back to Apple to read or set the two bits
/// Apple keeps for this device. The token says nothing about the person.
struct DeviceTokenInfo: Equatable {
    var token: String
    /// Made by a build run from Xcode, so Apple's development service is the one to ask.
    var sandbox: Bool
}

protocol DeviceTokenSource {
    func token() async -> DeviceTokenInfo?
}

/// For tests, previews and the notification extension: no token.
struct NoDeviceTokens: DeviceTokenSource {
    func token() async -> DeviceTokenInfo? { nil }
}
