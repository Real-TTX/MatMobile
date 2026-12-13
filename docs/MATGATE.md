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
| Matgate device sign-in (`/app/api/device/start`, `/poll`, page `/app/device`) | **live**: Matgate 0.74.0 (PR Real-TTX/MatGate#21, tag `v0.74.0`), rolled out on matgate.schmoldt.it 11.12.2026 (user: "Ja, mergen"); the throwaway Matgate runs the branch image (`0.74.0-ci.714`) |
| Throwaway targets | **Removed 11.12.2026** (user: "Räum den Matgate-Teststack auf"; containers, volumes, images and the folder). To build it again: a compose project `matgate-mobile-test` on ve-docker-2 with `ghcr.io/real-ttx/matgate:latest` (0.74.0+ has the device sign-in) on `10.10.238.204:14850` → 8080 and Matgate's test desktop (Matgate `tests/desktop`, its Dockerfile) as the service `desktop` with 3389 → `:14851`, 3390 → `:14852`, 5901 → `:14853`; then `node scripts/matgate-test-token.mjs http://10.10.238.204:14850 --seed`. As it was – ve-docker-2 `~/matgate-mobile-test`: Matgate `10.10.238.204:14850` (admin@example.com / Start12345; connections "Test RDP", "Test RDP NLA", "Test VNC", "Test RDP ohne Passwort" in the folder "Labor", made by `node scripts/matgate-test-token.mjs <server> --seed`), xrdp `:14851` (TLS, no NLA), FreeRDP shadow with NLA `:14852` (demo / demo-only-pw), TigerVNC `:14853` (password demo-pw1; it locks an address out after 5 wrong logins) – Matgate's own test desktop |
| `MatRemoteCore` (step 0, 2) | **built**: the contract, `Framebuffer`, `Wire`, `ByteStream`, zlib; the transport (`NetworkTransport` + `StartTLSFramer`, the gate of step 2 passed live against xrdp and the NLA server – section 2); `KeyTables`, `KeyBar`, `TouchInterpreter`, `ViewTransform`, `ReconnectPolicy`, `DemoBackend` |
| `MatRDP` (step 4) | **ported, tests green**: Security (NTLM, CredSSP, live NLA sign-in against :14852), Graphics, Orders, Channels; the core (`RdpClient` + `+Connection`/`+Session`/`+Input`, `RdpOptions`, `RdpErrorInfo`, `RdpBackend`) **built**, live against xrdp :14851 and the NLA server :14852 (picture, pointer, a right click opens the menu, keys and text typed, DisplayControl resize, clipboard both ways, a wrong password asked again, a refused certificate, quality "fast" at 16 bits; `LiveRdpTests`, `RdpSessionEndTests`). Open: the FreeRDP shadow server's 32-bit planar picture comes out in vertical stripes – Matgate's C# engine shows the same, cause not found; sound, server redirection, several monitors not tried live; the ARC reconnect cookie not used (a reconnect is a full sign-in) |
| `MatVNC` (step 5) | **built**: the whole of `Mat.Remote/Vnc` + `VncBackend`, live against :14853 (picture, keys, clipboard both ways, SetDesktopSize) |
| `MatgateScreen` (step 6) | **built**: the screen socket, live against the throwaway ("Test RDP" picture and input, "Test RDP ohne Passwort" asks once) |
| App (step 7) | **built**: library, tree, accounts, sign-in, views; the device sign-in **live** against the throwaway (`MatgateSignInTests`, `LiveMatgateAPITests`, 11.12.2026) |
| Session (step 8) | **built**: `SessionModel` (credentials, trust on first use, reconnect, background), `RenderView` (Metal, CoreGraphics fallback), touch/keyboard/mouse input, the key bar, iPad tabs and windows; UI tests live against TigerVNC, xrdp and Matgate ("Test VNC", "Test RDP"). Not checked by a test or on a device yet: a hardware keyboard, mouse and trackpad, ⌘V, a session in a second window, the CoreGraphics path |
| SSH (section 16) | **built** on `feature/matgate-ssh` (11.12.2026): `MatSSH` (SwiftNIO SSH: host key on first use, password, Ed25519/ECDSA keys with passphrases, PTY, resize) and the terminal (SwiftTerm, key bar, phone and iPad); live against the throwaway SSH server :14854. **SSH through Matgate** (D7, user 11.12.2026 "SSH über Matgate auch einbauen"): built on `feature/matgate-ssh-via-matgate` with Matgate's `/app/api/ssh/{id}/terminal` (Matgate branch `feature/app-ssh`, 0.75.0) – section 16 |

---

## 1. Decision summary

| Area | Choice | Why | Rejected alternatives |
|---|---|---|---|
| Local RDP | **Our own engine: a Swift port of Matgate's `Mat.Remote/Rdp`** (MIT, the same owner) in `Packages/MatRemote` (`MatRDP`) – decided by the user 11.12.2026 ("rdp selbst implementieren ist die bessere wahl – als wir das bei matgate gemacht haben – seitdem ist die verbindung viel schneller und stabiler") | The same engine as Matgate and ThixGate: what is fixed in one is fixed the same way in the others; proven faster and steadier than Guacamole/FreeRDP in Matgate; no C toolchain, no OpenSSL, nothing to cross-compile; Matgate's unit tests are the test vectors | FreeRDP 3.34 xcframework (the panel's first choice: NLA, GFX/H.264, licensing – but a C dependency with its own CVE cadence and a cross-built OpenSSL); .NET NativeAOT of Mat.Remote (experimental on iOS) |
| TLS | **Network.framework**: TCP with `NWProtocolTLS` above a small **STARTTLS framer** (`NWProtocolFramer` below TLS: the plaintext part – RDP's X.224, VNC's VeNCrypt choice – goes through the framer, then it marks itself ready and TLS starts on the same connection); the certificate from `sec_protocol_options_set_verify_block` (SHA-256, trust on first use, the public key for CredSSP) | The system's TLS (1.2/1.3): no TLS library in the app; works the same on macOS for `swift test` | SecureTransport over our own stream (deprecated, TLS 1.2 only – the fallback if the framer fails the first gate); swift-nio-ssl (BoringSSL in the app) |
| Local VNC | **Our own engine too: a Swift port of `Mat.Remote/Vnc`** (`MatVNC`): RFB 3.3–3.8, None, VNC auth, Apple Remote Desktop, **VeNCrypt** (Plain, X509None/Vnc/Plain – only with the certificate checked), Tight, ZRLE, Hextile, RRE, CopyRect, Raw, cursor, DesktopSize/ExtendedDesktopSize/SetDesktopSize, continuous updates, fence, extended clipboard | One family as for RDP (the user's reasoning applies the same); VeNCrypt like Matgate's browser; no archived dependency | RoyalVNCKit fork (MIT, archived, no VeNCrypt, polls the pasteboard); LibVNCClient (GPL) |
| Via Matgate | **Screen socket `/app/api/screen/{id}` only** | Credentials stay on Matgate. Works for ReadOnly and through tunnels. `screen.auth` covers connections with no stored login. | Relay this round: it puts the login on the device and is not needed for done. Deferred behind seams. |
| WebSocket transport | **Network.framework `NWProtocolWebSocket`** with `setAdditionalHeaders` (Bearer) and `maximumMessageSize = 64 MiB` | Header is under our control, not subject to ATS, runs on macOS for host tests | `URLSessionWebSocketTask`: Authorization is a header URLSession reserves (⚠ works in practice, not guaranteed) |
| Sign-in | Device flow added to Matgate: `/app/api/device/start` and `/device/poll`; MatKit `DeviceSignIn` unchanged | Same pattern as the other Mat apps; iOS cannot receive loopback PKCE callbacks | PKCE plus an in-app NWListener (fragile) |
| Rendering | One BGRX `Framebuffer` per session, Metal `CAMetalLayer`, dirty-rect `replace(region:)`, CG fallback in DEBUG | Proven path, headless-testable | IOSurface zero-copy texture: optional later optimisation |
| Engine/test packaging | SPM package `Packages/MatRemote` (`MatRemoteCore`, `MatRDP`, `MatVNC`, `MatgateScreen`; no UIKit) | `swift test` on the Mac host (`scripts/mac-package.sh`) with Matgate's unit tests ported as vectors and live tests against the ve-docker-2 targets – no simulator needed | Everything in the app target |
| Certificates | Verification on by default: TOFU with SHA-256 per host:port, **blocking** warning when it changes | TLS-only RDP sends the password inside TLS | Display-only fingerprint (one-engine), always-accept (ship-and-layer) |
| Export compliance | `ITSAppUsesNonExemptEncryption = NO` | TLS is the operating system's; the app's own cryptography (NTLM's MD4/RC4/HMAC-MD5, VNC's DES challenge, ARD's Diffie-Hellman/AES) serves authentication only, which the exemptions cover | `YES` (needed with a bundled TLS library – there is none now) |
| Mac mini | Nothing new: Xcode's Swift only | – | CMake for FreeRDP |

**Notes on the decisions.**
- The panel ranked FreeRDP first for compatibility with real Windows (GFX/H.264, licensing). The user chose our own engine from Matgate's experience;
  the gaps that follow from it are known and listed under Deferred (RDPGFX/H.264, licence exchange with RDS, RD Gateway, Kerberos, bulk compression).
  Matgate's engine is tested against xrdp, a FreeRDP server with NLA and TigerVNC – not yet against a real Windows: the first Windows test is a
  decision of the user (D6).
- Dictation is not offered with plain `UIKeyInput`; Cmd+Tab, Cmd+Space and Globe stay with the system.
- The keychain access group is the plain `group.info.schmoldt.matgate` (as MatDo's), no Team-ID prefix.

---

## 2. Architecture

```
Packages/
  MatKit/                       (+ MatTheme.gate/gateText)
  MatRemote/                    Package.swift: iOS 17, macOS 14; no UIKit
    Sources/CZlib/              the system's zlib (libz)
    Sources/MatRemoteCore/      ScreenBackend.swift (the contract), Framebuffer, Wire (WireReader/WireWriter), ByteStream, Zlib (Inflater),
                                NetworkTransport + StartTLSFramer, KeyTables(+HID), TouchInterpreter, ViewTransform, ReconnectPolicy, DemoBackend
    Sources/MatRDP/             port of Mat.Remote/Rdp: Security/ (NTLM, MD4, RC4, CredSSP, TSRequest DER), RdpClient (+Connection, +Session,
                                +Input), Graphics/, Orders/, Channels/ (static + dynamic, cliprdr, DisplayControl, rdpsnd, rdpdr), RdpBackend
    Sources/MatVNC/             port of Mat.Remote/Vnc: VncClient (+Handshake, +Messages, +Input), VncSecurity, VncDes, ARD (Diffie-Hellman with
                                a small big-integer modpow), Decoders/, VncClipboard, VncBackend
    Sources/MatgateScreen/      ScreenWire, WebSocketChannel (NWConnection + NWProtocolWebSocket), TileDecoder, MatgateScreenBackend
    Tests/…                     Matgate's unit tests ported (Security, Graphics, Orders, Channels, Vnc) + env-gated Live* tests
Apps/MatGate/
  App/      MatGateApp, scenes, Views/{Welcome,Library,Sidebar,ConnectionForm,Settings,SignIn,Licences}
  Session/  SessionManager, SessionModel, SessionScreen, RenderView/Renderer/Shaders.metal, SessionInputView, KeyBarView, CertificateSheet,
            CredentialSheet
  Shared/   Library, LibraryStore, LibraryTree, MatgateAccount, MatgateAPI, KnownHosts, KeyboardLayoutId
  Resources/, Tests/, UITests/
scripts/mac-package.sh          swift build/test of a package on the Mac (MAC_PKG_DIR per lane, MATGATE_* go along)
```

**The contract** is `Packages/MatRemote/Sources/MatRemoteCore/ScreenBackend.swift` (Matgate's `IScreenHost`/`IScreenBackend` in Swift):
`ScreenBackend` (`connect(host:)`, `run() -> EndReason`, `send(RemoteInput)`, `resize(to:)`, `setClipboard(_:paste:)`, `secureAttention()`,
`requestFullUpdate()`, `setQuality(_:)`, `close()`, a `Framebuffer`), `ScreenHost` (`credentials(_:)`, `trust(_:)`, `event(_:)`), `RemoteInput` (the
browser's `t` = m/b/w/k/u/r: pointer in desktop pixels, one button event, wheel in Windows units, key = set-1 scancode + E0 + X11 keysym + AltGr,
text, release all), `BackendEvent`, `EndReason`, `ScreenError`. The `Framebuffer` is BGRX top-down; engines write under its lock and mark dirty
rectangles (≤ 16, else one around them); the renderer takes them.

**Transports.** `NetworkTransport.connect(host:port:timeout:tls:)` → a `StartTLSStream`: TCP through `NWConnection`; with `tls:` the stack is
TLS above `StartTLSFramer` – reads and writes go through the framer in plaintext until `startTLS()` marks it ready, then TLS runs on the same
connection (the system's TLS 1.2+, SNI = the host, the certificate to `TLSSettings.check`, the peer's SubjectPublicKey for CredSSP). VNC opens a
plain connection; when VeNCrypt with TLS is chosen it connects again with `tls:` and the framer replays the VeNCrypt prelude. Matgate: `NWConnection`
with `NWProtocolWebSocket` (`setAdditionalHeaders` Bearer, `maximumMessageSize` 64 MiB). REST: MatKit `MatClient`. Relay later: an RDP/VNC
`ByteStream` over the relay WebSocket (deferred).

**The STARTTLS framer as built** (`Sources/MatRemoteCore/StartTLSFramer.swift`, `NetworkTransport.swift`; the gate of step 2 passed, so the
SecureTransport fallback was never built). There is no C# to port here – Matgate uses `TcpClient` + `SslStream` – so every test is our own.
- **Stack** `[NWProtocolTLS, StartTLSFramer, TCP]`. Network.framework makes the framer itself through `init(framer:)`, without arguments of ours, so
  each connection gets its own `NWProtocolFramer.Options` carrying its `StartTLSLink` under `framer["info.schmoldt.matremote.starttls.link"]`; the
  instance reads it back through `NWProtocolFramer.Instance.options` (iOS 15.4 / macOS 12.3). One framer definition, one link per connection.
- **Before `startTLS()`:** `start` answers `.willMarkReady` (a TLS connection is never `.ready` before TLS); `handleInput` copies what arrives into the
  link's buffer, writes go out with `writeOutput` on the framer's queue. **`startTLS()`:** the framer switches to pass-through both ways and calls
  `markReady()`, then waits for the connection's `.ready`; from then on reads and writes are `connection.receive`/`send`.
- **Windows' own RDP certificate and TLS 1.3** (11.12.2026, "TLS failed: illegal parameter" against a Windows 11 26H2 PC, while Matgate reached
  it): the certificate Windows makes for RDP (`CN=<computer>`, self-signed, RSA) has the key usage "key encipherment, data encipherment" and no
  "digital signature". Windows speaks TLS 1.3 for RDP, where the server SIGNS with that key; the system's TLS (BoringSSL) holds the key usage to it and
  ends the handshake with errSSLIllegalParam (-9830) – before the verify block, so nobody was asked. OpenSSL (Matgate's .NET on Linux, ThixGate's
  FreeRDP) and Schannel (mstsc) do not look (the simulator logs BoringSSL's `KEY_USAGE_BIT_INCORRECT`). In TLS 1.2 Windows picks RSA key exchange
  for that certificate (`TLS_RSA_WITH_AES_256_GCM_SHA384`, 0x9d – it signs nothing, "key encipherment" is enough). So `RdpClient.openTransport`
  tries TLS 1.3 and, on ANY failure of the system's TLS itself (`ScreenError.tlsStatus` set, `NetworkTransport.isTLSHandshakeFailure` – not a
  certificate the check refused, not the network), connects again with `TLSSettings.maximumTLS12` (the X.224 negotiation anew, the certificate
  checked as always) and keeps `host:port` in `RdpClient.tls12Servers` for the app's lifetime (a reconnect goes with 1.2 at once). The first build
  (20261211.1406) tried again only on -9830 – the user still saw the error on the device (the Mac and the simulator got through), hence any code. The
  error names the code ("TLS failed: illegal parameter (-9830)") and, after the second try, "failed with TLS 1.2 too" – so a report says which build
  and which try it was. The TLS 1.2 try offers a list of its own (`NetworkTransport.tls12Suites`: ECDHE first, then RSA key exchange), not the
  system's default – a device whose default leaves RSA key exchange out would get an ECDHE suite signed with that key and -9830 again. A server whose
  certificate has the right key usage keeps TLS 1.3. Tests `RdpTLSFallbackTests`; end to end: `test7LiveRDP` with `MATGATE_LIVE_RDP_TLS` = such a
  Windows PC and an invented account (a LOCAL connection of the library: the certificate sheet, then Windows refusing the sign-in).
- **A bare computer name** (11.12.2026, "host unknown" for `pc-terminal` on the iPhone, while Microsoft's RDP client found it): the network's
  search domain was `Schmoldt.local` (from the router). iOS asks every `*.local` name only by multicast DNS, never the network's DNS server, so
  `pc-terminal.schmoldt.local` is never answered there (the Mac asks the server – the simulator and every test on the Mac found it). Windows 10/11
  and macOS answer `<name>.local` themselves. So `NetworkTransport.connect` tries a bare name (no dot, no colon, not only digits:
  `localName(for:)`) that the system could not resolve once more as `<name>.local`; the certificate, the known hosts and SNI keep the name
  given. Nobody answering that either (multicast DNS waits, it never says "no such name") ends as "The host's name is not known." – after the
  connect timeout. RDP and VNC alike. Tests `LocalNameTests`; checked against a name only multicast DNS knew (`dns-sd -P` on the Mac mini).
  On the user's iPhone neither "pc-terminal" nor "PC-Terminal.local" was found (11.12.2026, build 20261211.1925; the IP worked, Microsoft's RDP
  client found the name): the WLAN does not carry multicast DNS to the wired PC. So FIRST the network's DNS servers are asked directly
  (`UnicastDNS`, the C target `CResolv` over libresolv: `res_ninit` reads the system's servers and search domains, `res_nsearch` sends plain UDP to
  them – the router answers "pc-terminal.schmoldt.local", which iOS itself only asks by multicast), THEN "<name>.local". No entitlement needed.
  `NetworkTransport.systemLookup = false` (tests only) stands for the iPhone: `UnicastDNSTests` (live with `MATGATE_UNICAST_DNS_NAME`), checked on
  macOS and in the iOS 27.2 simulator (its libresolv: server 10.10.0.1 found, RDP to "pc-terminal" up to Windows' sign-in). Not known: whether
  `res_ninit` on a device returns the servers – the message says "no DNS server known" then.
  `.local` is also tried when the lookup of a bare name only hangs until the timeout. RDP's message then names it: "The host name could not be
  resolved (also tried: DNS server 10.10.0.1; pc-terminal.local)." – a report says which build it was (`RdpTLSFallbackTests.testAnUnknownBareNameSaysWhatWasTried`). What
  the simulator cannot show: it resolves with the Mac's resolver (`pc-terminal` via the search domain), so only a name DNS does not know imitates a
  device. The PC answers NetBIOS too (first with its Hyper-V/WSL addresses 172.x) and LLMNR – a query of our own for them would need Apple's multicast
  entitlement (`com.apple.developer.networking.multicast`, granted on request): not done.
- **TLS options:** SNI = the host, at least TLS 1.2 (`minimumTLS12`, default on; at most 1.2 with `maximumTLS12`, see above), no session resumption and no tickets (a resumed session would skip
  the verify block: no certificate for the check, no public key for CredSSP), and a verify block that evaluates the SecTrust (→ `systemTrusted`),
  parses the leaf (`Certificate`: SHA-256, subject, issuer, the subjectPublicKey BIT STRING = `TLSPeer.publicKey`, what CredSSP binds) and asks
  `TLSSettings.check` asynchronously – the handshake timeout pauses while a person decides. `check` always decides (trust on first use); the system's
  verdict is only reported. Keep-alive as Matgate's VNC socket (30 s idle, then every 10 s, 3 tries).
- **Errors:** a refused certificate `.certificate` (the stream is dead), a handshake failure or timeout `.network`, plaintext still unread at
  `startTLS()` `.protocolError`, `startTLS()` on a connection without `tls:` or twice `.other`; ports outside 1…65535 are refused; reads and writes
  after `close()` throw `StreamClosed`; a stream dropped without `close()` cancels its connection (`deinit`).
- **Limits:** no read may be pending while `startTLS()` is called (a plaintext read waiting then never returns – RDP and VNC read one step at a time
  in the handshake, so they are fine); a connection opened with `tls:` that never starts TLS stays on the slightly slower framer path, and its
  plaintext buffer has no backpressure (a flooding server could fill memory before TLS); `serverName` is sent as SNI even for an IP literal (RFC 6066
  does not allow it; xrdp and FreeRDP accept it); `SecTrustEvaluateWithError` may fetch intermediates over the network inside the handshake timeout.
- VNC opens plain and, for VeNCrypt's X509 types only, connects again with `tls:` and replays the prelude (version, type 19, VeNCrypt 0.2, the
  sub-type and its ack) in plaintext before `startTLS()` – plain VNC never depends on the framer.

---

## 3. Local RDP engine

A faithful port of `Mat.Remote/Rdp` (Matgate origin/main, v0.73.1; ~10k lines C# without drive redirection), file by file, keeping its names,
comments and behaviour; its unit tests (`tests/unit/Security.Tests`, `Graphics.Tests`, `Orders.Tests`, `Channels.Tests`, `Rdp.Tests`) ported as the
test vectors. What it is (from Matgate's engine):
- **X.224** with `Cookie: mstshash=`, RDP_NEG_REQ SSL|HYBRID|HYBRID_EX when credentials are given (else SSL); standard RDP security is refused.
- **TLS** on the same connection (the STARTTLS framer), certificate checked by the person (below); **NLA**: CredSSP v6 (server ≥ 5), NTLMv2 with its
  own MD4 and RC4 and CryptoKit's HMAC-MD5/MD5, the public key bound by SHA-256; HYBRID_EX's early user authorisation result.
- **MCS/GCC** (core, security, network, cluster; monitors not this round), licensing as Matgate (STATUS_VALID_CLIENT), the capabilities as Matgate
  (fast-path, bitmaps 32/16 bpp, the few orders, bitmap cache rev2, pointer cache, scancode + Unicode input, horizontal wheel), fast-path in/out.
- **Pictures**: interleaved RLE, planar, uncompressed bitmaps; orders DstBlt, PatBlt/OpaqueRect, ScrBlt, MemBlt, Mem3Blt, MultiOpaqueRect, glyphs;
  pointers (colour, large, cached) → `BackendEvent.cursor`.
- **Channels**: cliprdr (text both ways; pictures and files later), drdynvc with **DisplayControl** (live resize when the device turns or a window
  changes), rdpsnd (16-bit PCM; off by default this round), rdpdr (the empty device list so Windows sends sound; drives not on iOS).
- `RdpBackend`: Matgate's `RdpBackend.cs` – input (`t` m/b/w/k/u/r → mouse, wheel in steps of ±255, scancodes, Unicode or layout scancodes while
  Ctrl/Alt/Win are held), resize through DisplayControl (one request at a time, again after 3 s), Ctrl+Alt+Del, paste = clipboard + Ctrl+V, the
  logon failure asks for the credentials again, the quality "fast" asks for 16 bits.
- **Certificate** (trust on first use): `KnownHosts` (`known-hosts.json` in the app group: host:port → SHA-256). Unknown: a sheet with fingerprint,
  subject, issuer – "Vertrauen" / "Nur diesmal" / "Abbrechen"; changed: a blocking red warning, "Abbrechen" first. Connections imported with
  `ignoreCertificate` show the badge "Zertifikat nicht geprüft".

Deferred (what Matgate's engine does not do either): RDPGFX/H.264/RemoteFX, the licence exchange of an RDS farm, server redirection/brokers, RD
Gateway, Kerberos, bulk compression, auto-reconnect cookie, multi-monitor, drives, microphone.

---

## 4. Local VNC engine

A port of `Mat.Remote/Vnc` (2.7k lines C#, tests `tests/unit/Vnc.Tests` with its scripted server as vectors): RFB 3.3/3.7/3.8; security None, VNC
auth (DES, Matgate's `VncDes`), Apple Remote Desktop (Diffie-Hellman with a small big-integer `modpow`, MD5 → AES-128-ECB via CommonCrypto),
VeNCrypt 0.2 (Plain, X509None, X509Vnc, X509Plain) – the X509 ones only with the certificate checked as for RDP; the ranking as Matgate; at most three
logins. SetPixelFormat BGRX; encodings Tight (no JPEG, as Matgate), ZRLE, CopyRect, Hextile, RRE, Raw, cursor, DesktopSize, ExtendedDesktopSize,
LastRect, ContinuousUpdates, Fence, ExtendedClipboard; SetDesktopSize. `VncBackend` as Matgate's: keysyms, AltGr release, Ctrl+Alt+Del
(0xFFE3+0xFFE9+0xFFFF), paste = cut text + Ctrl+V, wheel as buttons 4–7 (at most 10 a step) – and one keysym per Unicode **scalar** (Matgate's
surrogate bug not ported). Unencrypted VNC (no VeNCrypt) shows the badge "unverschlüsselt" and the form says "nur im LAN/VPN".

Deferred: Tight JPEG/quality levels, TightPNG, QEMU extended key events, UltraVNC MS-Logon.

---

## 5. Matgate

**Changes to Matgate** (Matgate 0.74.0: branch `feature/app-device-signin`, merged by PR #21 and live since 11.12.2026; documented in Matgate `docs/thixgate-plan.md`, section "MatGate für iPhone und iPad"):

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
- Then `GET me` (`MatgateAccounts.signIn`): once Matgate gave the token the device is listed there, so the token is never dropped – `me` is tried
  again after 1 and 2 s, and when it still cannot be read the account is kept with the sign-in's `accountName` (Matgate's display name – never the user
  name; the one signed-out account of that server is reused, else a new one; the next library read fills in the person); only a 401 keeps nothing; an account that cannot be saved restores the keychain and signs the token out at Matgate.
- Library: `GET library` with `If-None-Match: "<revision>"` (304 keeps the cache). Before every read `GET /health`, as ThixGate's
  `RefreshLibraryAsync`: an address that no longer answers `app: "matgate"` gets no token (`notMatgate`), one that cannot be reached – or answers
  `/health` with a 5xx, a Matgate restarting behind its proxy – is not asked further (`unreachable`), the version is noted (`lastVersion`). Refreshed at start, on foreground (at most once a minute), on pull-to-refresh, and
  every 5 min while active.
- The library's JSON is camelCase (`JsonSerializerDefaults.Web`: `revision`, `user`, `folders {path,name,parent}`, `connections {id,name,protocol,
  host,port,…,level,hasStoredLogin}`); the copy keeps the bytes as they came.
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

All of this sits in MatRemoteCore, without UIKit, with an injected clock; the numbers come from Matgate `AgentScreenPage.cs` (the touch code at
L1651–2083 of 11.12.2026).

**Touch (`TouchInterpreter`).** Default mode is touchpad when the shorter side is under 640 pt (phones) and direct otherwise (iPad). The mode toggle is persisted per connection.

| Gesture | Rule |
|---|---|
| Tap | down for less than holdMs (550 default; 400/850; clamped 300–1500) and not moved. Touchpad: click at the cursor. Direct: move, then click at the finger. |
| Move threshold | touchpad 6 pt, direct 8 pt |
| Touchpad move | relative; gain = remoteW / displayedW × (1 + min(2, \|d\|/15)); at most one move per display frame |
| Direct drag | left drag from the start point |
| Hold | holdMs → right click. The ring appears at `max(200, holdMs/2)` and fills over `max(50, holdMs − that)` (Matgate's current page). `UIImpactFeedbackGenerator(.light)` when it fires. |
| Drag window | a touch within 300 ms of a tap starts a left drag (direct: within 80 pt) – Matgate's current page (600 ms made "tap, then move" drag by mistake). Button goes down after 100 ms or on move/lift. No right click in the window. |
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
Sticky modifiers drop after the next key or text. Layout: one scrolling row on iPhone, two rows on iPad. Every key is ONE line (11.12.2026, the user: "Die Custom Buttons bei dem Keyboard brechen komisch um"): a title of a `UIButton.Configuration` wraps by itself when the stack measures the button narrower than its text ("Strg+" over "V"), so `titleLineBreakMode = .byClipping`, the compression resistance required (the row scrolls, a key keeps its width) and a pressed sticky key changes only its colour, not its weight. `test12SafeArea` (the smallest iPhone width: iPhone 13 mini) and the iPad `test5SafeArea` check that every key of both pages is one line high.

**Hardware keyboard.**
- `pressesBegan/Ended/Cancelled` → `UIKey.keyCode` (HID usage) → `KeyTables.hid` → (set-1 scancode, E0, keysym).
- The tables are Swift literals in `KeyTables.swift` (Matgate's `SCAN`/`EXTENDED`/`KEYSYM` of the screen page, through the standard USB-HID↔DOM-code
  map; no `keys.json`). `KeyTablesTests` embeds the JavaScript and ThixGate `KeyMap.cs` pairs as a parity check, with the known exceptions: NumLock
  E0 0x45 (the browser's; ThixGate without E0), AltRight keysym 0xffea (the browser's; ThixGate 0xFE03 – AltGr on the key bar uses 0xfe03), no
  scancode for Pause, F20–F24 and the Lang keys (as the browser), HID 0x32 (ISO #) = Backslash 0x2B.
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
- **The safe area** (11.12.2026, the user: "dass man die SAFE SPACES (Dynamic Island, rounded corner etc) nicht mitverwendet! Option!"): `Preferences.safeArea` (`screen.safeArea`, default on) – Einstellungen › Bildschirm › "Sicheren Bereich einhalten", and the same switch ("Sicherer Bereich") in the display panel of the phone's session. On: the picture stays clear of the Dynamic Island, the rounded corners and the home indicator (until then the phone drew under them); off: the whole screen. Only the phone's full screen (and an iPad's narrow window, which is the phone's layout): the detail of the iPad's split view reaches the bottom edge already, and ignoring the bottom edge there made the picture 20 points shorter (measured). The keyboard never shrinks the picture by its height (`ignoresSafeArea(.keyboard)`; on the iPad it shrank to a third and resized an "auto" desktop each time the keyboard came; the split view still takes the home indicator's 20 points while it is up – open). The resolution "auto" follows the area used: `SessionInputView` reports its bounds, the model resizes 400 ms later. Tests `test12SafeArea` (iPhone 13 mini and 18 Pro: the desktop grows when it is off, upright and across) and the iPad's `test5SafeArea`.
- **Numbers in the picture and the status chips** (11.12.2026, the user: "Können wir auch den Graph anzeigen den Desktop und Web hat? Kann man doch Optionen rein machen."): as Matgate's page (`#perf`, `.perf-graph`) and ThixGate (`SessionView.Status.cs`). Einstellungen › Bildschirm and the display panel: Zahlen im Bild Aus / Klein (one line: fps, latency) / Mittel (two lines: frames sent/shown, latency, data rate; the desktop's size, encoder, ms a picture) / Groß (and the last minute as a graph), the corner. What is measured: the pictures this device drew with something new (every protocol); latency ("12 + 30 ms": to Matgate and on to the remote desktop), data rate, encoder, agent ms and the fps limit only where the backend reports them – a session on Matgate (`screen.stats`). A direct RDP or VNC connection (12.12.2026, as ThixGate's `IScreenMeter`: `BytesReceived`, `RoundTrip`): `NetworkStream` counts every byte the engine read and wrote (inside TLS: the plain bytes, not the records) and, once a second, collects a data transfer report of its `NWConnection` – TCP's smoothed round trip of that second (nil when the system says nothing within a second; the report is started anew each time). `ScreenBackend.traffic()` (RDP: `RdpClient.stream`, VNC: `VncClient.line`; nil for Matgate and the demo) → `SessionModel.measure` → the data rate of two looks at the same connection (a reconnect, the TLS 1.2 retry, VeNCrypt's second connection start at zero: no rate across them). No frames sent and no host RTT there – never a guessed value. Tests `TrafficTests` (loopback), `SessionModelTests.testADirectConnectionsBytesGiveTheDataRateAndItsRoundTripTheLatency`. The status line shows chips while live (fps; the latency green < 60 ms, amber < 150, red; the data rate). The overlay is a SwiftUI layer changed once a second: the remote picture is not drawn again for it.
- **iPad.**
  - `NavigationSplitView`. Sidebar sections: "Offene Sitzungen", "Favoriten", "Auf diesem Gerät" (folder tree), one section per Matgate account.
  - The detail column shows a tab strip above the active session.
  - "In neuem Fenster öffnen" → `openWindow(id: "session", value: SessionID)` on `WindowGroup(id: "session", for: SessionID.self)`, with `UIApplicationSupportsMultipleScenes = YES`. This gives real Stage Manager and Split View windows.
  - External display: Stage Manager's extended display lets windows be dragged there for free. A dedicated `UIWindowSceneSessionRoleExternalDisplayNonInteractive` scene is deferred.
  - Views only attach to the manager, so moving a session between tab and window keeps it alive.
- **Resolution** (per connection):
  - "An Fenster anpassen" (`auto`, default) with a **scale** as Matgate's page (`matgate.screen.scale.<id>`; user 11.12.2026 "Skalierung … z.B. 50% … so wie eben auf Desktop / Web"): the desktop = the view's points ÷ scale (25–300 %; 100 = one pixel per point, 50 = twice as large, shown smaller), even, clamped 320×200…4096×2304 (Matgate's `WantedSize`). Default 50 % on a phone, 100 % on a tablet (shorter side ≥ 640 pt); kept per connection on the device (`screen.scale.<SessionID>`). Changed live in the display panel (`DisplayPanel`: steps 50–200, slider 25–300 – a resize where the engine can, else a new connection). The panel is a popover, not a menu: the bar does not hide while it is open (hiding it closed a menu under the finger).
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

- **`library.json`** in the app group (`group.info.schmoldt.matgate/MatGate/`), ThixGate-compatible `LibraryData`. **Its keys are PascalCase**
  (`Folders`, `Connections`, `Id`, `Name`, `Protocol`, …): ThixGate writes it with System.Text.Json's defaults, so that is the real format, though the
  lists below write the keys in lowercase. MatGate reads any case and writes PascalCase; the test fixture is a file written by ThixGate's own records
  and serializer on .NET 10 (`Apps/MatGate/Tests`), and the round trip is unchanged. Matgate's `/app/api/library` is camelCase – another format.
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

- **Notices** (Settings → Lizenzen): the engines are ported from Matgate's `Mat.Remote` (MIT, Matthix – the same owner); VNC's DES as Matgate's
  `VncDes` (FIPS 46-3, written from the standard). The terminal bundles SwiftNIO SSH and its SwiftNIO packages (Apache 2.0) and SwiftTerm (MIT): their texts in `Resources/ThirdPartyNotices.txt`, shown under Lizenzen. A LICENSE for MatMobile stays the user's decision (D5).
- **Export compliance.** `ITSAppUsesNonExemptEncryption = NO`: TLS is the system's; the app's own cryptography only authenticates (NTLM, CredSSP's
  key binding, VNC's challenge, ARD's key agreement for the login). No questionnaire per build.
- **App Review 4.2.7.** A generic remote-desktop client is fine. External TestFlight and App Review need a demo path: a "Demo-Sitzung" (DemoBackend)
  is planned for round 2.
- **Security baseline.** TOFU with a blocking warning on change; tokens and passwords in the keychain (`afterFirstUnlockThisDeviceOnly`, app group),
  never in JSON, defaults, logs or screenshots; Matgate only through the screen socket (no relay right for `matgate-ios` tokens); the device sign-in's
  anti-phishing page; the engines log no secrets; VeNCrypt's X509 types only with the certificate checked.
- **Info.plist:** `NSLocalNetworkUsageDescription`, `NSAppTransportSecurity.NSAllowsLocalNetworking` (Network.framework sockets are not under ATS;
  the REST calls to a Matgate on a LAN address are), `UIApplicationSupportsIndirectInputEvents`, `UIApplicationSupportsMultipleScenes`, both orientation
  lists, `TARGETED_DEVICE_FAMILY 1,2`.
- **`PrivacyInfo.xcprivacy`:** UserDefaults CA92.1, FileTimestamp C617.1, SystemBootTime 35F9.1 (if `ProcessInfo.systemUptime` is used).

---

## 11. Build steps, in order, with verification

Lanes run in parallel, each with an adversarial review. Every check runs headless over `ssh mac-mini`: the engines with `swift test` on the Mac
(`scripts/mac-package.sh`, a folder per lane), the app with `APP=MatGate MAC_DIR=Development/MatMobile-matgate scripts/mac.sh`.

| # | Step | Verification |
|---|---|---|
| 0 | `MatRemoteCore`: the contract, `Framebuffer`, `Wire`, `ByteStream`, zlib | `swift test` green on the Mac – **done** |
| 1 | Infra: `~/matgate-mobile-test` on ve-docker-2 (Matgate's test desktop + a throwaway Matgate); simulators "MatGate iPhone 18 Pro Max" and "MatGate iPad Pro 13 (M5)" | `nc -z` 14850–14853 from the Mac; `/health` – **targets done** |
| 2 | **Gate: transport.** `NetworkTransport` + `StartTLSFramer` | Live: X.224 to xrdp :14851 in plaintext, then TLS on the same connection – certificate with SHA-256 and public key; a plain VNC handshake to :14853 – **done** (MatRemoteCoreTests 30/30 with the live targets; three connections in a row each ask the check; the NLA server :14852 selects HYBRID, then TLS) |
| 3 | Matgate device sign-in (section 5) | tests green – **done**; the throwaway runs the branch image; `scripts/matgate-test-token.mjs` prints a token; the app signs in live (`MatgateSignInTests`) |
| 4 | **RDP port** (Security, core, Graphics, Orders, Channels, backend) | Matgate's test vectors green; live against :14851 (TLS) and :14852 (NLA), demo/demo-only-pw: a picture (> 5 % not background) within 15 s, keys and pointer, DisplayControl resize to 1024×768 → `resized`, a wrong password asks again, clean close – Security (live NLA sign-in), Graphics, Orders, Channels, the core and the backend **done** |
| 5 | **VNC port** | Matgate's Vnc tests (scripted server) green; live :14853 (VNC auth demo-pw1): picture, keys, SetDesktopSize 1280×800, cut text both ways – **done** (151 tests) |
| 6 | Matgate screen backend and REST | wire round-trip, tiles before `screen.ready`, an ack per tile, TileDecoder against .NET `ZLibStream` fixtures, library decode, ETag 304 / 401; live: the library of the throwaway, one RDP and one VNC session via `screen.auth` – **done** for the backend (31 tests, live "Test RDP" and "Test RDP ohne Passwort") and the REST (`LiveMatgateAPITests`) |
| 7 | App scaffold: `project.yml` targets, `build.sh`/`mac.sh` (`MATGATE_`)/`testflight.sh` (hooks), check-strings folders, resources (AppIcon from Matgate's mark, Logo, `MatTheme.gate`), model, stores, tree, sign-in, views | `APP=MatGate scripts/mac.sh test`: library (ThixGate fixture round-trip), tree, keychain, Matgate API (stub and live); `check-strings` – **done** |
| 8 | Session UI: renderer, input, key bar, SessionManager, scenes, reconnect | TouchInterpreter vectors from Matgate's `touch-pointer.js`/`pan-and-zoom.js`, key-table parity, ViewTransform, reconnect with a fake clock; UI tests: demo session, live local RDP/VNC and a Matgate session in the simulator – **done** |
| 9 | Tours | `ScreenshotTests` + `IPadScreenshotTests` (across/upright, light/dark, narrow), no address visible; `docs/images/matgate/`, `docs/images/ipad/matgate-*` |
| 10 | Docs and release | CLAUDE.md, README, RELEASE.md; `APP=MatGate scripts/mac.sh archive` (hooks absent, PrivacyInfo, build number); one `testflight` at a time (`pgrep -fl testflight`), upload (the user said yes, 11.12.2026) |

---

## 12. Deferred

- **Matgate relay** (own engine over `/app/api/relay`, credentials on the device) – and lifting the relay refusal for `matgate-ios`.
- **Matgate app-session resume** on the server (today a new socket = a new sign-in of the session).
- **RDP**: RDPGFX/H.264/RemoteFX, RDS licensing, brokers, RD Gateway, Kerberos/Entra, bulk compression, auto-reconnect cookie, multi-monitor, drives,
  microphone, smartcard. **VNC**: Tight JPEG, QEMU key events, UltraVNC logins.
- **Clipboard and audio**: pictures and files; sound on by default (RDP rdpsnd, Matgate PCM) once tested live.
- **iPad extras**: a scene for an external display, pointer lock, Bonjour discovery. **Input**: dictation (UITextInput diffing).
- **Library**: Matgate write-back and "Übernehmen", ThixCloud `gate` sync, `.rdp` / `.thixgate.json` import. Touch settings and key bar from Matgate.
- **Other protocols**: files. **SSH** (section 16): RSA keys, keyboard-interactive, SFTP, port forwarding. **Release**: CI build of MatGate, the App Review demo mode.

---

## 13. Risks and open decisions

**Decisions for the user**
- **D2.** Apple: App ID `info.schmoldt.matgate`, the app group and the App Store Connect app exist (10.12.2026).
- **D3.** The `/app/api/device/*` prefix differs from APPS.md's `/api/app/v1` rule – Matgate's app API lives under `/app/api` already.
- **D4.** ~~Merging and deploying the Matgate branch `feature/app-device-signin`~~ – done 11.12.2026 (user: "Ja, mergen"): Matgate 0.74.0 live, MatGate signs in at any Matgate from 0.74.
- **D5.** A LICENSE for MatMobile.
- **D6.** A first test against a real Windows (pc-terminal with the real account, or a test VM).
- **D7.** SSH through Matgate: decided 11.12.2026 – built (section 16) and live: matgate.schmoldt.it runs 0.77.0 (13.12.2026); on `main` and in TestFlight as MatGate 0.1.0 (20261212.2358).
- **D8.** Export compliance with SSH: SSH encrypts the session itself (AES-GCM, key exchange), with CryptoKit of iOS through swift-crypto – encryption of the operating system, so `ITSAppUsesNonExemptEncryption = NO` was kept; App Store Connect's questionnaire is the user's to confirm.

**Risks**
1. **No real Windows target**, and our engine has no GFX/H.264: busy Windows desktops cost more bandwidth than with FreeRDP. Matgate's experience
   (faster and steadier than before) is the basis of the decision; the engine is the same in all three, so an improvement helps all three.
2. **The STARTTLS framer** (TLS below which a framer does the plaintext part) is the gate of step 2; fallback: SecureTransport over our own stream.
3. **Port fidelity**: 12k lines of C# become Swift; Matgate's tests as vectors and the live tests catch what differs.
4. **Headless simulator**: Metal in screenshots – a probe of the framebuffer (`frames`, `varietyShare`) and a CoreGraphics fallback for the tours.
5. **Memory with several sessions**: one framebuffer each (4 MB at 1280×800, 33 MB at 4096×2048); caps of 4 (iPhone) / 8 (iPad) sessions.
6. **Shared infrastructure**: ve-docker-2 has about 2 GB free; the Mac mini is shared (one TestFlight at a time); production on ve-docker-1 and Docker
   Desktop on pc-terminal are not touched.
7. **Device-code phishing**: the wording, time and address on the page, full sign-in with TOTP, single use, 10 minutes, devices revocable.
8. **Matgate's tiles on cellular**: `quality=low` on expensive paths; H.264 for apps is a later Matgate stage.

---

## 14. Maintenance: where each module comes from

The engines are ports: **a fix in one belongs in the other** (Matgate's `Mat.Remote`, ThixGate, here). Matgate paths are of the Matgate repository
(origin/main, v0.73.1–0.74.0); the tests were ported from `tests/unit/<X>.Tests` with the same names and vectors.

| MatRemote | Ported from | Tests (ported) | What differs on purpose |
|---|---|---|---|
| `MatRemoteCore/ScreenBackend.swift`, `Framebuffer`, `Wire`, `Zlib` | `Mat.Remote/ScreenBackend.cs` (`IScreenHost`/`IScreenBackend`), `Rdp/RdpWire.cs` | `WireTests` | BGRX top-down, 64-byte aligned, `stride == width*4`; ≤ 16 dirty rects |
| `NetworkTransport`, `StartTLSFramer`, `Certificate` | nothing (Matgate: `TcpClient` + `SslStream`) | own: `StartTLSTests`, `LoopbackTLSTests` (a PKCS#12 test identity), `LiveTLSTests`, `StreamEndTests`, `CertificateTests` | the check always decides (TOFU); the C# accepted only `SslPolicyErrors.None`; `ScreenError.tlsStatus` (also named in the message) and `maximumTLS12` for RDP's TLS 1.2 fallback (§ 2: Windows' own RDP certificate) – the C# needs none |
| `KeyTables`, `KeyBar` | Matgate `Agent/AgentScreenPage.cs` (`SCAN`/`EXTENDED`/`KEYSYM`), `Matgate/Models/KeyBar.cs` (screen part); ThixGate `src/ThixGate/Sessions/KeyMap.cs` | `KeyTablesTests`, `KeyBarTests` (`KeyBar.Tests`) | AltGr is a key of MatGate's bar (not a modifier: it cannot be sticky); label length in graphemes |
| `TouchInterpreter`, `ViewTransform` | `AgentScreenPage.cs` (`touch-pointer.js`, `pan-and-zoom.js` inside it) | vectors of both scripts | positions clamped to the desktop (`clamped: false` for the raw value); the touchpad cursor kept on a smaller desktop |
| `ReconnectPolicy`, `DemoBackend` | no C# (concept § 8) | own | retries only `EndReason.mayReconnect` (network, server closed without reason); waits 1, 2, 4, 8, 15, 15, 15 s, gives up after 60 s |
| `MatRDP/Security` | `Mat.Remote/Rdp/Security/*` (Md4, Rc4, Ntlm*, TsRequest, CredSspClient) | `Security.Tests` (incl. the recorded FreeRDP/pyspnego exchanges, live `NlaServerTests`) | a hand-written BER reader for `System.Formats.Asn1`; `ToUpperInvariant` as .NET's simple mapping (ß stays, ı stays, ᾀ → ᾈ); workstation "MatGate"; zeroing secrets is best effort |
| `MatRDP/Graphics`, `Orders` | `Mat.Remote/Rdp/Graphics/*`, `Rdp/Orders/*` | `Graphics.Tests` (FreeRDP's 2548 bitmap and 126 pointer vectors, as xz instead of Brotli – same bytes), `Orders.Tests` (MS-RDPEGDI § 4 dumps) | plain loops for `System.Numerics.Vector`; an unaligned framebuffer is refused, not read; the allocation tests (GC counters) are not ported |
| `MatRDP/Channels` | `Mat.Remote/Rdp/Channels/*` (without `DriveDevice`) | `Channels.Tests` (without `DriveTests`) | events are single `on…` closures; an open dynamic channel keeps its manager (as the C#): the core must call `closed()` on every channel when a session ends |
| `MatRDP/RdpBackend` (+ `RdpClient`) | `Mat.Remote/RdpBackend.cs`, `Rdp/RdpClient*.cs` | `Rdp.Tests` (ColourDepth, Monitor, PointerPosition) + `RdpInputTests`, `RdpSessionEndTests`, `RdpTLSFallbackTests`, `LiveRdpTests` | TLS 1.3 refused for Windows' own RDP certificate → once more with TLS 1.2 (§ 2; the C#'s TLS does not refuse it); `firstOf` instead of a task group where the C# raced a timer (a task group waits for all its children); the framebuffer lock per bitmap, not per update; channels closed by the read loop when it ends (else by `dispose`, else by `deinit`); "trust once" reset at each `connect`; `failed: true` already the first time a given password is refused; clipboard text only |
| `MatVNC` | `Mat.Remote/Vnc/*`, `Vnc/Decoders/*`, `Mat.Remote/VncBackend.cs` | `Vnc.Tests` (scripted server; `ServerTests.cs` replaced by `LiveVncTests`) | VeNCrypt X509 only with a certificate check, over a second connection; one keysym per Unicode scalar (Matgate's surrogate bug not ported); the wheel accumulated to 120s, ≤ 10 notches; the read loop on a thread of its own; `HandlerProxy` holds the backend weakly (no cycle) |
| `MatgateScreen` | ThixGate `src/ThixGate.Core/Business/MatgateScreen.cs`; the wire of Matgate's screen socket | ThixGate's session-on-Matgate test; .NET `ZLibStream` tile vectors | `ScreenJSON` (MatRemote cannot use MatKit's `JSONValue`); input, clipboard and Ctrl+Alt+Del not sent while watch-only; no `screen.close` (not in the allow-list) – the socket is closed; a refused upgrade is diagnosed by a second plain request (Network.framework only says "aborted") |

App side (`Apps/MatGate/Shared`): `Library`/`LibraryStore` = ThixGate `src/ThixGate.Core/Models/Library.cs` + its `Normalize`/`Validate`;
`LibraryTree` = ThixGate's `LibraryService.Tree` and `LibraryTreeRow.MatgateFolderId`; `MatgateAccount`/`MatgateAPI` = ThixGate's
`Business/MatgateService.cs` (accounts, `CheckAsync`, `RefreshLibraryAsync`, `SignOutAsync`) over Matgate's `Web/EndpointMapping.App.cs` and
`.AppDevice.cs`.

**Known open points of the port** (from the lanes' reviews, 11.12.2026): a VNC resize goes into the framebuffer in two locked steps (a black frame is
possible); `VncInflater` and the core's `Inflater` pass `&stream` of a class property to zlib (works for a final class, not guaranteed);
CredSSP v2–5 only against the recorded exchange and the fake server (no pyspnego server); VeNCrypt X509 never ran over real TLS (no target offers
it); nothing of the channels ran live yet (needs the RDP core).

---

## 15. Testing against the throwaway

- **A token:** `MATGATE_TEST_DEVICE="MatGate-<lane>" node scripts/matgate-test-token.mjs http://10.10.238.204:14850 [--seed] > <scratchpad>/token.txt`
  signs in as admin@example.com / Start12345 (`/login?local=1`), starts a device sign-in of `matgate-ios`, allows it on `/app/device` and prints
  ONLY the token (keep it in a scratchpad, never in a log or a commit). Matgate keeps one device per person, app and name: every run revokes the
  previous token of that device name – parallel work uses a name each. `--seed` first makes the four connections in "Labor" (passwords stored in
  Matgate; kept when they exist): "Test RDP" `8fbccea2-f2b8-46e4-8c68-f2ced6fbeb26`, "Test RDP NLA" `20859be7-b09a-4ccc-ad2e-f1d2315766bc`,
  "Test VNC" `062dc545-5b7d-4053-a48c-99a4280b0a2c`, "Test RDP ohne Passwort" `1dd6412d-c360-49fe-baff-bb64c104b2f7`.
- **Engines** (`scripts/mac-package.sh MatRemote test --filter <Module>Tests`, every `MATGATE_*` goes along; skipped without):
  - `MATGATE_LIVE_RDP_TLS=10.10.238.204:14851`, `MATGATE_LIVE_RDP_NLA=10.10.238.204:14852` (`LiveTLSTests`), `MATGATE_LIVE_VNC=10.10.238.204:14853`
    (+ `MATGATE_LIVE_VNC_PASSWORD`, default demo-pw1; `LiveTransportTests`, `LiveVncTests` – its wrong-password test costs one of TigerVNC's five tries).
  - `MATGATE_NLA_TEST_HOST=10.10.238.204:14852`, `MATGATE_NLA_TEST_USER=demo`, `MATGATE_NLA_TEST_PASSWORD=demo-only-pw` (+ `_DOMAIN`;
    `NlaServerTests`), `MATGATE_NLA_TEST_SECOND_HOST` (a pyspnego server – none set up).
  - `MATGATE_LIVE_SERVER=http://10.10.238.204:14850`, `MATGATE_LIVE_TOKEN`, `MATGATE_LIVE_CONNECTION` (= "Test RDP"), `MATGATE_LIVE_CONNECTION_ASK`
    (= "Test RDP ohne Passwort") – `LiveMatgateScreenTests`.
  - `MATGATE_GRAPHICS_BENCHMARK=1` (`SpeedTests`, best in release: `test -c release -Xswiftc -enable-testing`).
- **App** (`APP=MatGate scripts/mac.sh test|screenshots`): `MATGATE_SERVER` + `MATGATE_TOKEN` → `LiveMatgateAPITests` (health, me, the library
  and its 304, the store; a device signed in by the test itself and revoked by `logout` = `signedOut` everywhere – `MATGATE_REVOKE_DEVICE` names it;
  a refused code ends the wait with 400); `MATGATE_SIGNIN_SERVER` + `SCREENSHOT_CLASS=MatgateSignInTests` → the UI test of the device sign-in (the
  test allows the code on `/app/device` itself, `Tests/MatgateWebSignIn.swift`) – its screenshots show the address: never into the docs.

Research: `C:/Users/Matthias/AppData/Local/Claude-Data/…/matgate-ios/understand.md` and `design.md` (the session's notes, not in the repo).

---

## 16. SSH (a terminal)

The user asked on 11.12.2026: "Und baust du kurzfristig noch SSH ein?" Built on the branch `feature/matgate-ssh`: a terminal for an **own SSH
connection** (stored on this device, no Matgate). **SSH through Matgate** followed the same day (below): the terminal runs on Matgate, as in its browser.

**Libraries** (checked 11.12.2026, licences in Settings › Lizenzen, `Resources/ThirdPartyNotices.txt`):
- **SwiftNIO SSH 0.15.4** (Apache 2.0, `exact`) with SwiftNIO 2.x, **NIO Transport Services** 1.28 (Network.framework – the same transport as the
  other engines, no BSD sockets) and their dependencies (swift-crypto, which on Apple platforms is CryptoKit; atomics, collections, system, asn1 –
  all Apache 2.0). In `Packages/MatRemote` as its own product **`MatSSH`**, so only it pulls in SwiftNIO; `swift test` on the Mac as the other engines.
- **SwiftTerm 1.10.1** (MIT, `exactVersion` in `project.yml`): the emulator (xterm-256color, colours, UTF-8, bracketed paste, OSC 52, mouse
  reporting) and its iOS view with the hardware keyboard and selection. 1.10.1 (Feb 2026) is the last release without SwiftPM build plugins –
  1.11 and later run a build-info plugin, which an XcodeGen project would have to trust on every build (`-skipPackagePluginValidation`).
- Not taken: Citadel (MIT, builds on a personal fork of swift-nio-ssh 0.3), libssh2/NMSSH (C, OpenSSL to cross-build).

**What SwiftNIO SSH can and cannot** (and so MatGate): key exchange curve25519/ECDH, AES-GCM, host keys Ed25519 and ECDSA (servers have one of
them besides RSA); user keys **Ed25519 and ECDSA only** – SwiftNIO SSH has no RSA signatures and no API for other key types, so an RSA key is refused
with a sentence and the password is asked instead; **no keyboard-interactive** (a server with only that, e.g. a PAM one-time code, cannot be
signed in to – the session says so); no agent, no port forwarding, no SFTP. Deferred: RSA keys (a fork, or SwiftNIO SSH growing custom key
types), keyboard-interactive, SFTP/upload (Matgate's terminal has a paste-a-file upload), port forwarding, mosh-like roaming.

**The engine** (`Packages/MatRemote/Sources/MatSSH`, our own – no C# to port; Matgate's `EndpointMapping.Ssh.cs` is the reference of behaviour):
- `SSHTerminal` (`connect(host:columns:rows:)`, `run() -> EndReason`, `send`, `resize`, `close`, `onOutput`): `NIOTSConnectionBootstrap`
  (connect timeout 15 s, `waitForActivity` off, keep-alive 30/10/3 as the other sockets) → `NIOSSHHandler` → a session channel (half-closure on)
  with a PTY request (`xterm-256color`, the view's columns and rows, no reply wanted) and a shell (reply wanted: `ChannelSuccessEvent` = live).
  Window changes as `WindowChangeRequest` (only when the size changed). The end: `exit N` → `.remoteClosed("exit N")`, a signal →
  `.remoteClosed("signal X")` (neither reconnects by itself), the connection lost → `.network`, `close()` → `.userClosed`.
- **Sign-in** (`SignIn`, as Matgate's terminal and OpenSSH): no user name stored → asked first (with the password when nothing else is there);
  the **key** first when there is one (its passphrase stored, else asked – three tries; `wrongPassphrase` asks again with `failed`); then the
  **stored password** once, then the password asked, **three times** (each ask after a refusal with `failed: true`). Cancel = `.cancelled`;
  out of tries = `.logonFailure`. When it gives up, MatGate closes the connection itself (SwiftNIO SSH would wait for the server's LoginGraceTime,
  two minutes).
- **Host key** (`HostKeyCheck`, `SSHHostKey`): the SHA-256 of the key blob, as hex for the known hosts and as OpenSSH writes it ("SHA256:…" – what
  `ssh-keygen -lf` shows on the server; the tests compare with `ssh-keygen`). Asked through `SSHHost.trust` before the sign-in.
- **Key files** (`SSHPrivateKey`): OpenSSH (`openssh-key-v1`, `ssh-keygen`'s default) without and with a passphrase – `bcrypt_pbkdf` ported from
  OpenBSD (`BcryptPBKDF`, Blowfish's tables generated from π: `BlowfishConstants.swift`; the reference vector of Blowfish in the tests) and AES
  128/192/256 CTR/CBC through CommonCrypto; PKCS#8 (`BEGIN PRIVATE KEY`, Ed25519 and ECDSA) and SEC1 (`BEGIN EC PRIVATE KEY`, parsed by hand); CRLF
  and indentation are fine. RSA/DSA → `unsupportedType`, an encrypted PKCS#8 or PEM → `unsupportedCipher`.

**The app** (`Apps/MatGate`):
- `RemoteProtocol.ssh` (ThixGate's "Ssh", number 2; `isTerminal`); `LibraryRules.normalize` keeps `KeyFile` on an SSH connection (it is the NAME of
  the key here – ThixGate keeps a path on the desktop); an SSH connection never runs "on Matgate".
- **Secrets** (`Vault`): the private key's TEXT under `key:<uuid>`, its passphrase under `passphrase:<uuid>` (only with "Passphrase speichern"),
  the password as before; a new key drops the old passphrase; "Im Schlüsselbund speichern" off forgets only the password (`forgetPassword`), deleting
  the connection forgets all three. `AppModel.save(…, key: KeyChange)` (`.keep`/`.set(text)`/`.remove`).
- **Known hosts**: the same `known-hosts.json`, an SSH host key under `ssh://host:port` (a key is no certificate; one server may have both);
  Settings › Zertifikate shows it as "SHA256:…" (`KnownHosts.display(key:sha256:)`), the algorithm as the subject ("Ed25519").
- **Form** (`ConnectionForm`): RDP | VNC | SSH; for SSH user, password + "Im Schlüsselbund speichern", the section **Schlüssel** – "Schlüsseldatei
  importieren" (`fileImporter`, ≤ 64 KB), "Einfügen" (`PasteButton`: no question of iOS), "Schlüssel entfernen"; a public key, rubbish or an RSA key
  is said at once (`keyProblem`); ThixGate's path of a key not on this device is shown with a hint. No quality/resolution for SSH.
- **Session** (`Session/TerminalModel.swift`, `TerminalSessionView.swift`, `DemoTerminal.swift`; `SessionModel`/`SessionView` only got a branch):
  `SessionManager` keeps a `TerminalModel` per SSH target beside the desktop models (`terminal(_:)`; the same `sessions`, soft caps, background).
  The model OWNS SwiftTerm's view (`MatTerminalView`): screen and scrollback stay while views come and go; one view shows it at a time (`claim`),
  a `TerminalContainer` re-parents it. Phases waiting/connecting/authenticating/hostKey/live/suspended/ended. Sheets: `CredentialSheet`
  (reused), `PassphraseSheet`, `HostKeySheet` (unknown: Vertrauen/Nur diesmal/Abbrechen; changed: the blocking red warning with the key trusted
  before). What was typed is used again by "Neu verbinden" (a new shell under a dim line "— Neue Verbindung —"; a broken connection is not reopened by
  itself: a new connection is a new shell). Background: suspended when iOS's time is up, connected again on return. Output: `OutputPump` gathers
  NIO's pieces into one main-thread hop per turn.
- **Screen**: phone – a toolbar above the terminal (Zur Bibliothek, switch, the status or the shell's title, keyboard, text size 9–28 pt kept in
  `terminal.fontSize`, Trennen), the terminal in what the keyboard leaves free; iPad – the tab strip (`SessionTabStrip`, desktops and terminals),
  "In neuem Fenster öffnen", the same toolbar. The **size follows**: SwiftTerm's `sizeChanged` → `WindowChangeRequest` (turning, a window, the
  keyboard, the text size); `syncSize` tells the engine again after every layout and before every key if the size it has differs (a belt to
  SwiftTerm's callback). The keyboard is switched in the next turn, never inside `updateUIView` (a first-responder change there made SwiftUI
  loop in an AttributeGraph cycle after "Trennen"); the cursor is steady (a blinking one is an endless animation). **Key bar** (`TerminalKeyBarView`, the `inputAccessoryView`): Esc, Tab, Ctrl and Alt (sticky – SwiftTerm's
  `controlModifier`/`metaModifier`, the buttons follow its reset notifications), ← ↓ ↑ → (application cursor mode honoured), | ~ / -, page 2 Pos1,
  Ende, Bild↑/↓, Entf, F1–F12 (an iPad shows all in one row), "Einfügen" (`UIPasteControl` → `paste(itemProviders:)`, bracketed when the shell
  wants it), Tastatur ausblenden. Hardware keyboard: SwiftTerm's; **Option is left to the layout** (`optionAsMetaKey = false`: a German Mac
  keyboard types @ | { } with it). OSC 52 → this device's clipboard (local unless Universal Clipboard is allowed), links open in Safari, the bell is
  a light haptic.
- DEBUG: `MATGATE_DEMO` opens "NAS-Konsole" as `DemoTerminal` (an invented host key asked first, a greeting, `ls`, `uptime`, `df`, `stty size`,
  `exit`); `MATGATE_LIVE_SSH=host:port` (+ `_USER`, `_PASSWORD`) adds "Live SSH"; the terminal's `accessibilityValue` is
  `phase=… size=CxR text=<the last lines>` (`MatTerminalView.probe`).

**Tests** (11.12.2026, all green):
- `MatSSHTests` (`MAC_PKG_DIR=Development/MatRemote-ssh scripts/mac-package.sh MatRemote test --filter MatSSHTests`): `SSHKeyTests` – keys made
  by `ssh-keygen` of the Mac each run (Ed25519 with and without passphrase, the ciphers aes128-ctr/aes192-ctr/aes256-cbc, ECDSA 256/384/521,
  PKCS#8 and SEC1 rewritten by `ssh-keygen -p -m`, Ed25519 PKCS#8 as OpenSSL writes it, RSA and rubbish refused, CRLF), fingerprints against
  `ssh-keygen -l`, Blowfish's reference vector; `LiveSSHTests` (below): password, host key, shell, `stty size` 30×100 → resize → 40×132, UTF-8,
  `exit 3`; a wrong password asked again, cancel; a stored wrong one + three refusals = logon failure (no two-minute wait); a refused host key ends
  before the sign-in; no user name stored; keys Ed25519/P-256/P-521, Ed25519 and P-384 with a passphrase (a wrong one first), a stored passphrase,
  an RSA key falling back to the password; port 1 = network.
- App: `TerminalModelTests` (a fake backend: the request from the vault, the demo, typing and resize, the password sheet – saved only when asked,
  reused by "Neu verbinden" with its line –, passphrase and password remembered, cancel, the host key unknown → trusted under `ssh://` → known,
  changed → warning → cancel = `certificateRejected`, background, the manager, OSC 52, the end texts, a Matgate SSH entry not opened, `normalize`
  and the vault, ThixGate's "Ssh"/2 round trip); `LibraryTests`/`LibraryTreeTests` changed (SSH opens now).
- UI (`ScreenshotTests.test9Terminal`, `test10LiveSSH`; `IPadScreenshotTests.test4Terminal`): the demo shell's host key, `ls`, Ctrl+C from the bar,
  page 2, the text size, across (the probe's `sent` = its size, `stty size` its columns – XCUITest types with hardware key events, so iOS hides
  the on-screen keyboard while it types and the rows differ for that moment), exit and "Neu verbinden", the SSH form; live: host key "Nur diesmal", a command,
  `stty size` upright and across, exit; iPad: a desktop and a terminal in two tabs, across and upright, light and dark.

**The throwaway SSH server** – **removed 11.12.2026** (container, image, folder); to build it again: a compose project `matgate-ssh-test` in
ve-docker-2 `~/matgate-ssh-test` with `lscr.io/linuxserver/openssh-server` (`USER_NAME=demo`, `USER_PASSWORD=demo-ssh-pw`, `PASSWORD_ACCESS=true`,
`PUBLIC_KEY_FILE` = `keys/authorized_keys` mounted), port `10.10.238.204:14854` → 2222. As it was (ve-docker-2 `~/matgate-ssh-test`, compose project `matgate-ssh-test`, `lscr.io/linuxserver/openssh-server`,
`10.10.238.204:14854` → 2222): user `demo`, password `demo-ssh-pw`, password and key logins; `keys/authorized_keys` = the public halves of the Mac
mini's throwaway test keys `~/matgate-ssh-test/keys` (id_ed25519, id_ed25519_pass, id_p256, id_p384_pass, id_p521, id_rsa; passphrase
`test-passphrase` – throwaway keys for this server only). Variables: `MATGATE_LIVE_SSH=10.10.238.204:14854`, `MATGATE_LIVE_SSH_USER=demo`,
`MATGATE_LIVE_SSH_PASSWORD=demo-ssh-pw`, `MATGATE_LIVE_SSH_KEYS='~/matgate-ssh-test/keys'` (the engine's key tests). To remove:
`ssh ve-docker-2 'cd ~/matgate-ssh-test && docker compose down && cd && rm -rf matgate-ssh-test'`.

**SSH through Matgate – built 11.12.2026** (MatMobile `feature/matgate-ssh-via-matgate`, Matgate `feature/app-ssh` → 0.75.0), as proposed here:
- Matgate: `/app/api/ssh/{id}/terminal` (`EndpointMapping.AppSsh.cs`: Bearer device token, `AppLibrary.CanOpenTerminal` = SSH with ReadOnly or more,
  the tunnel, no Origin check, logged "App terminal opened/closed"), the body of the browser's socket moved into `ServeSshTerminalAsync` and shared;
  `/app/api/me` names `features` (`screen`, `terminal`). The library is unchanged: an SSH connection is listed with Connect or more.
- MatRemote: `MatgateScreen/MatgateTerminal` (the wire below; `connect` waits for `ready`, `attached` = a kept shell; `detach()` closes the socket and
  leaves the shell, `close()` sends `kill`), `WebSocketChannel.receiveMessage`/`sendText` (text frames).
- App: `MatgateAccount.hasTerminals` (`lastVersion` ≥ 0.75.0) → `MatgateConnectionItem.opensTerminal` (set by the tree) → `isSupported`; `TerminalRequest.matgate`
  (server, connection, token, `TerminalModel.matgateSession` – one id per terminal); no sheets (Matgate asks in the terminal, its host keys are its own);
  the background `detach`es, the return attaches the same shell (a RIS first, then Matgate's backlog redraws it); a 401 signs the account out.
  The shell outlives the socket only with the person's Matgate setting Konto › Sitzung "Weiterlaufen lassen" (default off: then the return opens a
  new shell, under "— Neue Verbindung —").
- Tests: Matgate `AppStage3Tests` (rights, features); `MatgateTerminalTests` (wire, fake channel) and `LiveMatgateTerminalTests` (`MATGATE_LIVE_SERVER`,
  `MATGATE_LIVE_TOKEN`, `MATGATE_LIVE_SSH_CONNECTION` = "Test SSH": a command, `stty size`, away and back to the same shell with its backlog, the new
  size, `exit`); `TerminalModelTests` (the request, detach and the same session, Trennen, signed out, the version); UI `test11MatgateSSH`
  (`MATGATE_SERVER` + `MATGATE_TOKEN` + `MATGATE_LIVE_SSH_PASSWORD`: "Test SSH" with Matgate's login, "Test SSH ohne Passwort" asked in the terminal).
  `matgate-test-token.mjs --seed` adds "Test SSH" and "Test SSH ohne Passwort" (`MATGATE_TEST_SSH`, default the throwaway :14854) and sets
  "Weiterlaufen lassen" to 5 minutes. Throwaway Matgate of the branch (**removed 11.12.2026** with its volume and image; built again the same way from a branch's `git archive` with
  `MATGATE_ADMIN_EMAIL=admin@example.com` / `MATGATE_ADMIN_PASSWORD=Start12345`): ve-docker-2 `~/matgate-app-ssh-test` (compose project `matgate-app-ssh-test`, built
  from the branch's source, :14850; remove: `cd ~/matgate-app-ssh-test && docker compose down -v --rmi local && cd && rm -rf matgate-app-ssh-test`).

The proposal as it was. What Matgate had (origin/main 0.74.0, read 11.12.2026): SSH runs in Matgate itself
(SSH.NET, `EndpointMapping.Ssh.cs`) behind the browser page `/ssh/{id}/terminal` and the WebSocket `/api/ssh/{id}/terminal-socket` – both
`.RequireAuthorization()` with the **cookie** of a signed-in browser (plus an Origin check), so a device token gets 401/403. The app API offers
`/app/api/screen/{id}` only for RDP/VNC (`Protocol = vnc ? "vnc" : "rdp"`), and `/app/api/relay/{id}` refuses `matgate-ios` (`AppClients.MayRelay`:
the credentials stay on Matgate). `/app/api/library` already lists SSH connections, so MatGate shows them – dimmed, "In MatGate noch nicht".
The smallest addition, for the user to decide (Matgate is not changed on this branch):
1. Matgate: `app.Map("/app/api/ssh/{id:guid}/terminal", AppSshTerminalAsync)` in `EndpointMapping.AppScreen.cs` – authenticated as
   `AppScreenAsync` (`AppUserAsync`: Bearer device token; `AppLibrary.CanWatch` + `Protocol == Ssh`; `ResolveServerForUserAsync` for a tunnel;
   no Origin check – no cookie), then the SAME code as `SshTerminalSocketAsync` from `var cols = …` on (move it into a shared
   `ServeSshTerminalAsync(socket, user, server, query, context)`): `SshTerminal` with `WatchOnly`, `SshShells` (the shell kept and taken over
   by `session` – a phone that comes back from the background gets its shell back, which a local SSH connection cannot), the same wire. Logged like
   "App screen opened". About 40 lines plus a test in `Access.Tests` (a device token opens it; another user's connection = 404; read-only = no
   input). Credentials stay on Matgate, as for the screen socket.
2. MatGate: `MatgateTerminal: TerminalBackend` – a WebSocket (`NWProtocolWebSocket`, Bearer – `WebSocketChannel` needs text frames for the
   control messages) speaking that wire: binary frames = the terminal's bytes both ways; text JSON from the app `{"type":"resize","cols","rows"}`,
   `{"type":"kill"}` (Trennen); from Matgate `{"type":"ready","attached"}`, `{"type":"error","message"}`, `{"type":"exit","code"}`. Matgate asks
   "login as:" / "password:" IN the terminal when it has no stored login (as in the browser) – no sheets. `?cols=&rows=&session=<id per device and
   connection>`; on return from the background the same `session` reattaches (Matgate keeps the shell as its "keep session" setting says). Then
   `ConnectionEntry.isSupported` lets Matgate's SSH entries open (for a Matgate ≥ the version that has it: `MatgateAccount.lastVersion`). About
   150 lines and the tests against the throwaway Matgate.
