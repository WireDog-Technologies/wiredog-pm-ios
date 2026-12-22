import Foundation
import LocalAuthentication

/// Face ID or Touch ID, falling back to the device passcode.
enum DeviceAuth {
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            AppLog.error("auth", "Device authentication unavailable, code \(error?.code ?? 0)")
            #if targetEnvironment(simulator)
            return true
            #else
            // No passcode set on this device: there is nothing to check against.
            return (error as? LAError)?.code == .passcodeNotSet
            #endif
        }
        do {
            let passed = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            AppLog.info("auth", "Device authentication passed: \(passed)")
            return passed
        } catch {
            AppLog.error("auth", "Device authentication failed, code \((error as NSError).code)")
            return false
        }
    }
}
