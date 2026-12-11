<p align="center"><img src="Apps/MatPhoto/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="MatPhoto" width="96"></p>

# MatMobile

> **Moved (11.12.2026):** every app now has a repository of its own, with its history –
> [MatPhotoMobile](https://github.com/Real-TTX/MatPhotoMobile), [MatPaperMobile](https://github.com/Real-TTX/MatPaperMobile) and
> [MatDoMobile](https://github.com/Real-TTX/MatDoMobile) (each `ios/` and `android/`), the shared package [MatKit](https://github.com/Real-TTX/MatKit).
> Work on MatPhoto, MatPaper, MatDo and MatKit goes on there; what is below is the state of the move. MatGate (`feature/matgate`) stays here until it is
> done and then moves to MatGateMobile; after that this repository is archived.

The iOS apps of the Mat family – native SwiftUI, each one talking to its server of the family through the API for apps of that server. They share
**MatKit**: the address of a server, the sign-in of a device (a code confirmed in the browser, no password in the app), the token in the keychain, the
HTTP client with the errors of the Mat APIs, multipart bodies for uploads and the colours of MatUi.

Every app runs on the iPhone and the **iPad**. On the iPad (full screen, a large window, two thirds of a split) a **sidebar** takes the place of the tabs,
as in Photos, Reminders and Files; grids get more columns, forms and settings stay the width of a page, the texts say "iPad". Slide Over, a third of the
screen and an iPhone held across keep the layout of the phone.

## MatPhoto for iOS

<p align="center">
  <img src="docs/images/02-timeline.png" width="190" alt="The photos, day by day">
  <img src="docs/images/03-select.png" width="190" alt="Photos chosen: onto a list, into an album, into the trash">
  <img src="docs/images/05-info.png" width="190" alt="Stars, flag and colour of a photo">
  <img src="docs/images/11-explore.png" width="190" alt="Explore: favourites, places, countries, types – every heading opens all of it">
</p>

<p align="center">
  <img src="docs/images/13-backup.png" width="190" alt="The backup to a MatPhoto and a NAS: what waits in MatPhoto">
  <img src="docs/images/13b-sort-review.png" width="190" alt="Sorting the backup into albums: the review of the import">
  <img src="docs/images/15b-target-what.png" width="190" alt="What is backed up: albums of the iPhone, videos, screenshots">
  <img src="docs/images/14-history.png" width="190" alt="The runs of the backup">
</p>

<p align="center">
  <img src="docs/images/07b-add-menu.png" width="190" alt="One + in Albums and Lists: new album, new list, import">
  <img src="docs/images/10b-import-review.png" width="190" alt="The import: the suggested albums">
  <img src="docs/images/12b-places-all.png" width="190" alt="Explore: a tap on Places shows all of them">
  <img src="docs/images/17-nas-setup.png" width="190" alt="Setting up a NAS">
</p>

<p align="center">
  <img src="docs/images/02b-scrubber.png" width="190" alt="The scrubber: months and years at the right edge">
  <img src="docs/images/02c-scrubber-dark.png" width="190" alt="The scrubber in dark mode">
  <img src="docs/images/09-list.png" width="190" alt="A list">
  <img src="docs/images/01-sign-in.png" width="190" alt="Connecting to a MatPhoto">
</p>

The screenshots come from the UI test (`scripts/mac.sh screenshots`) against a test MatPhoto with generated sample photos and a test NAS.

| | |
|---|---|
| **Connections** | Several MatPhotos (servers or accounts) and NAS side by side (Settings). A MatPhoto: its address, then a code you allow in MatPhoto in the browser (signed in there as always, also through MatIdentity); the device appears under *Connected apps* in MatPhoto. A **NAS** ("MatPhoto Light"): a folder of a share over SMB, no server – a target of the backup that MatPhoto or ThixPhoto can open as a library later. |
| **Photos** | Every photo and video of the MatPhoto shown – all its libraries together or the one chosen (the switch at the top left also changes the MatPhoto) –, day by day; loaded once and kept on the iPhone, then kept up to date through the change feed. Thumbnails and previews come developed from the server; a heart on the tile marks a favourite. A long grid has a **scrubber** at its right edge, as in Google Photos: the handle shows while you scroll; dragged, it jumps from month to month (a light tick each), with the month beside it and the years along the edge – a year is tapped too. With VoiceOver it is a control you swipe up and down, month by month. |
| **Select** | *Select* in every grid: the photos chosen go onto a list, into another album (or a new one) or into the trash; in a list they are taken off it. |
| **Albums · Lists** | The folders of the libraries as albums, folders in folders – renamed or into the trash by a long press – and MatPhoto's lists (smart lists by their filter), renamed and deleted here. One **+** at the top right: a new album, a new list, the import. |
| **Import** | MatPhoto's smart import from the iPhone: what **waits** in your import folders (the backups of your devices, your uploads in the web) with one tap, or a folder of a storage; the albums it suggests by time and place checked here – names, on or off, into an album there is already –, then imported; the recent imports. |
| **Explore** | As in the web: the favourites, the people (named here, "who is this?"), places, countries, types (videos, screenshots, selfies …), years, cameras. A tap on a heading ("Places ›") shows all of them in a grid, with a search where there are many. |
| **Viewer** | Swiping, zooming, videos, the heart, the info (stars, flag and colour, the people on the photo, date, camera, exposure, keywords, a map), sharing the original, moving it, onto a list, into the trash. |
| **Trash** | Under Settings, per library: photos brought back, or the trash emptied. |
| **Backup** | The photos of the iPhone – all, or the albums you choose; videos and screenshots or not; from a date – to every **target** switched on: originals, Live Photos with their video under the names the camera gave them; what is there already counts as done. **MatPhoto** = its backup of devices: this iPhone (named in the app) backs up into the import folder of one library (`Imports/Backup <person> <device>`), where the photos **wait** until they are sorted into albums with the review of MatPhoto's import – here (*Sort into albums*), on the page Import in the web, or by MatPhoto itself (*Sort into albums by itself*). A **NAS** gets the same layout: `<folder>/Imports/Backup <device>/2026/2026.12`. MatPhoto through the upload session of iOS (many photos prepared while the app is open, uploaded after it was left; each upload wakes the app for the next ones); a NAS while the app runs, in the background time iOS gives and after *Back up now*, which goes on after the app was left (iOS 26: a continued task with its progress shown by iOS). Every run – why it started, when, what it did per target – is in the **history**; a message after a backup in the background if you like; warnings when Background App Refresh or Low Power Mode stop it. |
| **Tasks** | For an administrator: MatPaper's import rules and groups, export tasks and backups – run now or stop, switch on and off, the dry run, start over, the history with the log of every run, what a rule brought in. Rules are set up in MatPaper's browser. |
| **Share** | *MatPhoto* in the share sheet of every app: the photos and videos shared go into an album you name (of the MatPhoto you choose). |
| **iPad** | The sidebar: Photos, Albums, Lists, Explore, Backup, Settings and – with two or more – the libraries and MatPhotos, one tap each. The grids keep the size of the phone's tiles and show more of them (Large, Medium, Small as on the phone). The info of a photo is a column beside it (the inspector) that stays open while you swipe on; a keyboard: ← → the photo before and after, ⌘I the info, Esc closes. A photo dragged out of a grid goes into another app beside MatPhoto (Mail, Notes, Files) as its original. *An diesem Tag* and *Foto* also come extra large. |
| **Widgets** | *An diesem Tag*, *Foto* and *Sicherung* on the home screen (the first and the last on the lock screen too). *Foto* shows photos by chance, your favourites, or – *Personen, Alben und mehr* – the people, albums, keywords and lists you choose, several of each (only those with all the people together if you like; only favourites; any of them or the newest), a new one every 15 minutes up to once a day: hold the widget, *Widget bearbeiten*. A tap opens the photo. |

Changing anything (marks, albums, lists, the import, the trash) needs the account to be an Editor of the library; the heart and the names of people need
less, as in the web. Needs a MatPhoto with the API for apps (`/api/apps/v1`); favourites, people, explore and the import need the additions of MatPhoto's
`docs/APP-API.md` ("MatMobile") – an older MatPhoto shows the rest and says what needs an update; the backup into MatPhoto needs its backup of devices (MatPhoto `docs/DEVICE-BACKUP.md`).
Languages: German and English (for every other language of the iPhone), chosen in the settings of iOS (Settings › Language in the app opens them).

<p align="center">
  <img src="docs/images/20-widget-edit-1.jpg" width="190" alt="Editing the photo widget: People, albums and more">
  <img src="docs/images/20-widget-edit-2.jpg" width="190" alt="Only favourites, which photos, a new photo every 15 minutes">
  <img src="docs/images/20-widget-selection.jpg" width="190" alt="The widget with an album and a keyword">
</p>

On the iPad (`IPadScreenshotTests`, iPad Pro 11"):

<p align="center">
  <img src="docs/images/ipad/matphoto-01-photos-across-light.jpg" width="400" alt="iPad across: the sidebar beside the photos">
  <img src="docs/images/ipad/matphoto-06-viewer-info-across-dark.jpg" width="400" alt="The viewer with the info beside the photo, dark">
</p>
<p align="center">
  <img src="docs/images/ipad/matphoto-08-photos-upright-light.jpg" width="190" alt="iPad upright">
  <img src="docs/images/ipad/matphoto-07-viewer-info-upright-light.jpg" width="190" alt="The info upright">
  <img src="docs/images/ipad/matphoto-11-backup-upright-dark.jpg" width="190" alt="The backup, a page wide, dark">
  <img src="docs/images/ipad/matphoto-30-narrow.jpg" width="190" alt="A narrow window: the tabs of the phone">
</p>

## MatDo for iOS

<p align="center">
  <img src="docs/images/matdo/02-today.png" width="190" alt="Heute: overdue and today">
  <img src="docs/images/matdo/03-quick-add.png" width="190" alt="The quick add marks what it read: date, time, project, label, priority">
  <img src="docs/images/matdo/08-project.png" width="190" alt="A project with its sections">
  <img src="docs/images/matdo/05-task.png" width="190" alt="The page of a task">
</p>

<p align="center">
  <img src="docs/images/matdo/04-upcoming.png" width="190" alt="Demnächst: the next two weeks">
  <img src="docs/images/matdo/21-schedule.png" width="190" alt="Planen: quick days with their day, calendar, time, repetition">
  <img src="docs/images/matdo/19-swipe-actions.png" width="190" alt="Swipe left: Planen or Löschen">
  <img src="docs/images/matdo/02-today-dark.png" width="190" alt="Heute in dark mode">
</p>

<p align="center">
  <img src="docs/images/matdo/26-view-layouts.png" width="190" alt="Ansicht: a project as a list, a board or a calendar">
  <img src="docs/images/matdo/27-board.png" width="190" alt="A project as a board: a column per section">
  <img src="docs/images/matdo/28-calendar.png" width="190" alt="A project as a calendar: the month with dots, the chosen day, the tasks without a date">
  <img src="docs/images/matdo/29-calendar-week-dark.png" width="190" alt="The calendar's week in dark mode">
</p>

<p align="center">
  <img src="docs/images/matdo/01-welcome.png" width="190" alt="The first start: on this iPhone, no account">
  <img src="docs/images/matdo/16-local-list.png" width="190" alt="A list on this iPhone, its sync with ThixCloud">
  <img src="docs/images/matdo/17-widgets.png" width="190" alt="The widgets: Today, Upcoming, Add task">
  <img src="docs/images/matdo/18-widgets-lock.png" width="190" alt="The lock screen: inline, circular, rectangular">
</p>

The phone app of [MatDo](https://github.com/Real-TTX/MatDo) – its sister on Windows and macOS is ThixDo. A list lives **on this iPhone**
(one tap at the first start, no account) – and, if you switch it on, syncs with **ThixCloud** (then it is the same list as ThixDo's on your computers) –
or on your own **MatDo** server (with its teams and its quick add); you can have several and switch at the top left. One line becomes a task, read as MatDo reads it – German and English, dates, times, repetitions, `#Projekt`, `/Abschnitt`, `@label`,
`p1`–`p4`, `{Frist}` and your keywords –, with what it read marked in the text. Heute, Demnächst, Eingang, Projekte with sections and sub-tasks, labels,
filters, search and Erledigt; swipe right to complete, left to schedule (*Planen*: today, tomorrow, later this week, the weekend, next week – each with its day –, any day in the calendar, a time, a repetition) or delete, a long press for the menu. Everything works offline and goes up when
the network is back (nothing is made twice, nothing is overwritten silently). Reminders at the time of a task with "Erledigt" and "Morgen"; the number of
what is due on the icon if you like. Widgets for the home and lock screen (Today, Upcoming, a project or a label – check a task off
right there), "Add task" in Control Center, and Siri: "Aufgabe zu MatDo hinzufügen". The screenshots come from the UI test against a list in memory (`APP=MatDo scripts/mac.sh screenshots`).

| | |
|---|---|
| Bundle | `info.schmoldt.matdo`, app group `group.info.schmoldt.matdo` |
| Sign-in | none for a list on this iPhone; for its sync in the browser: ThixCloud app `do`; MatDo client `matdo-ios` |
| Widgets | `info.schmoldt.matdo.widgets` (same app group) |

**On the iPad** the tabs become a sidebar as in Reminders: Heute, Demnächst and Eingang with their numbers, Suche, the projects, labels and filters
(each folds), Erledigt, the settings; the lists of the account at the top. A task opens in a column at the right, beside the list, a board or a
calendar – which keep the whole width while none is open. A task dragged onto a project, a label, Heute or Eingang of the sidebar goes there. The
calendar's month shows the titles of the tasks in its days with the chosen day beside it. A keyboard: ⌘N a new task (with the defaults of the page),
⌘F the search, ⌘1–⌘5 Heute, Demnächst, Eingang, Projekte, Suche. The task widget also comes extra large.

<p align="center">
  <img src="docs/images/ipad/matdo-02-task-across-light.jpg" width="400" alt="iPad across: the sidebar, Heute and a task in the column at the right">
  <img src="docs/images/ipad/matdo-08-calendar-across-light.jpg" width="400" alt="A project as a calendar: the titles in the month, the day beside it">
</p>
<p align="center">
  <img src="docs/images/ipad/matdo-07-board-across-dark.jpg" width="400" alt="A project as a board, dark">
  <img src="docs/images/ipad/matdo-05-quick-add-across-light.jpg" width="400" alt="⌘N: the quick add">
</p>
<p align="center">
  <img src="docs/images/ipad/matdo-03-task-upright-dark.jpg" width="190" alt="Upright: the task over the list, dark">
  <img src="docs/images/ipad/matdo-09-calendar-upright-light.jpg" width="190" alt="The calendar upright">
  <img src="docs/images/ipad/matdo-30-narrow.jpg" width="190" alt="A narrow window: the tabs of the phone">
</p>

## MatPaper for iOS

<p align="center">
  <img src="docs/images/matpaper/10-documents.png" width="190" alt="The documents: first page, correspondent, day, tags, amount">
  <img src="docs/images/matpaper/14-document.png" width="190" alt="A document: its first page and its filing">
  <img src="docs/images/matpaper/20-inbox.png" width="190" alt="The inbox: what waits to be confirmed">
  <img src="docs/images/matpaper/33-confirm.png" width="190" alt="Confirming: the filing and the storage location">
</p>

<p align="center">
  <img src="docs/images/matpaper/30-scanner.png" width="190" alt="The scanner: the document outlined live, taken once it holds still">
  <img src="docs/images/matpaper/31b-page-editor.png" width="190" alt="A page: its corners, its look">
  <img src="docs/images/matpaper/31-upload.png" width="190" alt="The pages and the title read on the iPhone">
  <img src="docs/images/matpaper/34-swipe-block.png" width="190" alt="The inbox: delete and block in one swipe">
</p>

<p align="center">
  <img src="docs/images/matpaper/21-inbox-review.png" width="190" alt="The review of the inbox: one document after the other, the decisions at the bottom">
  <img src="docs/images/matpaper/11b-search-names.png" width="190" alt="Typing offers the tags of that name as filters">
  <img src="docs/images/matpaper/70-tasks.png" width="190" alt="MatPaper's import rules and exports">
  <img src="docs/images/matpaper/15-quicklook.png" width="190" alt="The PDF in QuickLook">
  <img src="docs/images/matpaper/16-edit.png" width="190" alt="Editing the filing">
  <img src="docs/images/matpaper/50-widgets.png" width="190" alt="The widgets: the inbox and Scan">
</p>

<p align="center">
  <img src="docs/images/matpaper/60-library.png" width="190" alt="A library of ThixPaper on a NAS">
  <img src="docs/images/matpaper/61-library-search.png" width="190" alt="The search finds a word of the recognised text">
  <img src="docs/images/matpaper/67-library-inbox-scan.png" width="190" alt="A scan in Eingang of the library, with its title">
  <img src="docs/images/matpaper/69-library-setup.png" width="190" alt="Adding a library on a NAS">
</p>

The phone app of [MatPaper](https://github.com/Real-TTX/MatPaper), the self-hosted document archive – its sister on Windows and macOS is ThixPaper.

| | |
|---|---|
| **Connections** | One or more MatPapers: the address, then a code you allow in MatPaper in the browser (signed in there as always, also through MatIdentity); the iPhone appears under *Account → Connected apps* as "MatPaper (iOS)". |
| **Documents** | Search over text and title (a number finds the archive number); typing offers the tags, correspondents, types and projects of that name as filters, a bar above the list browses all of them with their numbers and holds the most used tags; filters as in the web (correspondents, type, tags – any or all –, project, a span of days), the order (added, date, title, amount, archive number). A document: its first page – a tap opens the file in QuickLook –, the filing – its correspondent, type, project and each tag open the documents that have it –, the invoice facts, the recognised text; edit the filing (new correspondents and tags made on the way), share the original or a public link, analyse again, delete (or delete and block). |
| **Inbox** | One document after the other: a tap starts the review – a larger first page, MatPaper's filing and suggestions, and at the bottom *Confirm*, *Edit*, *Ignore*, *Delete and block*; each decision brings the next document at once (ignoring and deleting can be undone for a few seconds). What waits, with MatPaper's suggestions (a correspondent found in the text, a new one, the archive number on the label) – a tapped one is checked and shows under *Confirming files it as*, a second tap puts it back; *Check and confirm* files it into a storage location; a swipe confirms, ignores, deletes – or **deletes and blocks**, so an import never brings the same file in again; the ignored ones and back. |
| **Scan** | The tab opens the camera at once. MatPaper's own scanner finds the document live, outlines it and takes the page by itself once it holds still – then the next sheet; each page straightened, as a document, photo, gray or black and white. Before the upload every page can be cut by its corners, turned, moved or deleted, more pages added. Photos (one PDF) and files of Files too – into the inbox, the title read from the first page on the iPhone. Uploads go through a queue: offline they wait, and they go on after the app was left. |
| **Share** | *MatPaper* in the share sheet of every app: PDFs and pictures into the inbox. |
| **Offline** | The lists and every document opened stay on the iPhone. |
| **Library on a NAS** | A library of ThixPaper in a folder of your NAS (SMB), no server: the documents with their `.matpaper.json`, the search also in the text ThixPaper recognised, its saved searches, ThixPaper's thumbnails; scans go into its `Eingang/` with their title, and ThixPaper takes them over; delete and block as in ThixPaper (its trash and blocklist). Filing stays with ThixPaper. |
| **Widgets** | The inbox (how many wait, the newest), *Scan* on the home screen and in Control Center. |
| **iPad** | A sidebar (Dokumente, Eingang, Scannen, Aufgaben, Einstellungen) and, for the documents and the inbox, three columns as in Mail: the list and the document beside it. A document waiting opens its review there; *Einzeln durchgehen* puts the sidebar and the list aside, so the file itself (a PDF to scroll and zoom) stands large beside MatPaper's suggestions and the decisions. Held upright the list and the document; the sidebar comes in by its button. The scanner follows the iPad's orientation (the camera's picture, the outline and the page are turned with it). Settings and tasks a page wide. A library on a NAS gets the sidebar too. |

What changes anything needs a MatPaper whose `/me` lists `filing` (an older one is shown read-only) and a key that may write – the device key may.
The screenshots come from the UI test against a test MatPaper with invented letters (`APP=MatPaper scripts/mac.sh screenshots`).

| | |
|---|---|
| Bundle | `info.schmoldt.matpaper`, share extension `info.schmoldt.matpaper.share`, widgets `info.schmoldt.matpaper.widgets`, app group `group.info.schmoldt.matpaper` |
| Sign-in | MatPaper's `/api/v1/device/start` + `poll`, client `matpaper-ios` |

On the iPad (`IPadScreenshotTests` against the test MatPaper):

<p align="center">
  <img src="docs/images/ipad/matpaper-01-documents-across-light.jpg" width="400" alt="iPad across: the sidebar, the documents and the one chosen">
  <img src="docs/images/ipad/matpaper-06-review-across-light.jpg" width="400" alt="The review one by one: the file large, the facts and decisions beside it">
</p>
<p align="center">
  <img src="docs/images/ipad/matpaper-05-inbox-across-dark.jpg" width="400" alt="The inbox with its review beside the list, dark">
  <img src="docs/images/ipad/matpaper-03-tasks-across-light.jpg" width="400" alt="MatPaper's tasks, a page wide">
</p>
<p align="center">
  <img src="docs/images/ipad/matpaper-02-documents-upright-dark.jpg" width="190" alt="Upright: the list and the document, dark">
  <img src="docs/images/ipad/matpaper-07-review-upright-light.jpg" width="190" alt="The review upright">
  <img src="docs/images/ipad/matpaper-30-narrow.jpg" width="190" alt="A narrow window: the tabs of the phone">
</p>

## MatGate for iOS

<p align="center">
  <img src="docs/images/matgate/10-library.png" width="190" alt="The connections: favourites, on this device, a Matgate">
  <img src="docs/images/matgate/30-session.png" width="190" alt="A session: the remote desktop with the toolbar">
  <img src="docs/images/matgate/31-keyboard.png" width="190" alt="The keyboard with the key bar: Esc, Tab, Strg, Alt, Windows">
  <img src="docs/images/matgate/34-session-across.png" width="190" alt="A session held across">
</p>

<p align="center">
  <img src="docs/images/matgate/01-welcome.png" width="190" alt="The first start: start on this device or sign in with Matgate">
  <img src="docs/images/matgate/11-library-matgate.png" width="190" alt="The connections of a Matgate">
  <img src="docs/images/matgate/14-form.png" width="190" alt="A connection: RDP or VNC, host, user, password in the keychain">
  <img src="docs/images/matgate/33-display.png" width="190" alt="Quality and resolution of a session">
  <img src="docs/images/matgate/17-sessions.png" width="190" alt="The open sessions">
  <img src="docs/images/matgate/18-settings.png" width="190" alt="The settings: Matgate, touch, keyboard">
</p>

<p align="center">
  <img src="docs/images/matgate/41-terminal.png" width="190" alt="An SSH terminal with the key bar: Esc, Tab, Ctrl, Alt, arrows">
  <img src="docs/images/matgate/40-host-key.png" width="190" alt="An unknown SSH host key: its SHA-256 fingerprint, trust on first use">
  <img src="docs/images/matgate/46-form-ssh.png" width="190" alt="An SSH connection: user, password, a key file in the keychain">
</p>

The remote desktop client of the gate family – what ThixGate is on Windows and macOS, and Matgate in the browser – for the iPhone and the iPad. RDP and
VNC with our own engines (Swift ports of Matgate's engine, `Packages/MatRemote`), first **without any server**: the connections and their passwords stay
on the device; a **Matgate** is an add-on – its connections beside your own, their sessions run on Matgate and its passwords stay there. The concept:
[docs/MATGATE.md](docs/MATGATE.md).

| | |
|---|---|
| **Library** | Folders and connections (RDP, VNC, SSH) on this device in ThixGate's `library.json` format – ThixGate's other protocols are kept and shown, not opened. Favourites, a search over everything, context menus and swipes. |
| **Matgate** | Sign in with a code you allow on Matgate's page (`/app/device`) – tried live against a test Matgate; its library (read again only when it changed, the address checked at `/health` first) as a section of its own, folders included. A Matgate that signs the device out drops its connections here. |
| **Sessions** | One per connection, several at once; full screen on the iPhone, in the sidebar or in a window of its own on the iPad. The picture drawn with Metal, touch as a trackpad or a finger, the key bar with Ctrl/Alt/Win/Esc/F-keys, a hardware keyboard, mouse and trackpad on the iPad, the clipboard both ways; certificates trusted on first use; reconnects after a lost network or the background. |
| **Engines** | `Packages/MatRemote`, Swift ports of Matgate's `Mat.Remote` with its unit tests: `MatRemoteCore` (the contract, the framebuffer, TCP with STARTTLS through Network.framework, keys, touch, reconnecting), `MatRDP` (NTLM/CredSSP, bitmaps, orders, channels, the RDP client), `MatVNC` (RFB 3.3–3.8, VeNCrypt, Tight/ZRLE …), `MatgateScreen` (a session on Matgate). Tested with `swift test` on the Mac, live against throwaway xrdp, FreeRDP (NLA), TigerVNC and Matgate. |
| **Terminal (SSH)** | An SSH connection on this device opens a terminal (SwiftNIO SSH + SwiftTerm): password or key (Ed25519, ECDSA; OpenSSH files with a passphrase), the host key trusted on first use, the key bar with Esc/Tab/Ctrl/Alt/arrows, the size following the screen. Not yet through Matgate (its app API has no terminal for a device) and no RSA keys – docs/MATGATE.md › 16. |
| **Settings** | Matgate accounts, touch, keyboard, clipboard, the certificates this device trusts (trust on first use), the licences. |

**On the iPad** the tabs become a sidebar: the open sessions, favourites, the folders on this device and one section per Matgate. A session shows
beside the sidebar with its sessions as tabs above it, or in a window of its own (Stage Manager, an external display); a mouse, trackpad and hardware
keyboard work as on a computer (⌘ as Ctrl, chosen in the settings).

<p align="center">
  <img src="docs/images/ipad/matgate-04c-tabs-light.jpg" width="400" alt="iPad across: the sidebar and two sessions as tabs">
  <img src="docs/images/ipad/matgate-01-library-across-light.jpg" width="400" alt="The connections in the sidebar and a folder">
</p>
<p align="center">
  <img src="docs/images/ipad/matgate-03-matgate-across-dark.jpg" width="400" alt="The connections of a Matgate, dark">
  <img src="docs/images/ipad/matgate-05-session-upright-dark.jpg" width="300" alt="A session upright, dark">
</p>
<p align="center">
  <img src="docs/images/ipad/matgate-40-terminal-across-light.jpg" width="400" alt="iPad across: a desktop and an SSH terminal as tabs">
  <img src="docs/images/ipad/matgate-41-terminal-upright-dark.jpg" width="300" alt="The terminal upright, dark">
</p>

The screenshots come from the UI tests with an invented library (`MATGATE_DEMO=1`, a drawn desktop); the sessions themselves are tested live against
xrdp, a FreeRDP server with NLA, TigerVNC and a test Matgate.

| | |
|---|---|
| Bundle | `info.schmoldt.matgate`, app group `group.info.schmoldt.matgate` |
| Sign-in | Matgate's `/app/api/device/start` + `poll`, client `matgate-ios` |
| iOS | 17 and later, iPhone and iPad (Stage Manager windows, hardware keyboard and mouse) |
| Tests | `APP=MatGate scripts/mac.sh test` (with `MATGATE_SERVER` + `MATGATE_TOKEN` of a test Matgate also live), `scripts/mac-package.sh MatRemote test` for the engines |

## Building

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); it is not committed.

```bash
brew install xcodegen
bash scripts/build.sh test          # on the Mac: MatKit + MatPhoto's unit tests in the simulator
bash scripts/build.sh run           # builds, installs and starts MatPhoto in the simulator
APP=MatDo bash scripts/build.sh test   # the same for MatDo (every command takes APP)
APP=MatPaper bash scripts/build.sh test   # and MatPaper
APP=MatGate bash scripts/build.sh test    # and MatGate
```

From the PC (Git Bash) on the Mac mini in the network (`ssh mac-mini`):

```bash
scripts/mac.sh test
MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=mpa_… scripts/mac.sh screenshots && scripts/mac.sh fetch-screenshots
```

Trying the app yourself in the simulator: `MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=mpa_… scripts/mac.sh run` installs and starts it signed in (without
the two it starts at the sign-in). Simulator.app (from Xcode 27 on DeviceHub) opens on the Mac's screen – a user must be signed in there; from Windows you see and use it through
Screen Sharing, which is VNC (`mac-mini:5900`, e.g. with RealVNC Viewer: `winget install RealVNC.VNCViewer`, signed in with the Mac's account).

TestFlight: `scripts/mac.sh archive` checks MatPhoto as it ships (Release, unsigned), `scripts/mac.sh testflight` signs and uploads it – the account,
the API key of App Store Connect and every step: [docs/RELEASE.md](docs/RELEASE.md).

| | |
|---|---|
| Bundle | `info.schmoldt.matphoto`, share extension `info.schmoldt.matphoto.share`, app group `group.info.schmoldt.matphoto` |
| iOS | 17 and later, iPhone and iPad |
| Device sign-in | `client: "matphoto-ios"` |
| Maker | Matthias Schmoldt – the seller in the App Store and its copyright (matthix.de comes later) |
