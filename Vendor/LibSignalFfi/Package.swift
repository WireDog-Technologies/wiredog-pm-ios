// swift-tools-version:6.0
import PackageDescription

// The compiled half of libsignal, published with each release. Its version must
// match the libsignal package version in the Xcode project, and the checksum
// comes from that release's .sha256 file.
let version = "0.109.1"

let package = Package(
    name: "LibSignalFfi",
    products: [.library(name: "LibSignalFfi", targets: ["LibSignalFfi"])],
    targets: [
        .binaryTarget(
            name: "LibSignalFfi",
            url: "https://build-artifacts.signal.org/libraries/libsignal-client-ios-build-v\(version).xcframework.zip",
            checksum: "922e59d4f44bee00d5690a36a9bc82975f6c855f697b31adf1ca8e028626b1c3"
        )
    ]
)
