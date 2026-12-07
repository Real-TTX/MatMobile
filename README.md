<p align="center"><img src="Apps/MatPhoto/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="MatPhoto" width="96"></p>

# MatMobile

The iOS apps of the Mat family – native SwiftUI, each one talking to its server of the family through the API for apps of that server. They share
**MatKit**: the address of a server, the sign-in of a device (a code confirmed in the browser, no password in the app), the token in the keychain, the
HTTP client with the errors of the Mat APIs, multipart bodies for uploads and the colours of MatUi.

## MatPhoto for iOS

<p align="center">
  <img src="docs/images/02-timeline.png" width="200" alt="The photos, day by day">
  <img src="docs/images/03-viewer.png" width="200" alt="A photo in the viewer">
  <img src="docs/images/05-albums.png" width="200" alt="The albums">
  <img src="docs/images/07-backup.png" width="200" alt="The backup of the camera roll">
</p>

<p align="center">
  <img src="docs/images/01-sign-in.png" width="200" alt="Connecting to a MatPhoto">
  <img src="docs/images/04-info.png" width="200" alt="The info of a photo">
  <img src="docs/images/06-album.png" width="200" alt="An album">
  <img src="docs/images/08-settings.png" width="200" alt="The settings">
</p>

The screenshots come from the UI test (`scripts/mac.sh screenshots`) against a test MatPhoto with generated sample photos.

| | |
|---|---|
| **Connect** | The address of your MatPhoto, then a code you allow in MatPhoto in the browser (signed in there as always, also through MatIdentity). The device appears under *Connected apps* in MatPhoto and is disconnected there. |
| **Photos** | Every photo and video of the libraries you may see, day by day, newest first; loaded once and kept on the iPhone, then kept up to date through the change feed of MatPhoto. Thumbnails and previews come developed from the server. |
| **Albums** | The folders of the libraries as albums, folders in folders. |
| **Viewer** | Swiping, pinching and double tapping to zoom, videos played from the server, the info (date, camera, exposure, keywords, place on a map), sharing the original. |
| **Backup** | The camera roll – all photos or only new ones, videos if you like, only over Wi-Fi if you like – into an album of a library (`Camera roll/2026.12`): originals, Live Photos with their video under the names the camera gave them, so MatPhoto pairs them. It runs in the background (an upload session of the system, background tasks); what MatPhoto has already is answered as a duplicate and counts as done. |
| **Share** | *MatPhoto* in the share sheet of every app: the photos and videos shared go into an album you name. |

Needs a MatPhoto with the API for apps (`/api/apps/v1`). Languages: English and German.

## Building

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); it is not committed.

```bash
brew install xcodegen
bash scripts/build.sh test          # on the Mac: MatKit + MatPhoto's unit tests in the simulator
bash scripts/build.sh run           # builds, installs and starts MatPhoto in the simulator
```

From the PC (Git Bash) on the Mac mini in the network (`ssh mac-mini`):

```bash
scripts/mac.sh test
MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=mpa_… scripts/mac.sh screenshots && scripts/mac.sh fetch-screenshots
```

Trying the app yourself in the simulator: `MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=mpa_… scripts/mac.sh run` installs and starts it signed in (without
the two it starts at the sign-in). Simulator.app opens on the Mac's screen – a user must be signed in there; from Windows you see and use it through
Screen Sharing, which is VNC (`mac-mini:5900`, e.g. with RealVNC Viewer: `winget install RealVNC.VNCViewer`, signed in with the Mac's account).

TestFlight: `scripts/testflight.sh` on the Mac (see the head of the script for the API key of App Store Connect it needs).

| | |
|---|---|
| Bundle | `info.schmoldt.matphoto`, share extension `info.schmoldt.matphoto.share`, app group `group.info.schmoldt.matphoto` |
| iOS | 17 and later, iPhone and iPad |
| Device sign-in | `client: "matphoto-ios"` |
