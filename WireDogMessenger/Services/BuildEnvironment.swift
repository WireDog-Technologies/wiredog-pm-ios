import Foundation

/// Which of Apple's two services this build talks to. A build run or installed from Xcode is signed for Apple's test services
/// (push and DeviceCheck); one from TestFlight or the App Store for the real ones. The signing says which, so it is read from
/// the build itself, whatever its configuration is called.
enum BuildEnvironment {
    /// True when the build's signing names Apple's development services.
    static let usesAppleTestServices: Bool = {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let text = try? String(contentsOfFile: path, encoding: .isoLatin1) else {
            // No signing profile on board: a store or TestFlight build.
            return false
        }
        guard let key = text.range(of: "<key>aps-environment</key>") else { return false }
        let after = text[key.upperBound...].prefix(80)
        return after.contains("<string>development</string>")
    }()
}
