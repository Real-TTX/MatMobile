// swift-tools-version: 5.9
import PackageDescription

// MatKit: what every iOS app of the Mat family shares – the address of a server, the sign-in of a device (code confirmed in the browser), the token in the
// keychain, the HTTP client with the errors of the Mat APIs, multipart bodies for uploads and the colours of MatUi.
let package = Package(
    name: "MatKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MatKit", targets: ["MatKit"]),
    ],
    targets: [
        .target(name: "MatKit"),
        .testTarget(name: "MatKitTests", dependencies: ["MatKit"]),
    ]
)
