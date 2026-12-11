// swift-tools-version: 5.9
import PackageDescription

// MatRemote: the remote desktop engines of MatGate – a Swift port of Matgate's own engine (Matgate `Mat.Remote`, MIT, the same owner), so that
// Matgate, ThixGate and MatGate speak RDP and VNC alike and a fault is fixed the same way in each. No UIKit: everything here also builds and is
// tested on the Mac (`swift test`), the live tests against the throwaway targets included (docs/MATGATE.md).
//   MatRemoteCore  the session contract (ScreenBackend), the framebuffer, input, the byte reader/writer, the TCP transport with STARTTLS, zlib
//   MatRDP         RDP (MS-RDPBCGR): X.224, TLS, NLA (CredSSP + NTLMv2), MCS, the bitmaps and orders, the channels (clipboard, display control, sound)
//   MatVNC         VNC (RFB 3.3–3.8): VNC auth, Apple Remote Desktop, VeNCrypt, Tight/ZRLE/Hextile/RRE/CopyRect/Raw, extended clipboard
//   MatgateScreen  a session on Matgate (/app/api/screen/{id}): Matgate's engine runs there, the picture comes as zlib tiles
let package = Package(
    name: "MatRemote",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MatRemote", targets: ["MatRemoteCore", "MatRDP", "MatVNC", "MatgateScreen"]),
    ],
    targets: [
        .target(name: "CZlib", linkerSettings: [.linkedLibrary("z")]),
        // the network's DNS servers asked directly (libresolv), for names the system's resolver does not find (NetworkTransport)
        .target(name: "CResolv", linkerSettings: [.linkedLibrary("resolv")]),
        .target(name: "MatRemoteCore", dependencies: ["CZlib", "CResolv"]),
        .target(name: "MatRDP", dependencies: ["MatRemoteCore"]),
        .target(name: "MatVNC", dependencies: ["MatRemoteCore", "CZlib"]),
        .target(name: "MatgateScreen", dependencies: ["MatRemoteCore"]),
        .testTarget(name: "MatRemoteCoreTests", dependencies: ["MatRemoteCore"]),
        .testTarget(name: "MatRDPTests", dependencies: ["MatRDP"], exclude: ["Graphics/TestData", "Orders/TestData"]),
        .testTarget(name: "MatVNCTests", dependencies: ["MatVNC", "CZlib"]),
        .testTarget(name: "MatgateScreenTests", dependencies: ["MatgateScreen"]),
    ]
)
