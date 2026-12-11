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
| Engines | our own (Swift ports of Matgate's `Mat.Remote`), decided by the user 11.12.2026; `Packages/MatRemote` started |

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

- **Notices** (Settings → Lizenzen): the engines are ported from Matgate's `Mat.Remote` (MIT, Matthix – the same owner); VNC's DES as Matgate's
  `VncDes` (FIPS 46-3, written from the standard). No third-party code is bundled. A LICENSE for MatMobile stays the user's decision (D5).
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
| 2 | **Gate: transport.** `NetworkTransport` + `StartTLSFramer` | Live: X.224 to xrdp :14851 in plaintext, then TLS on the same connection – certificate with SHA-256 and public key; a plain VNC handshake to :14853 |
| 3 | Matgate device sign-in (section 5) | tests green – **done**; the throwaway switched to the branch image; `scripts/matgate-test-token.mjs` prints a token |
| 4 | **RDP port** (Security, core, Graphics, Orders, Channels, backend) | Matgate's test vectors green; live against :14851 (TLS) and :14852 (NLA), demo/demo-only-pw: a picture (> 5 % not background) within 15 s, keys and pointer, DisplayControl resize to 1024×768 → `resized`, a wrong password asks again, clean close |
| 5 | **VNC port** | Matgate's Vnc tests (scripted server) green; live :14853 (VNC auth demo-pw1): picture, keys, SetDesktopSize 1280×800, cut text both ways |
| 6 | Matgate screen backend and REST | wire round-trip, tiles before `screen.ready`, an ack per tile, TileDecoder against .NET `ZLibStream` fixtures, library decode, ETag 304 / 401; live: the library of the throwaway, one RDP and one VNC session via `screen.auth` |
| 7 | App scaffold: `project.yml` targets, `build.sh`/`mac.sh` (`MATGATE_`)/`testflight.sh` (hooks), check-strings folders, resources (AppIcon from Matgate's mark, Logo, `MatTheme.gate`), model, stores, tree, sign-in, views | `APP=MatGate scripts/mac.sh test`: library (ThixGate fixture round-trip), tree, keychain, Matgate API (stub); `check-strings` |
| 8 | Session UI: renderer, input, key bar, SessionManager, scenes, reconnect | TouchInterpreter vectors from Matgate's `touch-pointer.js`/`pan-and-zoom.js`, key-table parity, ViewTransform, reconnect with a fake clock; UI tests: demo session, live local RDP/VNC and a Matgate session in the simulator |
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
- **Other protocols**: SSH, files. **Release**: CI build of MatGate, the App Review demo mode.

---

## 13. Risks and open decisions

**Decisions for the user**
- **D2.** Apple: App ID `info.schmoldt.matgate`, the app group and the App Store Connect app exist (10.12.2026).
- **D3.** The `/app/api/device/*` prefix differs from APPS.md's `/api/app/v1` rule – Matgate's app API lives under `/app/api` already.
- **D4.** Merging and deploying the Matgate branch `feature/app-device-signin`. Until then MatGate signs in only at the throwaway (or a branch image).
- **D5.** A LICENSE for MatMobile.
- **D6.** A first test against a real Windows (pc-terminal with the real account, or a test VM).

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

Research: `C:/Users/Matthias/AppData/Local/Claude-Data/…/matgate-ios/understand.md` and `design.md` (the session's notes, not in the repo).
