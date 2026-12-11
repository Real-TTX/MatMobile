import Foundation
import MatRDP
import MatRemoteCore
import MatVNC
import MatgateScreen
import UIKit
import UniformTypeIdentifiers

/// What a backend is made from (docs/MATGATE.md › 8): a local RDP or VNC connection with what the session knows (the password from the vault or the
/// sheet), a connection of a Matgate with the account's token, or the invented desktop of the demo. A value, so the tests see what a model asked for.
struct BackendRequest: Sendable, Equatable {
    enum Kind: String, Sendable { case rdp, vnc, matgate, demo }

    var kind: Kind
    var host = ""
    var port = 0
    var userName = ""
    var password = ""
    var domain = ""
    var keyboardLayout: UInt32 = 0x407
    var quality: Quality = .auto
    /// "auto" (the view's size), "native" or "WxH".
    var resolution = "auto"
    var ignoreCertificate = false
    /// The view in desktop pixels (`SessionModel.fitSize`).
    var size: PixelSize
    /// A session on Matgate: the server, the connection's id there and the device token.
    var server: URL?
    var connection = ""
    var token = ""

    /// The size an RDP desktop starts with: the view's for "auto", the one asked for ("WxH"), else 1280×800.
    var initialSize: PixelSize {
        if resolution == "auto" { return size }
        if let asked = SessionModel.parseResolution(resolution) { return asked }
        return PixelSize(width: 1280, height: 800)
    }
}

enum SessionBackends {
    /// The engine of MatRemote for a request.
    static func make(_ request: BackendRequest) -> ScreenBackend {
        switch request.kind {
        case .rdp:
            let target = RdpBackend.Target(host: request.host, port: request.port > 0 ? request.port : 3389, userName: request.userName,
                                           password: request.password, domain: request.domain, keyboardLayout: request.keyboardLayout,
                                           quality: request.quality, resolution: request.resolution, ignoreCertificate: request.ignoreCertificate,
                                           clientName: "MatGate")
            return RdpBackend(target: target, initialSize: request.initialSize)
        case .vnc:
            return VncBackend(target: VncBackend.Target(host: request.host, port: request.port > 0 ? request.port : 5900,
                                                        userName: request.userName, password: request.password))
        case .matgate:
            return MatgateScreenBackend(server: request.server ?? URL(string: "https://invalid")!, connection: request.connection, token: request.token,
                                        quality: request.quality, resolution: request.resolution, fit: request.size)
        case .demo:
            return DemoBackend(size: request.size)
        }
    }
}

/// Everything a session needs from the app, injected (the unit tests give fakes): the connections, the Matgate tokens, the vault, the trusted
/// certificates, the settings, a clock, how a backend is made and where the remote clipboard goes.
struct SessionContext {
    /// An own connection by id (nil: deleted meanwhile).
    var connection: @MainActor (UUID) -> RemoteConnection?
    /// The server and token of a signed-in Matgate (nil: signed out).
    var matgate: @Sendable (UUID) async -> (server: URL, token: String)?
    var vault: Vault
    var knownHosts: KnownHosts
    var defaults: UserDefaults
    var clock: SessionClock
    var makeBackend: @MainActor (BackendRequest) -> ScreenBackend
    /// Text of the remote clipboard onto this device (`universal`: Universal Clipboard allowed).
    var copyToDevice: @MainActor (_ text: String, _ universal: Bool) -> Void
    /// Whether a target opens the invented desktop (DEBUG `MATGATE_DEMO`).
    var isDemo: @MainActor (SessionTarget) -> Bool
    /// Keeps the pointer mode of a connection.
    var savePointerMode: @MainActor (SessionTarget, PointerMode) -> Void
    /// A Matgate said 401: the account is signed out here.
    var signedOut: @MainActor (UUID) -> Void
    /// The screen of this device (the default pointer mode, the size when no view says one).
    var screenSize: @MainActor () -> CGSize
    /// Whether the network costs (cellular, a hotspot): a session on Matgate then starts with the quality "low".
    var networkIsExpensive: @MainActor () -> Bool
    /// How a terminal is made (SSH, the demo shell; the tests give a fake).
    var makeTerminal: @MainActor (TerminalRequest) -> TerminalBackend = TerminalBackends.make

    /// The app's own: the library and accounts of `AppModel`, the keychain, the pasteboard.
    @MainActor
    static func live(_ model: AppModel) -> SessionContext {
        SessionContext(
            connection: { [weak model] id in model?.data.connection(id) },
            matgate: { [accounts = model.accountStore] id in
                guard let account = await accounts.account(id), let server = account.server, let token = await accounts.token(id) else { return nil }
                return (server, token)
            },
            vault: model.vault,
            knownHosts: model.knownHosts,
            defaults: .standard,
            clock: SystemSessionClock(),
            makeBackend: SessionBackends.make,
            copyToDevice: { text, universal in
                // remote → device: never a prompt (writing), this device only unless the person allows Universal Clipboard
                let item: [String: Any] = [UTType.utf8PlainText.identifier: text]
                UIPasteboard.general.setItems([item], options: universal ? [:] : [.localOnly: true])
            },
            isDemo: { target in
                #if DEBUG
                return DebugHooks.opensDemo(target)
                #else
                return false
                #endif
            },
            savePointerMode: { [weak model] target, mode in
                guard let model else { return }
                if target.kind == .local, let id = target.connectionID {
                    Task { await model.setPointerMode(mode.rawValue, of: id) }
                } else {
                    UserDefaults.standard.set(mode.rawValue, forKey: "pointerMode." + target.id)
                }
            },
            signedOut: { [weak model] id in
                Task { await model?.refresh(id) }
            },
            screenSize: { UIScreen.main.bounds.size },
            networkIsExpensive: { [weak model] in model?.sessions.networkIsExpensive ?? false })
    }
}
