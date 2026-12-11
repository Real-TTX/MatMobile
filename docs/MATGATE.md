# MatGate for iPhone and iPad – concept

MatGate (`Apps/MatGate`) is the remote desktop client of the Mat family on iPhone and iPad: what ThixGate is on Windows and macOS
(Matgate `docs/thixgate-plan.md`). The user's brief (11.12.2026): first a **local client without any server** (connections and passwords on the
device, RDP and VNC directly in the LAN or VPN), and **Matgate as an add-on** (sign in at a Matgate, its connections beside the own ones, the
session through Matgate, which tunnels inside – the credentials stay on Matgate); full screen, on-screen keyboard with special keys, hardware
keyboard and mouse on the iPad, touch as trackpad and as direct tapping, several sessions, reconnecting; iPhone and iPad from the start. RDP and
VNC first.

How this came about: a research pass over Matgate (app API, screen socket, browser touch UX, the Mat.Remote engine), ThixGate, MatKit and the test
infrastructure, then a design panel (three independent proposals – reuse Mat.Remote, mature engines, ship small and layer – scored by three judges
for licences/App Store/security, feasibility on this setup, and user-facing quality). Contested facts were checked on 11.12.2026 against the
sources (`gh api`, the web): ✔ checked, ⚠ still open.

## Status (11.12.2026)

