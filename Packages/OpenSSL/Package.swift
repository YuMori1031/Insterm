// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenSSL",
    platforms: [.iOS(.v17)],
    products: [.library(name: "OpenSSL", targets: ["COpenSSL"])],
    targets: [.binaryTarget(name: "COpenSSL", path: "Artifacts/COpenSSL.xcframework")]
)
