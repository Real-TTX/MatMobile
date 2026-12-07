# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code.

## What this is

The iOS apps of the Mat family (native SwiftUI, iOS 17+). Each app talks to its server of the family through the server's API for apps with a token of the
device sign-in; nothing here has its own backend. Shared code is the Swift package **MatKit** (`Packages/MatKit`): `MatServer` (addresses), `MatClient`
(HTTP, `MatAPIError` from `{ "message", "field" }`), `DeviceSignIn` (`device/start` + `device/poll`, RFC 8628 in short), `KeychainStore`, `MultipartBody`
(+ streaming `Writer`), `MatTheme`. MatKit has no UIKit and no localisation (the apps say its errors in their language).

### MatPhoto (`Apps/MatPhoto`)

- Server contract: MatPhoto's `/api/apps/v1` (ThixPhoto `docs/MATPHOTO-API.md`; implemented in MatPhoto `Services/Apps/AppApiEndpoints.cs`). The app uses
  `device/*`, `libraries`, `…/media` (pages of 1000), `…/changes?since=`, `…/albums`, `…/media/{id}/thumb|preview|original|play`, `POST …/media` (upload).
- `Shared/` is compiled into the app **and** the share extension: `Account` (server in the app group's defaults, token in the keychain with the app group as access
  group, falling back to the app's own keychain when unsigned), `PhotoAPI` + the models, `UploadBody`.
- `App/Library/PhotoLibrary.swift`: snapshots per library (all media + revision + albums) in Application Support, a full load the first time, then the change
  feed; `LibraryIndex` (timeline sections, album folders, photos per album) is built off the main thread. `ImagePipeline`: memory + disk (Caches) + network,
  keyed by `pictureVersion`; a picture with `X-MatPhoto-Picture: undeveloped` is shown but never kept.
- `App/Backup`: `BackupService` (one serial queue; background `URLSession` `info.schmoldt.matphoto.backup`, 3 at a time; PhotoKit originals streamed into a
  multipart file in the app group's `Outbox`; `BackupLedger` append-only log of done files/assets per server+library, skipped assets with the reason;
  401/403/404 stop until `resume()`, network/5xx retry after 60 s, 400/413/415 skip the asset), `BackupScheduler` (BGAppRefresh + BGProcessing).
- `ShareExtension`: uploads in the foreground with progress (no background session), album remembered in the app group.
- Strings: English keys in the code, German in `Resources/de.lproj` (app) and `ShareExtension/de.lproj` (extension), "du" like MatPhoto. Add every new
  key to both German files that need it.

## Build / test

- The project is generated: `xcodegen generate` (`project.yml`); never commit `*.xcodeproj`.
- **On the Mac mini** (`ssh mac-mini`, key `~/.ssh/mac-mini`): from the PC `scripts/mac.sh <kit|build|test|run|screenshots>` copies the sources to
  `~/Development/MatMobile` and runs `scripts/build.sh` there. `run` opens the app in Simulator.app on the Mac's screen.
- The Mac mini has no Homebrew: XcodeGen is its release in `~/opt/xcodegen` behind the wrapper `~/bin/xcodegen` (a symlink loses its setting presets);
  `build.sh` puts `~/bin` on the PATH. Without a simulator runtime `build.sh build` still compiles (`generic/platform=iOS Simulator`).
- Screenshots: `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` (a token of the device sign-in of a test MatPhoto with `admin@example.com` / `Start12345`) →
  `scripts/mac.sh screenshots`, then `scripts/mac.sh fetch-screenshots`. In DEBUG builds `Account.load()` takes the two variables (the app starts signed in);
  `run` adds `MATPHOTO_KEEP=1`, so the account is saved (stays after a restart, the share extension sees it). A step of the UI tour that fails keeps
  `<name>-failed.png` and `.txt` (the tree of elements). The viewer is a full-screen cover over the tab bar: close it before tapping a tab.
- CI: `.github/workflows/ios.yml` (macos-15, dispatch and pull requests).
- TestFlight: `scripts/testflight.sh` on the Mac (App Store Connect API key, automatic signing).
- App icon: `swift scripts/make-icon.swift <png>` draws MatPhoto's mark (from MatPhoto `docs/logo/matphoto-maskable.svg`) at 1024 px without alpha.