| Piece | State |
|---|---|
| Matgate device sign-in (`/app/api/device/start`, `/poll`, page `/app/device`) | built on Matgate branch `feature/app-device-signin` (0.74.0, tests green), not merged, not live |
| Throwaway targets | ve-docker-2 `~/matgate-mobile-test`: Matgate `10.10.238.204:14850` (admin@example.com), xrdp `:14851`, FreeRDP shadow with NLA `:14852`, TigerVNC `:14853` (Matgate's own test desktop) |
| App, engines | this document; built after it is agreed |

---

## 1. Decision summary

| Area | Choice | Why | Rejected alternatives |
|---|---|---|---|
| Local RDP | **FreeRDP 3.34.2** (Apache-2.0), static `MatFreeRDP.xcframework` with slices ios-arm64, ios-arm64-simulator and **macos-arm64** (for host tests), plus a clean-room C shim `mg_rdp` compiled into it | Brings NLA/CredSSP, licensing, ARC reconnect, DisplayControl, GFX with **H.264 through VideoToolbox**. ✔ `h264_videotoolbox.m` exists at 3.34.2 and not at 3.33.0. `WITH_APPLE_VIDEOTOOLBOX` defaults ON for iOS ≥8 and macOS ≥10.10, and it switches on `WITH_GFX_H264` (CMakeLists.txt:477). | Mat.Remote via NativeAOT: iOS NativeAOT is "experimental", needs the .NET SDK on the Mac, unknown with Xcode 27, SecureTransport only. Swift port: 7–15k lines of new protocol code, no GFX or licensing, never run against Windows. iFreeRDP as the app. |
| OpenSSL | **3.5.10 LTS** (✔ released 2026-12-01; ✔ `ios64-xcrun` and `iossimulator-arm64-xcrun` are in 3.5's `15-ios.conf`) | LTS support to 2030 means fewer forced bumps. FreeRDP 3.x supports OpenSSL 3. | 4.0.4, which upstream's iOS superbuild tracks: shorter support. Kept as fallback. |
| Local VNC | **RoyalVNCKit fork** vendored in `Packages/RoyalVNCKit` (MIT; ✔ archived, last push 2026-09-21) with 4 patches | Production-tested (Royal TS). Tight **with JPEG** (✔ `JPEGQualityLevelEncoding.swift`), ARD, UltraVNC MS-Logon II, IOSurface/custom framebuffer allocator | Swift port of Mat.Remote/Vnc: the reserve plan, and the round-2 route to VeNCrypt. LibVNCClient (GPL). |
| Via Matgate | **Screen socket `/app/api/screen/{id}` only** | Credentials stay on Matgate. Works for ReadOnly and through tunnels. `screen.auth` covers connections with no stored login. | Relay this round: it puts the login on the device and is not needed for done. Deferred behind seams. |
| WebSocket transport | **Network.framework `NWProtocolWebSocket`** with `setAdditionalHeaders` (Bearer) and `maximumMessageSize = 64 MiB` | Header is under our control, not subject to ATS, runs on macOS for host tests | `URLSessionWebSocketTask`: Authorization is a header URLSession reserves (⚠ works in practice, not guaranteed) |
| Sign-in | Device flow added to Matgate: `/app/api/device/start` and `/device/poll`; MatKit `DeviceSignIn` unchanged | Same pattern as the other Mat apps; iOS cannot receive loopback PKCE callbacks | PKCE plus an in-app NWListener (fragile) |
| Rendering | One BGRX `Framebuffer` per session, Metal `CAMetalLayer`, dirty-rect `replace(region:)`, CG fallback in DEBUG | Proven path, headless-testable | IOSurface zero-copy texture: optional later optimisation |
| Engine/test packaging | SPM package `Packages/MatRemote` (engines, wire, input, touch, transform) | `swift test` on the Mac host against ve-docker-2 live targets, no simulator needed | Everything in the app target |
| Certificates | Verification on by default: TOFU with SHA-256 per host:port, **blocking** warning when it changes | TLS-only RDP sends the password inside TLS | Display-only fingerprint (one-engine), always-accept (ship-and-layer) |
| Export compliance | `ITSAppUsesNonExemptEncryption = YES` | OpenSSL is bundled and protects session content | `false` (wrong whenever a non-OS TLS library is bundled) |
| Mac mini | One user-local **CMake 4.5.1** in `~/opt` (✔ Kitware universal tarball plus SHA-256 file; PyPI wheel needs Python ≥3.8, and the Mac has 3.9.6). No .NET, no Homebrew. | Only extra tool FreeRDP needs. pkg-config is only needed for optional dependencies that are switched off. | .NET SDK; Homebrew |

**Corrections applied to the proposals.**
- **Licence of the iOS glue.** ✔ `client/iOS/FreeRDP/ios_freerdp.m` is **MPL-2.0** (Thincast 2013), not Apache. The shim is written clean-room and only consults upstream. Any file that is copied keeps its MPL header and is listed in the notices.
- **Dictation.** It is not offered with plain `UIKeyInput`, so this round does not promise it.
- **Cmd+Tab, Cmd+Space, Globe.** These can never be captured.
- **Keychain access group.** It is the plain `group.info.schmoldt.matgate` (✔ MatDo passes its plain group id). No Team-ID prefix.
- **iOS NativeAOT.** It is experimental, not "supported".
- **ITSAppUsesNonExemptEncryption.** Must be YES when a TLS library is bundled.
- **VideoToolbox H.264 in 3.34.2.** Present (judge 2's doubt is refuted by the source tree).
- **RoyalVNC clipboard.** ✔ RoyalVNC polls `UIPasteboard.general` on a timer (`VNCClipboard.Monitor`). That would trigger the paste prompt and leak the clipboard, so it is patched out.
- **"74 commits".** That count is Matgate-wide, not Mat.Remote.

---

## 2. Architecture

```
Packages/
  MatKit/                       (+ KeychainStore(accessible:), MatTheme.gate/gateText)
  RoyalVNCKit/                  fork + PATCHES.md
  MatRemote/
    Package.swift               iOS 17, macOS 14
    Engine/MatFreeRDP.xcframework   (gitignored; copied by scripts/freerdp/link.sh)
    Native/mg_rdp.h, mg_rdp.c, module.modulemap   (compiled INTO the xcframework)
    Sources/MatRemoteCore/      ScreenBackend, Framebuffer, RemoteInput(+JSON), KeyTables(+keys.json),
                                TouchInterpreter, ViewTransform, ReconnectPolicy, DemoBackend
    Sources/RDPEngine/          FreeRDPBackend.swift (binaryTarget MatFreeRDP; links VideoToolbox,
                                CoreMedia, CoreVideo, AudioToolbox, Security, libz, libc++)
    Sources/VNCEngine/          RoyalVNCBackend.swift
    Sources/MatgateScreen/      ScreenWire, WebSocketChannel (NWConnection), TileDecoder, MatgateScreenBackend
    Sources/CZlib/              (linkedLibrary "z")
    Tests/…                     unit + env-gated Live* tests (run with swift test on the host)
Apps/MatGate/
  App/      MatGateApp, scenes, Views/{Welcome,Library,Sidebar,ConnectionForm,Settings,SignIn,Licences}
  Session/  SessionManager, SessionModel, SessionScreen, RenderView/Renderer/Shaders.metal,
            SessionInputView, KeyBarView, CertificateSheet, CredentialSheet
  Shared/   Library, LibraryStore, LibraryTree, MatgateAccount, MatgateAPI, KnownHosts, KeyboardLayoutId
  Resources/, Tests/, UITests/
project.matgate.yml             XcodeGen include (enable: ${MATGATE_ENABLE})
scripts/freerdp/{versions.env,build.sh,link.sh}, scripts/matgate-test-token.mjs
```

- **Keeping other apps' builds working.** ✔ XcodeGen supports `include: - path: project.matgate.yml, enable: ${MATGATE_ENABLE}`. `build.sh` sets `MATGATE_ENABLE=true` only when the xcframework exists. Without that, CI and MatPhoto builds would fail to resolve a missing binaryTarget.
- **Updating the shim.** `scripts/freerdp/build.sh shim` recompiles only `mg_rdp.c` and re-runs libtool, in seconds. Swift sees only `mg_rdp.h`; FreeRDP headers stay private.

**Core protocol (exact):**

```swift
public struct PixelSize: Hashable, Sendable { public var width: Int; public var height: Int }
public struct PixelRect: Hashable, Sendable { public var x, y, width, height: Int }
public enum MouseButton: Int, Sendable { case left = 0, middle, right, back, forward }

public enum RemoteInput: Sendable, Equatable {
    case move(x: Int, y: Int)
    case button(MouseButton, down: Bool)
    case wheel(dy: Int, dx: Int)                 // 120 per notch, dy > 0 = up
    case key(scancode: UInt16, extended: Bool, keysym: UInt32, down: Bool, altGr: Bool)
    case text(String)
    case releaseAll
}

public enum Quality: String, Sendable, Codable { case auto, medium, low, fast }
public enum EndReason: Sendable, Equatable {
    case userClosed, remoteClosed(String?), taken, authFailed(String?), certificateRejected,
         network(String), signedOut, backgroundExpired, error(String)
}
public enum SessionPhase: Sendable, Equatable {
    case connecting, authenticating, checkingCertificate, live, reconnecting(attempt: Int), ended(EndReason)
}
public struct BackendCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public static let canResize = Self(rawValue: 1), clipboardText = Self(rawValue: 2),
                       sound = Self(rawValue: 4), liveQuality = Self(rawValue: 8),
                       watchOnly = Self(rawValue: 16)
}
public enum BackendEvent: Sendable {
    case phase(SessionPhase)
    case resized(PixelSize)
    case cursor(CursorImage?)                    // nil = default arrow
    case cursorHidden(Bool)
    case pointerMoved(x: Int, y: Int)            // server-driven pointer
    case clipboardText(String)
    case capabilities(BackendCapabilities)
    case status(String, message: String?)
    case stats(SessionStats)
}
public struct CredentialRequest: Sendable { public var need: Set<CredentialField>; public var userName, domain: String; public var failed: Bool }
public struct Credentials: Sendable { public var userName, password, domain: String; public var remember: Bool }
public struct CertificateInfo: Sendable { public var host: String; public var port: Int; public var sha256: String
                                          public var subject, issuer: String; public var changedFrom: String? }
public enum TrustDecision: Sendable { case trustAndRemember, trustOnce, reject }

public protocol ScreenHost: AnyObject, Sendable {
    func credentials(for request: CredentialRequest) async -> Credentials?   // nil = cancel
    func trust(_ certificate: CertificateInfo) async -> TrustDecision
}

public protocol ScreenBackend: AnyObject, Sendable {
    var framebuffer: Framebuffer { get }
    var events: AsyncStream<BackendEvent> { get }
    func run(host: ScreenHost, initialSize: PixelSize) async -> EndReason   // connect + session
    func send(_ input: RemoteInput)                // non-blocking, any thread
    func resize(to size: PixelSize)
    func setClipboard(_ text: String, paste: Bool)
    func secureAttention()
    func requestFullUpdate()
    func setQuality(_ quality: Quality)
    func close()
}

public final class Framebuffer: @unchecked Sendable {   // BGRX, top-down, stride 64-aligned
    public var size: PixelSize { get }; public var stride: Int { get }; public var generation: UInt64 { get }
    public func withLockedPixels<R>(_ body: (UnsafeMutableRawPointer, Int, PixelSize) throws -> R) rethrows -> R
    public func markDirty(_ rect: PixelRect)
    public func takeDirty() -> [PixelRect]          // ≤16 rects, else one bounding box
    func reallocate(_ size: PixelSize) -> UnsafeMutableRawPointer   // generation += 1
}

public enum SessionTarget: Sendable { case rdp(RDPTarget), vnc(VNCTarget), matgate(MatgateScreenTarget), demo }
public enum BackendFactory { public static func make(_ target: SessionTarget) -> ScreenBackend }
```

**Transports:**
- RDP: FreeRDP's own TCP socket, with OpenSSL TLS on top.
- VNC: RoyalVNC's `NWConnection`.
- Matgate screen: `NWConnection` with `NWProtocolWebSocket`; for https, `NWProtocolTLS` with system trust.
- REST: MatKit `MatClient` over URLSession.
- Relay seams (deferred):
  - FreeRDP `rdp_transport_io.TCPConnect` / `ConnectLayer` (✔ `transport_io.h`, since 3.9).
  - RoyalVNC transport injection (a patch held for round 2).

---

## 3. Local RDP engine

**Build** (`scripts/freerdp/build.sh`, pinned in `versions.env`, tarball SHA-256s checked, ~3 GB temporary, deleted afterwards):

1. **OpenSSL 3.5.10.**
   - Configure targets per slice: `ios64-xcrun`, `iossimulator-arm64-xcrun`, `darwin64-arm64-cc`.
   - Flags: `no-shared no-tests no-apps no-docs no-dso no-engine`, plus `-miphoneos-version-min=17.0` or `-mmacosx-version-min=14.0`.
   - Then `make build_sw install_sw`.
2. **FreeRDP 3.34.2 per slice.**
   - iOS slices: `-DCMAKE_TOOLCHAIN_FILE=cmake/ios.toolchain.cmake -DPLATFORM=OS64|SIMULATORARM64 -DDEPLOYMENT_TARGET=17.0`.
   - macOS slice: `-DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0`.
   - Generator: Unix Makefiles.
   - On: `BUILD_SHARED_LIBS=OFF BUILTIN_CHANNELS=ON WITH_CLIENT_COMMON=ON WITH_CLIENT_CHANNELS=ON WITH_OPENSSL=ON OPENSSL_USE_STATIC_LIBS=ON WITH_INTERNAL_RC4=ON WITH_INTERNAL_MD4=ON WITH_INTERNAL_MD5=ON WITH_APPLE_VIDEOTOOLBOX=ON`.
   - Off: `WITH_CLIENT WITH_SERVER WITH_SAMPLE WITH_PROXY WITH_SHADOW WITH_WINPR_TOOLS WITH_MANPAGES BUILD_TESTING WITH_FFMPEG WITH_VIDEO_FFMPEG WITH_DSP_FFMPEG WITH_SWSCALE WITH_OPENH264 WITH_OPUS WITH_FAAD2 WITH_FAAC WITH_SOXR WITH_KRB5 WITH_PCSC WITH_FUSE WITH_CUPS WITH_CAIRO WITH_X11 WITH_WAYLAND WITH_URIPARSER WITH_JPEG WINPR_UTILS_IMAGE_{PNG,WEBP,JPEG} CHANNEL_URBDRC CHANNEL_RDPECAM`, plus `WITH_JSON_DISABLED=ON`.
   - The script **fails** if CMake prints "Manually-specified variables were not used", or if `CMakeCache.txt` shows `WITH_GFX_H264` ≠ ON.
3. **Package.**
   - Compile `mg_rdp.c` against the slice headers.
   - `libtool -static -o libMatFreeRDP.a` over the shim, `libfreerdp3`, `libfreerdp-client3`, `libwinpr3`, the channel client libraries, `libssl` and `libcrypto`.
   - Headers: `mg_rdp.h` plus `module.modulemap`.
   - `xcodebuild -create-xcframework`.
   - Output to `~/Development/_deps/freerdp/3.34.2-ossl3.5.10/` with `BUILDINFO.json` (versions, flags, hashes, sizes) and `LICENSES/`.
4. **Checks.** `lipo -info`, `vtool -show-build` (minos 17.0 / 14.0), `nm -gU | grep mg_rdp_new`, and a host `LinkTests` assertion that `mg_rdp_version()` returns "3.34.2".

**Shim** (`mg_rdp.h`, clean-room, about 1.5k lines of C). Each instance runs on its own thread: `WaitForMultipleObjects` over the event handles plus our input event, then `freerdp_check_event_handles`.
- Lifecycle: `mg_rdp* mg_rdp_new(const mg_rdp_config*, const mg_rdp_callbacks*, void* ctx)`, `int mg_rdp_run(mg_rdp*)` (blocking, returns the last error), `mg_rdp_stop`, `mg_rdp_free`, `mg_rdp_reconnect`.
- Input goes through a locked ring and is executed on the RDP thread: `mg_rdp_mouse(x,y,flags)`, `mg_rdp_button(b,down,x,y)`, `mg_rdp_wheel(delta,horizontal)` (split into ±255 steps), `mg_rdp_key(scan,ext,down)` (`freerdp_input_send_keyboard_event_ex`), `mg_rdp_unicode(utf16,down)`, `mg_rdp_sync_locks`, `mg_rdp_sas`, `mg_rdp_resize(w,h,desktopScale,deviceScale)` (disp channel), `mg_rdp_set_clipboard(utf8)`, `mg_rdp_refresh`.
- Framebuffer: `gdi_init_ex(instance, PIXEL_FORMAT_BGRX32, stride, buffer, NULL)` (✔ signature) with **our** `Framebuffer` memory. On DesktopResize: `on_resize`, Swift reallocates, then `gdi_resize_ex`. `BeginPaint`/`EndPaint` take and release the framebuffer lock; EndPaint reports the invalid region through `on_dirty`.
- Other callbacks: `on_pointer(hotX,hotY,w,h,rgba)` / `on_pointer_hidden` / `on_pointer_default` / `on_pointer_position`, `on_clipboard_text`, `on_state`, `on_authenticate` (AuthenticateEx; blocks on a semaphore until Swift answers), `on_verify_certificate` (VerifyCertificateEx / VerifyChangedCertificateEx).

**Settings.**
- NLA, TLS and RDP security all on; negotiation picks.
- `TlsSecLevel` and `TLSMinVersion` are left at the defaults (TLS 1.2+).
- `IgnoreCertificate = FALSE` always; `CertificateCallbackPreferPEM = TRUE`.
- `SupportGraphicsPipeline`, `GfxH264`, `GfxAVC444v2`, `GfxProgressive`, `RemoteFxCodec` on. GFX/H.264 has a per-connection off switch ("Video-Codec aus").
- `SupportDisplayControl`, `DynamicResolutionUpdate`, `AutoReconnectionEnabled` (`AutoReconnectMaxRetries = 5`), `RedirectClipboard`.
- `KeyboardLayout` = the connection's KLID; `ClientHostname` = `MatGate`.
- `AudioPlayback` follows the connection's setting, **default off this round** (rdpsnd iOS backend is ✔ present but unverified here).
- Logging: `WLog_SetLogLevel(root, WLOG_ERROR)` in Release and nothing that formats settings. ⚠ Check that no credential appears at DEBUG in our own logs.

**TLS / CredSSP.**
- Handled entirely inside FreeRDP: OpenSSL STARTTLS after X.224, winpr NTLM through SPNEGO, CredSSP public-key binding.
- No Kerberos (krb5 off). NTLM-only domains work; Kerberos-only fails.
- Certificate (TOFU):
  - The shim computes SHA-256 of the DER from the PEM and calls `ScreenHost.trust`.
  - `KnownHosts` (`known-hosts.json` in the app group) maps host:port to sha256.
  - Unknown fingerprint: a sheet with fingerprint, subject and issuer, and the choices "Vertrauen" / "Nur diesmal" / "Abbrechen".
  - Changed fingerprint: a blocking red warning, default "Abbrechen".
  - The shim always returns "accept for this session" (2) to FreeRDP, so FreeRDP never persists anything and our store stays authoritative.
  - Connections imported from ThixGate with `ignoreCertificate=true` auto-accept once and show the badge "Zertifikat nicht geprüft".

**Codecs:** GFX (AVC420/AVC444 via VideoToolbox, Progressive, RemoteFX, ClearCodec, planar), plus the legacy bitmaps and orders.

**Channels:** cliprdr (text), disp, drdynvc, rdpgfx; rdpsnd behind the setting.

**Deferred:** RD Gateway UI, Kerberos/Entra, smartcard, drives, microphone, multi-monitor, image/file clipboard, relay transport.

---

## 4. Local VNC engine

RoyalVNCKit fork, Swift 5 language mode. Patches (each with a test, listed in `PATCHES.md`):

1. **Build hygiene.**
   - Static library product; drop `-enable-library-evolution`.
   - Remove the demo executable and the `Cstb` dependency (used only on Linux, Windows and Android).
   - Pin the CryptoSwift dependency to a **revision**: today it points at the `royalapplications/CryptoSwift` branch `foundationessentials`. Vendor it if that fork disappears.
2. **Client SetDesktopSize (251).** About 80 lines, ported from Matgate `VncClient.Input.cs:78-111` (MIT, same owner). It reuses the screen id and flags from ExtendedDesktopSize and sends at most once every 300 ms.
3. **Clipboard.** Remove the pasteboard monitor and the `UIPasteboard` access. Incoming ServerCutText goes to a delegate callback; outgoing text goes through a public `sendClipboard(_:)` only.
4. **Framebuffer allocator.** A `VNCFramebufferAllocator` backed by our `Framebuffer` storage and locks, so there is no copy. If RoyalVNC's local pixel layout is not 32-bit BGRX/BGRA (⚠ check `VNCFramebuffer.Properties` at the first build), copy and convert the dirty rects instead.

Supported this round: security types None, VncAuth, ARD and MS-Logon II. Encodings Tight+JPEG, ZRLE, Zlib, Hextile, CoRRE, RRE, CopyRect, with cursor, DesktopSize/ExtendedDesktopSize, LastRect and ContinuousUpdates.

Our layer (`RoyalVNCBackend`) adds:
- wheel deltas accumulated to multiples of 120, at most 10 notches per event;
- one keysym per **Unicode scalar** (`cp < 0x100 ? cp : 0x01000000|cp`), which fixes Matgate's surrogate bug;
- the AltGr release sequence (`ag`: release 0xFFE3, 0xFFEA, 0xFE03 first);
- Ctrl+Alt+Del as 0xFFE3 + 0xFFE9 + 0xFFFF;
- paste as cut text, then Ctrl+V.

JPEG quality follows the connection's quality setting: auto/fast = 8, medium = 6, low = 4.

Not supported: VeNCrypt/TLS. TLS-only TigerVNC servers are refused with a clear message. Direct VNC connections carry the badge "unverschlüsselt", and the form explains "nur im LAN/VPN". **Never add X509Plain/X509Vnc without certificate verification or pinning.** Round 2 adds VeNCrypt either through an `NWProtocolFramer` STARTTLS stack in the fork (forum-confirmed pattern) or by switching to a Swift port of Mat.Remote/Vnc.

---

## 5. Matgate

**Changes to Matgate** (built: branch `feature/app-device-signin` from origin/main, 0.74.0, CI image `ghcr.io/real-ttx/matgate:feature-app-device-signin`;
merge and production rollout are the user's call; documented in Matgate `docs/thixgate-plan.md`, section "MatGate für iPhone und iPad"):

1. **`Matgate/Services/MatgateDesk.cs`:** `AppClients.Allowed["matgate-ios"] = "MatGate"`, `AppClients.DeviceSignIn = {matgate-ios}`.
   - `/app/authorize` refuses `matgate-ios` (it signs in with a code only).
   - **Least privilege:** `AppClients.MayRelay` – a MatGate token gets 403 on `relay/*`; the session on Matgate is its only way in, so the
     credentials stay on Matgate. Lifted when the relay is wanted.
2. **`Mat.Desk.Server/AppDeviceStore.cs`** (the library that also holds the PKCE codes and the devices): `StartDeviceSignIn` / `FindDeviceSignIn` /
   `AnswerDeviceSignIn` / `PollDeviceSignIn` – in memory, keyed by SHA-256 of the long code; each entry `{userCode, app, deviceName, startedAt,
   startAddress, expires (600 s), state Pending|Allowed(userId)|Denied}`; at most 1000, swept on every start; the allowed entry is taken out
   atomically, so the token comes exactly once. `AddDevice(…, replaceSameName: true)` replaces an earlier device of the same user, app and name.
3. **`Matgate/Web/EndpointMapping.AppDevice.cs`:**
   - `POST /app/api/device/start` (anonymous; policy `device-start`, 20/min per address) `{"client":"matgate-ios","deviceName":"…"}` →
     `{"deviceCode":"<b64url 32B>","userCode":"KQPM-4821","verificationUrl":"<MAT_PUBLIC_URL or request>/app/device?code=KQPM-4821","interval":5,"expiresIn":600}`;
     unknown client → 400 `{"error":"invalid_client","message","field":"client"}`; too many open → 503.
   - `POST /app/api/device/poll` (policy `device-poll`, 300/min per address – phones behind one carrier address; MatKit gives up on a 429)
     `{"deviceCode"}` → 428 `authorization_pending` · 400 `access_denied` / `expired_token` (`{error, message, field:"deviceCode"}`) · 200
     `{"token":"mgd_…","accountName","deviceId","user":{id,userName,displayName}}` once (the user must still exist and be enabled).
   - `GET /app/device?code=` / `POST /app/device` (`decision=allow|deny`, `code`): `.RequireAuthorization()` (password, TOTP, MatIdentity, Entra
     first) and CSRF.
4. **`HtmlViews.App.cs`:** the approval page – "MatGate auf „…“ zulassen?", the code large with "Zeigt die App diesen Code?", "Angefragt am … von
   <address>. Den Gerätenamen hat die App angegeben.", the warning "Nur zulassen, wenn du die Anmeldung gerade selbst auf deinem Gerät gestartet
   hast. Wer dir einen Code schickt, will an deine Verbindungen.", what the app may then do; a code field when the code is missing or stale; a
   last page "Fenster schließen und zur App zurückkehren". Logged like the PKCE sign-in.
5. **Tests:** `tests/unit/Access.Tests/AppDeviceSignInTests.cs` (allow → token once, refuse, unknown/expired code, the short code as typed,
   replacing the same name, the limit, no relay) – Access.Tests 110/110, Desk.Tests 92/92 green.

Not changed: library, screen socket, `/app/api/me`.

**App side (MatKit `MatClient`, base `{server}/app/api`):**
- Recognise a Matgate: `GET {server}/health` must return `app == "matgate"`.
- Sign in: `DeviceSignIn.start(client: "matgate-ios", deviceName: UIDevice.current.name)`, then SafariView, then `waitForToken`.
- Then `GET me`.
- Library: `GET library` with `If-None-Match` (304 keeps the cache). Refreshed at start, on foreground (at most once a minute), on pull-to-refresh, and every 5 min while active.
- `POST logout`. A 401 anywhere means signed out and the token is deleted.
- Only https in Release, except LAN/`.local`/private-IP hosts, which show a "unverschlüsselt" warning.

**Screen session (`MatgateScreenBackend`).**
- Connect: `wss://{server}/app/api/screen/{id}?quality=&resolution=auto&fitWidth=W&fitHeight=H`. Quality defaults to `low` when `NWPath.isExpensive`.
- Errors before the upgrade: 401 signed out, 404 gone or no right, 429 busy, 502 host unreachable.
- Framing: `[UInt32 BE headerLen][UTF-8 {"kind":"evt","op":…,"data":{…}}][payload]`, encoded with MatKit `JSONValue`. Text frames are ignored.
- Inbound:
  - `screen.tiles`: reallocate from `screenWidth/Height` even before `screen.ready`; `uncompress()` with libz (RFC 1950) into exactly w·h·4 bytes; blit; markDirty; **send `screen.ack {seq}` immediately** from the decode queue.
  - `screen.ready` (watchOnly), `screen.monitor`, `screen.cursor` (rgba or default), `screen.pointer`.
  - `screen.auth`: credential sheet, answered with `screen.auth {username,password,domain}` or `{cancel:true}`. **Never stored.**
  - `screen.clip {kind:"text"}`, `screen.status`, `screen.stats`.
  - `screen.error`, `screen.ended` (`reason:"taken"` → no reconnect).
- Outbound:
  - `screen.input` (`RemoteInput` written as `{"t":"m|b|w|k|u|r",…}`; integers as written by the browser; both key halves s/e and ks/ag).
  - `screen.config {resolution:"auto",fitWidth,fitHeight}` (debounced 400 ms) or `{quality}`.
  - `screen.key {}` after resume, `screen.sas {}`, `screen.clip.set {kind:"text",paste:true}` + UTF-8.
- To end a session, close the socket (`screen.close` is not in the allow-list).
- Watch-only: the input UI is hidden.
- Audio: off this round.

Every Matgate RDP/VNC item, with or without a stored login, opens through the screen socket. Other protocols are listed greyed out ("in MatGate noch nicht").

---

## 6. Rendering

- **View.** `RenderView: UIView` with a `CAMetalLayer`. One `bgra8Unorm` texture per session, recreated when `generation` changes.
- **Draw loop.**
  - A `CADisplayLink` with `preferredFrameRateRange(30, 60, 120)`; 120 only with "fast".
  - A tick draws only when there are dirty rects or the transform changed. Then it takes the dirty rects, uploads each with `texture.replace(region:…, withBytes:, bytesPerRow: stride)` under `withLockedPixels`, and draws one quad.
  - The shader forces alpha to 1.
  - Sampling: linear below zoom 2, nearest at zoom 2 or more.
  - The display link pauses when the scene is not foreground-active.
- **`ViewTransform`** (MatRemoteCore, pure, tested on the host):
  - aspect-fit and centred;
  - zoom 1–5 anchored at the finger centre;
  - pan clamped;
  - `viewToRemote` / `remoteToView`;
  - `autoPan(keep:margin: 40)` against the visible rect from `keyboardLayoutGuide`.
- **Cursor.** A CALayer overlay holding a CGImage built from straight-alpha RGBA, anchor at the hotspot.
  - Touchpad mode: shown at the virtual cursor.
  - Direct mode: hidden.
  - With a mouse or trackpad: the system pointer is hidden (`UIPointerStyle.hidden()`) and the remote cursor is drawn at the hover point.
  - Server pointer moves (RDP pointer position, `screen.pointer {server:true}`) move it.
- **Reconnects.** The last frame stays on screen, frozen, under the reconnect overlay.
- **Headless verification.**
  - DEBUG `accessibilityValue` on the session view: `phase=live size=WxH frames=N nonblank=1`, where nonblank is computed from framebuffer variance.
  - `MATGATE_RENDER=cg` switches to a CGImage-backed `layer.contents` path in case Metal content is missing from simulator screenshots.
- **Memory.** On a memory warning, textures of hidden sessions are dropped and re-uploaded in full when shown again. Size is capped at 4096×2304.

---

## 7. Input

All of this sits in MatRemoteCore, without UIKit, with an injected clock; the numbers come from Matgate `AgentScreenPage.cs` L1190–1614.

**Touch (`TouchInterpreter`).** Default mode is touchpad when the shorter side is under 640 pt (phones) and direct otherwise (iPad). The mode toggle is persisted per connection.

| Gesture | Rule |
|---|---|
| Tap | down for less than holdMs (550 default; 400/850; clamped 300–1500) and not moved. Touchpad: click at the cursor. Direct: move, then click at the finger. |
| Move threshold | touchpad 6 pt, direct 8 pt |
| Touchpad move | relative; gain = remoteW / displayedW × (1 + min(2, \|d\|/15)); at most one move per display frame |
| Direct drag | left drag from the start point |
| Hold | holdMs → right click. Ring appears at 150 ms. `UIImpactFeedbackGenerator(.light)` when it fires. |
| Drag window | a touch within 600 ms of a tap starts a left drag (direct: within 80 pt). Button goes down after 100 ms or on move/lift. No right click in the window. |
| Two fingers "moved" | distance change > 12 pt or centre move > 8 pt |
| Pinch | distance change > 30 pt, or already zoomed → zoom 1–5 plus pan |
| Two-finger scroll | dy = round(centreΔy × 4), natural direction; direct mode moves the pointer to the centre first |
| Two-finger tap | < 400 ms, not moved → right click |
| Three-finger tap | < 600 ms, each finger < 14 pt → toolbar and key bar |

Right-click style (both/two/long) and the hold ring are local settings.

**Soft keyboard.** `SessionInputView: UIView, UIKeyInput, UITextInputTraits`. Autocorrection, spell checking, smart quotes/dashes/insert and autocapitalisation are all off.
- `insertText` → `.text`; "\n" → an Enter tap (0x1C, keysym 0xFF0D).
- `deleteBackward` → a Backspace tap (0x0E, 0xFF08).
- While a sticky Ctrl, Alt or Win is held, text goes out as layout scancodes.
- Dictation is not supported.

**Key bar.** The `inputAccessoryView`, which stays as a floating mini bar when a hardware keyboard is attached. Defaults from `KeyBar.Defaults()`:
- Esc, Tab, Ctrl (sticky), Alt (sticky), Win (E0 0x5B, 0xFFEB), Del (E0 0x53);
- arrows (E0 0x48/0x50/0x4B/0x4D);
- Ctrl+C, Ctrl+V, Ctrl+Alt+Del (`secureAttention`);
- a second page with F1–F12 (0x3B–0x44, 0x57, 0x58; keysyms 0xFFBE+n−1), Home/End/PgUp/PgDn, PrintScreen, Menu, AltGr;
- **Einfügen** as a `UIPasteControl`, keyboard hide, pointer-mode toggle, zoom reset.
Sticky modifiers drop after the next key or text. Layout: one scrolling row on iPhone, two rows on iPad.

**Hardware keyboard.**
- `pressesBegan/Ended/Cancelled` → `UIKey.keyCode` (HID usage) → `KeyTables.hid` → (set-1 scancode, E0, keysym).
- `keys.json` is generated by `scripts/gen-keys.mjs` from Matgate's `SCAN`/`EXTENDED`/`KEYSYM` tables through the standard USB-HID↔DOM-code map. A parity test keeps it in line with the JS tables and ThixGate `KeyMap.cs`.
- Printable keysyms come from `UIKey.characters`.
- When Option (without Ctrl/Cmd) produces a printable character that differs from the unmodified key, send `.text` instead (German Mac layouts, e.g. Option-L = @).
- Cmd → Ctrl by default; a setting switches it to Win.
- `.releaseAll` on resign-active, scene background and focus loss.
- Cmd+Tab, Cmd+Space and Globe stay with the system.

**Mouse and trackpad** (`UIApplicationSupportsIndirectInputEvents = YES`):
- `UIHoverGestureRecognizer` gives absolute moves, coalesced per frame.
- `.indirectPointer` touches give buttons from `buttonMask` (primary → 0, secondary → 2, button 3 → middle).
- Scroll: `UIPanGestureRecognizer(allowedScrollTypesMask: .all)` with `allowedTouchTypes = []`; Δ × 1.2, accumulated.
- Trackpad pinch zooms the view.
- Pointer lock is deferred.

**Clipboard (text).**
- Remote → device: `UIPasteboard.general.setItems(…, options: [.localOnly: true])`. "Universal Clipboard erlauben" is a setting. Writing never prompts.
- Device → remote: only on explicit actions, never a programmatic read. Either the `UIPasteControl` or the `paste(_:)` responder (hardware Cmd+V) → `setClipboard(text, paste: true)`:
  - RDP: cliprdr plus Ctrl+V.
  - VNC: cut text plus Ctrl+V.
  - Matgate: `screen.clip.set`.

---

## 8. Sessions and iPad

- **`SessionManager`** (@MainActor @Observable, app-wide; outlives scenes):
  - Holds `[SessionID: SessionModel]`. `SessionID` is `local:<uuid>` or `matgate:<account>:<conn>`.
  - One session per connection; opening it again focuses it.
  - Soft caps of 4 sessions (iPhone) and 8 (iPad), with a warning above that.
- **iPhone.** `fullScreenCover`, full screen (`statusBarHidden`, `persistentSystemOverlays(.hidden)`). The auto-hiding toolbar has switch, keyboard, mode, quality, resolution, "Zur Bibliothek" (the session keeps running) and "Trennen". Portrait and landscape.
- **iPad.**
  - `NavigationSplitView`. Sidebar sections: "Offene Sitzungen", "Favoriten", "Auf diesem Gerät" (folder tree), one section per Matgate account.
  - The detail column shows a tab strip above the active session.
  - "In neuem Fenster öffnen" → `openWindow(id: "session", value: SessionID)` on `WindowGroup(id: "session", for: SessionID.self)`, with `UIApplicationSupportsMultipleScenes = YES`. This gives real Stage Manager and Split View windows.
  - External display: Stage Manager's extended display lets windows be dragged there for free. A dedicated `UIWindowSceneSessionRoleExternalDisplayNonInteractive` scene is deferred.
  - Views only attach to the manager, so moving a session between tab and window keeps it alive.
- **Resolution** (per connection):
  - "Gerät" (default): view points, even, clamped 640×400…4096×2304.
  - "Gerät (Retina)": pixels, capped, RDP `DesktopScaleFactor` = scale×100 (100–300), `DeviceScaleFactor` 180.
  - Presets, and "Nativ".
  - On rotation or window resize, debounce 400 ms, then RDP disp, VNC SetDesktopSize or `screen.config`. Letterbox if the server cannot resize.
- **Background.**
  - `beginBackgroundTask` (⚠ about 30 s), `.releaseAll`, rendering paused.
  - On expiry: close and mark `suspended` (`backgroundExpired`).
  - On foreground:
    - RDP: `mg_rdp_reconnect` with the ARC cookie (as upstream iOS commit cf48798e does), falling back to a full connect with the keychain password.
    - VNC: reconnect.
    - Matgate: a new socket plus `screen.key`.
- **Network.** `NWPathMonitor`. When a path change or an IO error hits a live session → `reconnecting` overlay, backoff 1/2/4/8/15 s, give up after 60 s with "Neu verbinden". No retry after `taken`, an auth failure, a certificate rejection or a user close. A Matgate 401 signs the account out.

---

## 9. Data model and keychain

- **`library.json`** in the app group (`group.info.schmoldt.matgate/MatGate/`), ThixGate-compatible `LibraryData`:
  - `RemoteFolder {id, name, parentId?, createDate, updateDate}`.
  - `RemoteConnection {id, name, protocol "Rdp"|"Vnc" (other ThixGate cases decode and are kept, shown as unsupported), host, port (0 = 3389/5900), folderId?, credentialId?, userName, domain, notes ≤4000, tags, isFavorite, quality, resolution, ignoreCertificate (new: false; imported items keep theirs), keyboardLayout UInt32 = 0x407, playSound, via, matgateAccountId?, matgateConnectionId?, sessionOnMatgate, lastUsed?, createDate, updateDate}`.
  - MatGate additions: `pointerMode?`, `cmdKey`, `gfxVideo`.
  - Unknown keys survive in a `[String: JSONValue]` side-bag; `credentials`, `tombstones` and `sync` are preserved.
  - `LibraryStore` actor: atomic writes; German validation messages per ThixGate `normalize()`.
- **`accounts.json`:** `MatgateAccount {id, name, serverUrl, userName, displayName, deviceId?, lastVersion, lastChecked, libraryRevision, libraryFetched}`. Library cache in `matgate/<id>.json`. Tree as in ThixGate; Matgate folder id = `SHA256("{accountId:N}/{path.lower}")[0..16]`.
- **`known-hosts.json`:** host:port → sha256.
- **Keychain** (MatKit `KeychainStore(service:accessGroup:"group.info.schmoldt.matgate", accessible: .afterFirstUnlockThisDeviceOnly)`; the `accessible` parameter is a new MatKit option):
  - `info.schmoldt.matgate.vault`, account `conn:<uuid>`: local passwords, saved only through "Passwort speichern".
  - `info.schmoldt.matgate.matgate`, account `<accountId>`: `mgd_` tokens.
  - Never in JSON, UserDefaults, logs or screenshots. Matgate `screen.auth` answers are never stored.
- **First start.** `WelcomeView` with "Auf diesem Gerät starten" (empty library, no account) and "Mit Matgate anmelden".
- **Settings.** First section `MatAppHeader(logo: Image("Logo"), name: "MatGate", lines: [version])`, then Matgate accounts, Touch, Tastatur, Zwischenablage, Zertifikate (manage known hosts), Lizenzen.

---

## 10. Licences, App Store, security

- **Notices** (`THIRD_PARTY_NOTICES.md` plus Settings → Lizenzen):
  - FreeRDP (Apache-2.0 plus NOTICE if present);
  - OpenSSL 3.5 (Apache-2.0);
  - RoyalVNCKit (MIT);
  - CryptoSwift (its own licence, which requires attribution);
  - d3des (Outerbridge, public domain);
  - code ported from Mat.Remote (MIT);
  - any copied iFreeRDP file (MPL-2.0; the source is public in the repo).
  - **MatMobile needs a LICENSE before the first upload** (user decision; MIT suggested).
- **Codecs.** No OpenH264, no FFmpeg, no runtime code download (2.5.2). VideoToolbox only.
- **Export compliance.** `ITSAppUsesNonExemptEncryption = YES`. The user answers the App Store Connect questionnaire once: standard algorithms, Cat. 5 Part 2 mass market, and the France question. Builds show "Missing Compliance" until it is answered. ⚠ Whether an `ITSEncryptionExportComplianceCode` can then be added to Info.plist to automate later builds is to be checked after the first answer.
- **App Review 4.2.7.** A generic remote-desktop client is fine. External TestFlight and App Review need a demo path: a Release-visible "Demo-Sitzung" (DemoBackend) is planned for round 2.
- **Security baseline.** TOFU with a blocking warning on change, ThisDeviceOnly keychain, screen-socket-only Matgate access, no relay right for `matgate-ios` tokens, device-flow anti-phishing, engine logging pinned, and FreeRDP/OpenSSL bumps checked monthly with the live tests as the gate.
- **Info.plist:** `NSLocalNetworkUsageDescription`, `NSAppTransportSecurity.NSAllowsLocalNetworking` (⚠ ATS for IP literals is documented as exempt, but forum reports conflict; test early, and note that NW sockets bypass ATS), `UIApplicationSupportsIndirectInputEvents`, `UIApplicationSupportsMultipleScenes`, both orientation lists, `TARGETED_DEVICE_FAMILY 1,2`.
- **`PrivacyInfo.xcprivacy`:** UserDefaults CA92.1, FileTimestamp C617.1, SystemBootTime 35F9.1. Audit the static libraries with `nm -u` (`stat*`, `mach_absolute_time`, `statfs`) and add DiskSpace E174.1 if needed.

---

## 11. Build steps, in order, with verification

Lanes run in parallel and each has an adversarial reviewer. Every check runs headless over `ssh mac-mini` (`MAC_DIR=Development/MatMobile-matgate`).

| # | Step | Verification |
|---|---|---|
| 0 | Commit the `MatRemoteCore` protocol and the `DemoBackend` first, so the lanes can work against it | `swift test` green on the host |
| 1 | **Infra.** `~/matgate-mobile-test/docker-compose.yml` on ve-docker-2 with `desktop` (built from Matgate `tests/desktop`; `/dev/fuse`, SYS_ADMIN, apparmor unconfined, mem_limit 900m) and `matgate` (branch image; `MATGATE_GUACAMOLE=off`, admin admin@example.com/Start12345, mem_limit 512m). Ports on 10.10.238.204: 14850 Matgate, 14851 xrdp, 14852 shadow-NLA, 14853 TigerVNC. Create the "MatGate iPhone 18 Pro Max" and "MatGate iPad Pro 13 (M5)" simulators and record their UDIDs in CLAUDE.md. | `nc -z` 14850–14853 from the Mac; `curl :14850/health` gives `app:"matgate"` |
| 2 | **Gate G1, engine binary.** CMake 4.5.1 into `~/opt` (SHA-256 checked), `scripts/freerdp/build.sh` for 3 slices | Script exit 0; `lipo` / `vtool` minos / `nm`; cache shows `WITH_GFX_H264=ON`; host `LinkTests` returns "3.34.2"; size recorded in BUILDINFO; build tree deleted. **If this fails, stop and report** (fallback: the Swift RDP port from ship-and-layer behind the same `ScreenBackend`). |
| 3 | **Matgate PR** (section 5) | `dotnet test` and CI green; branch image published; throwaway switched to it; `curl` start → poll gives 428; `scripts/matgate-test-token.mjs` (cookie login → `/app/device` allow → poll) prints a token |
| 4 | **RoyalVNC fork and VNC backend** | `swift test` (host): SetDesktopSize encoding, no pasteboard access (grep test). Live against :14853 (`MATGATE_LIVE_VNC`, pw demo-pw1): auth, non-uniform frame, key and pointer, SetDesktopSize 1280×800 confirmed, cut text both ways. |
| 5 | **RDP shim and backend** | Live on the host against :14851 (TLS) and :14852 (NLA), user demo/demo-only-pw: certificate callback with a fingerprint; first frame >5 % non-background within 15 s; input survives 10 s; disp resize to 1024×768 gives `resized`; a wrong password calls `credentials`; negotiated codec logged; clean close. |
| 6 | **Matgate screen backend and REST** | Host unit tests: wire round-trip, pre-ready tiles, ack per tile, TileDecoder against .NET `ZLibStream` fixtures, library decode, ETag 304 / 401. Live: library lists the seeded items; one RDP and one VNC session via `screen.auth`; acks flow 10 s without a 3 s reset; `screen.config` gives `screen.monitor`. |
| 7 | **App scaffold.** `project.matgate.yml`, `build.sh` / `mac.sh` (`MATGATE_`) / `testflight.sh` (hooks `MATGATE_(RESET\|KEEP\|SERVER\|TOKEN\|NO_BROWSER\|APPEARANCE\|NARROW\|RENDER\|DEMO\|LIVE_[A-Z_]+)`), check-strings folder `Session`, resources (AppIcon from Matgate's mark, Logo, MatTheme `gate`), model, stores, tree, sign-in, views | `APP=MatGate SIM_UDID=… scripts/mac.sh test`: LibraryTests (ThixGate fixture round-trip), TreeTests (folder-id hash), KeychainTests, MatgateAPITests (URLProtocol stub for the device flow). Plus `node scripts/check-strings.mjs Apps/MatGate`. |
| 8 | **Session UI.** Renderer, input layer, key bar, SessionManager, scenes, reconnect | Host: TouchInterpreter vectors from `touch-pointer.js` / `pan-and-zoom.js`; key-table parity; ViewTransform; reconnect policy with a fake clock. UI tests: Demo session `frames>0 nonblank=1`; live local RDP, local VNC and Matgate sessions in the simulator (`MATGATE_LIVE_*`); typing changes frames; rotation triggers a resize; home then reactivate gives reconnect then live. |
| 9 | **Tours** | `ScreenshotTests` (welcome, library with `MATGATE_DEMO` invented hosts, form, Demo session with key bar, Matgate library stub, settings) and `IPadScreenshotTests` (sidebar + session, second window, across/upright, light/dark, narrow). No addresses visible. `ipad-shots.sh matgate`, `docs/images/matgate/*`. |
| 10 | **Docs and release** | CLAUDE.md MatGate section (UDIDs, hooks, engine build), README, RELEASE.md, notices. `APP=MatGate scripts/build.sh archive`: hooks absent, PrivacyInfo present, CFBundleVersion consistent, encryption key YES, size recorded. Then `pgrep -fl testflight` empty, then TestFlight upload. |

---

## 12. Deferred

- **Matgate relay.** Needs `TCPConnect` / `ConnectLayer` and the RoyalVNC transport patch, lifting the relay refusal, and device-held credentials.
- **Matgate app-session resume** on the server.
- **VNC security.** VeNCrypt/X509 with verification, or a switch to a Swift port of Mat.Remote/Vnc.
- **RDP enterprise.** RD Gateway UI, Kerberos/Entra, smartcard, drives, microphone, multi-monitor.
- **Clipboard and audio.** Image/file clipboard; audio (RDP rdpsnd and Matgate PCM) default-on with live tests.
- **iPad extras.** External-display scene, pointer lock, Bonjour discovery.
- **Input.** Dictation through UITextInput diffing.
- **Library features.** Matgate write-back and "Übernehmen", ThixCloud `gate` sync, `.rdp` / `.thixgate.json` import.
- **Server-synced settings.** Touch settings and key bar from Matgate.
- **Other protocols.** SSH and file protocols.
- **Release plumbing.** CI build of MatGate (xcframework as a release asset, which needs the user's OK); the App Review demo mode.

---

## 13. Risks and open decisions

**Decisions for the user**
- **D1.** User-local CMake in `~/opt` on the shared Mac mini, plus about 3 GB of temporary build space (33 GB free).
- **D2.** Apple prerequisites: App ID `info.schmoldt.matgate`, app group, the App Store Connect record, and the export-compliance answer (YES).
- **D3.** The `/app/api/device/*` prefix needs an exception note in APPS.md.
- **D4.** Merging and deploying the Matgate branch. Until then, testers can only sign in against the throwaway or branch image.
- **D5.** A LICENSE for MatMobile.
- **D6.** One NLA smoke test against pc-terminal (real account) before external testing.

**Risks**
1. **No real Windows target.** xrdp and shadow prove TLS/NLA, not licensing or AVC444. FreeRDP minimises this risk.
2. **New VideoToolbox decoder** (3.34.0, Nov 2026). Mitigation: the per-connection off switch. The test targets may not negotiate H.264 (⚠), so the H.264 path may stay unexercised this round.
3. **FreeRDP/OpenSSL CVE cadence.** Monthly bump routine.
4. **Build-script drift** in CMake options. Guarded by the unused-variable and cache checks.
5. **RoyalVNC is archived.** We own the fork, and the CryptoSwift pin is needed. Fallback: a Swift port of Mat.Remote/Vnc.
6. **Behaviour drift from Matgate's engine** (different VNC security ranking, no VeNCrypt). Accepted for this round.
7. **Headless simulator.** Metal capture and the ATS rules for IP literals (⚠). Covered by FrameProbe, the CG fallback and NW-based sockets.
8. **Memory with several sessions** (FreeRDP GDI and GFX surfaces). Covered by the caps; to be measured.
9. **Shared infrastructure.** ve-docker-2 has about 2.2 GB of free RAM; the Mac mini is shared (one TestFlight at a time); production on ve-docker-1 and Docker Desktop on pc-terminal are not touched.
10. **Device-code phishing.** Mitigated by the wording, start IP and time on the page, full sign-in with TOTP, single use, 10-minute lifetime and revocable devices.
11. **Matgate screen bandwidth on cellular.** `quality=low` on expensive paths; H.264 for apps is a Matgate stage-5 item.

Key verified sources: `gh api` on FreeRDP@3.34.2 (`libfreerdp/codec/h264_videotoolbox.m`, `cmake/ConfigOptionsVideoToolbox.cmake`, CMakeLists.txt:477, `client/iOS/FreeRDP/ios_freerdp.m` MPL header, `include/freerdp/transport_io.h`, `gdi.h`); openssl releases plus `15-ios.conf`@3.5.10; royalapplications/royalvnc (archived, MIT, `Package.swift`, `VNCClipboard.Monitor.swift`, allocator API); XcodeGen ProjectSpec `include.enable`; PyPI and Kitware CMake 4.5.1; MatMobile `Apps/MatDo/Shared/Account.swift:11`. ATS forum threads: https://developer.apple.com/forums/thread/66417, https://developer.apple.com/forums/thread/747421. Research report: C:/Users/Matthias/AppData/Local/Claude-Data/claude_pzs8sxrjxfjjc/side-session-notes/local_fde223a7-22e3-4837-b024-dc0754a70d77/matgate-ios/understand.md