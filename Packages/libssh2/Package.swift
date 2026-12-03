// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "libssh2",
    platforms: [.iOS(.v17)],
    products: [.library(name: "libssh2", targets: ["CLibSSH2"])],
    targets: [.binaryTarget(name: "CLibSSH2", path: "Artifacts/CLibSSH2.xcframework")]
)
