# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code.

> **Archived 13.12.2026.** Every app lives in a repository of its own: MatPhotoMobile, MatPaperMobile, MatDoMobile, MatGateMobile (each `ios/`),
> the package MatKit. Work there; nothing here is built or released any more.

## What this is

The iOS apps of the Mat family (native SwiftUI, iOS 17+). Each app talks to its server of the family through the server's API for apps with a token of the
device sign-in; nothing here has its own backend. Shared code is the Swift package **MatKit** (`Packages/MatKit`): `MatServer` (addresses), `MatClient`
(HTTP: get/post/put/call/delete, `MatAPIError` from `{ "message", "field" }` or the platform's `{ "errors": { "<field>": "<message>" } }`), `DeviceSignIn` (`device/start` + `device/poll`, RFC 8628 in short),
`KeychainStore`, `MultipartBody` (+ streaming `Writer`), `MatAppHeader` (the head of the settings of every app, as the head of the menu of the PWAs: the logo – the app icon as the image set `Logo`, rounded like iOS –, the name, small lines below: version and the list/connection shown), `MatTheme` (`orchid` #b81f8a only as a FILL with white on it; `orchidText` for text, symbols and the tint – #7d0e5c light, #ff9ad8 dark: readable on the glass of iOS 26; the asset AccentColor the same, the launch screen `LaunchBackground` #b81f8a; the task family: `doRed` #d03d33 as a fill, `doRedText` #a8261e light / #ff8f85 dark; the paper family: `paperGreen` #268538 as a fill, `paperGreenText` #1b6b2d light / #7fd98f dark), `JSONValue` (any JSON kept as it came: unknown fields survive, whole numbers stay `Int64` – MatDo's revisions are ticks –, `null` is written, for a `PATCH`), `ISODate` (moments of .NET with seven digits of a second), and **`MatCloudClient`** – MatCloud's protocol for an app without a module of its own (MatCloud `src/MatCloud.Contract`, `docs/CONTRACT.md`): the sign-in in the browser for ONE app (`startLink` → `code` + `verificationUrl`, `waitForLink` polls `link/poll` until `Approved`/`Denied`/`Expired`), `account`, `logout`, the general sync (`changes`/`allChanges` – `latest` is the revision of the last item of a set –, `wait` (long poll ≤ 30 s), `push` cut into batches of ≤ 200 items and ≤ 24 MB, data over 2,000,000 characters left out), every request with `X-MatCloud-Protocol: 1` and the user agent `<App>/<version> (ios)`. MatKit has no UIKit and no localisation (the apps say its errors in their language).

**iPhone and iPad** (user 11.12.2026: "dass die apps auch mobile und tablet funktionieren"): every screen is built for both. MatKit's `MatLayout`
(`Sources/MatKit/MatLayout.swift`): `@WideLayout var wide` = horizontal AND vertical size class regular – an iPad in full screen, a large window, two
thirds of a split; an iPhone held across is wide but low and stays the phone, so do Slide Over and a third of the iPad. Wide: a `NavigationSplitView`
with a sidebar instead of the `TabView` (the pages are the tabs' views, each with its own `NavigationStack`; held upright iPadOS 26 keeps the sidebar
beside the page too), forms and lists of settings no wider than a page (`.matReadableWidth()` after a `Form`/`List`: `MatLayout.readableWidth` 680
centred by `safeAreaPadding` – NOT `contentMargins`: on iPadOS 26 the page reaches under the floating sidebar, whose safe area swallowed the leading
margin; the width measured is `size.width`, which already leaves the sidebar out), grids more columns of the phone's tile size (`MatLayout.columns`:
4 → 8 upright, 11 across). A narrow window keeps exactly the phone's layout. Sheets are form sheets on the iPad by themselves. **Texts that name the
iPhone** say "iPad" there: `node scripts/device-strings.mjs` writes for every key of a German table whose English text names the iPhone a variant per
device into the stringsdicts of en.lproj and de.lproj (`NSStringDeviceSpecificRuleType`, between `<!-- device: begin/end -->`; format specifiers
work; the folder "iPhone" of a phone's backup is kept) – the code keeps its one key; `check-strings.mjs` says when they are stale. A page that loads in
`.task` must take a cancelled load quietly: the split view makes a detail page anew when it is chosen (on the phone the `TabView` kept it).

### MatPhoto (`Apps/MatPhoto`)

- Server contract: MatPhoto's `/api/apps/v1` (ThixPhoto `docs/MATPHOTO-API.md`, MatPhoto `docs/APP-API.md` with its section for MatMobile; implemented in
  MatPhoto `Services/Apps/AppApiEndpoints.cs`). The app uses `device/*`, `libraries`, `…/media` (pages of 1000), `…/changes?since=`, `…/albums`,
  `…/media/{id}/thumb|preview|original|play`, `POST …/media` (upload); for an Editor `PUT …/media/{id}/marks` (EVERY part of the marks – what is left out is
  emptied; `Marks` keeps them all), `POST …/media/move`, `…/media/trash`, `…/trash` (+ `restore`, `empty`), `POST …/albums` (+ `rename`, `trash`),
  `…/collections` (MatPhoto's lists; `SmartFilter` keeps the filter as it came, `matches` evaluates it like MatPhoto); and the additions for MatMobile
  (`App/Library/PhotoAPI+More.swift`): `PUT …/media/{id}/favorite` + `Media.favorite` (the heart shows only when the media has the field), `explore` (`?all=true`: every place, country and camera),
  `explore/media?scope=`, `people`, `people/{id}/media`, `PUT people/{id}`, `faces/{id}/picture|person|ignore`, `…/media/{id}/people`, `import/sources`,
  `import/sources/{storage}/folders`, `POST import`, `import/{token}` (+ `items/{id}/thumb`, `decide` – errors name `group:<id>` –, `cancel`),
  `import/history`, `import/waiting`; and MatPhoto's **backup of devices** (`App/Library/PhotoAPI+Backup.swift`, MatPhoto `docs/DEVICE-BACKUP.md`, every call
  with the header `X-Mat-Device: <DeviceIdentity.id>`): `PUT|GET|PATCH backup/device`, `POST backup/known`, `POST backup/files` (multipart asset, resource
  `photo|video|pairedVideo`, takenDate, modified, file → `waiting|there`), `POST backup/sort` (→ the token of an import). A 404 of them = an older MatPhoto:
  the view says it needs an update. Ids may come as numbers (`decodeLoose`).
- **Connections** (`Shared/Account.swift`, compiled into the app and the share extension): `Connection` (kind `matphoto` or `nas`, a name, the address; never a
  secret) in the app group's defaults, the token (`token.<id>`) and the NAS password (`password.<id>`) in the keychain with the app group as access group
  (falling back to the app's own keychain when unsigned). `Connections.currentID` = the MatPhoto shown. The single MatPhoto of version 0.1 is taken over
  (`migrate`). `Account` (a MatPhoto with its token, `api`), `NASAccount` (host with an optional port, share, folder, user, password). `AppModel`
  (`MatPhotoApp.swift`): the connections, the MatPhoto shown with its `PhotoLibrary`, `connected` (a sign-in: a new connection, or the one of that server and
  account with the new token), `saved`, `remove` (with its targets). Only NAS: the tabs Backup and Settings. `ImagePipeline.namespace` = the connection
  shown (two MatPhotos may both have a library "1" with a photo "47").
- `App/Library/PhotoLibrary.swift`: snapshots per library (all media + revision + albums + lists, `schema` – an older one is loaded again once) in
  Application Support per connection, a full load the first time, then the change feed (`collectionsChanged` → the lists again); `LibraryIndex` (timeline
  sections, album folders, photos per album, `byID`, lists) built off the main thread from the libraries shown (`filter`: one library or all). Every change
  goes through `PhotoLibrary` (setMarks, setFavorite, move, trash, albums, lists, the trash): the answer goes into the snapshot, then a sync. `items(refs)`
  maps the answers of explore and people to the photos it has.
- **Scrubber** (`App/Views/TimelineScrubber.swift`, in `PhotoBrowser`): the handle at the right edge of a grid of three screens or more with two months
  or more, like Google Photos and the years of MatPhoto's web (`photos.js`, "scrubber"). `ScrubberTrack` reckons where each month starts from the rows of
  each day (square tiles, the header of a day measured) – no layout of the grid, fine with tens of thousands of photos – and scales it to the content
  measured; the months on the last screen share the end. `ScrubberState` (per grid, `@Observable`) gets the scroll geometry (iOS 18
  `onScrollGeometryChange`, iOS 17 the frame of the grid in `.scrollView`); only the scrubber reads it, so the grid is not drawn again while scrolling.
  Shown while scrolling and 1.5 s after; dragged, it jumps with `ScrollViewReader.scrollTo(<day id>, anchor: .top)` to the newest day of the month (a
  `.selection` tick per month), with the month in a bubble and the years along the edge (tapped too; one too close to the one above is left out, the one
  under the handle too). VoiceOver: adjustable (`newer`/`older` step over months sharing the end), actions newer/older year, always shown then. The
  scroll indicator of the system is hidden where it is.
- Views: tabs Photos · Albums (`CollectionsView`: albums | lists) · Explore · Backup · Settings, a `TabView` with a kept selection. `PhotoBrowser` (the grid of
  the timeline, an album, a list, a card of explore, a person: "Select" and the bottom bar – onto a list, `AlbumPicker` to move, the trash, off the list; the
  tab bar hides while choosing), `ViewerView` (the photo live from the library; heart, "…" menu; a video – `VideoPage` – plays in the band between the bars, so the controls of the player are never under them (`ViewerPage.bars`), and with the sound of `.playback` also on silent), `InfoSheet` + `MarksSection` + `FacesSection`,
  `AlbumsView` + `ListsView` (one "+" at the top right: `CollectionsAddMenu` – new album, new list, import; `NewAlbumButton` inside a
  folder; the context menu of a card), `ListDetailView`, `ExploreView` (`FavoritesCard`, `PeopleRow`, every heading an `ExploreHeading` – title and chevron – that opens all of it: `PeopleView` (a grid of `PersonCard`s as MatPhoto's page People – the face in a circle of up to 112 points, the name centred, "who is this?" grey and in italics, the number –, a search with more than 12), `ExploreAllView` (a grid, a search with more than 12, `explore?all=true` for places, countries and cameras); MatPhoto's order, countries only with two or more;
  `CardRow` → `ScopeView`, `PeopleView`, `PersonView`), `ImportStartView` ("Waiting for you": the import folders of the person from `import/waiting`, one tap = an import of that folder) →
  `ImportRunView` (polls every 2 s while MatPhoto works; the review keeps what the person changed), `TrashView`, `LibrarySwitcher` (MatPhotos and libraries; only with two or more), `SettingsView` (connections, `ConnectionView`),
  `NASSetupView` (+ `NASFolderPicker`). `ImagePipeline`: memory + disk (Caches) + network, keyed by `pictureVersion`; a picture with
  `X-MatPhoto-Picture: undeveloped` is shown but never kept; `AuthImage`/`FaceImage` for pictures that are no photo of the library.
- **Backup** (`App/Backup`): `DeviceIdentity` (a stable id in the keychain – it outlives a reinstall –, the name of the device, `folderName` for a NAS).
  `BackupTarget`s (`BackupSettings.swift`: this device in a library of a MatPhoto – one per MatPhoto – or a NAS, each with the albums of Photos chosen
  (empty = all), videos, screenshots, Wi-Fi only, since; `album`/`monthly` of 0.2 are only read; every field may be missing in an older setting), `BackupLedger` per target (append-only log of done files/assets, skipped assets
  with the reason, numbers), `BackupHistory` (the runs: `BackupTrigger` app/manual/refresh/processing/continued/session, per target uploaded, duplicates,
  failed, bytes, errors; a run in the background is kept at its start, even with nothing to do; 300 at most). `BackupService` (one serial queue; `forEachAsset`: all photos or those
  of the albums chosen, newest first): MatPhoto first registers the device (`PUT backup/device`, again when the choice or the name changed; 403/404/409
  of an upload register it once more, then stop with MatPhoto's message), asks once per target what MatPhoto has (`backup/known` in pieces of 1000,
  `ledger.knownChecked`: a new installation uploads nothing twice), then uploads to `backup/files` through the background `URLSession` `info.schmoldt.matphoto.backup` – while the app is open up to `aheadFiles`/`aheadBytes` prepared ahead (the
  session uploads them after the app was left; each finished upload wakes the app for the next), in the background a few; the units handed over are kept
  in `inFlight` (the task list of the session comes late: a unit between read and handed over would be planned twice), the tasks of an earlier start are
  taken over once; 401/403/404 stop until `resume()`, network/5xx retry after 60 s, 400/413/415 skip the asset. **NAS** (`NASBackup.swift`, SMBClient
  pinned to a commit of its main – it sets the file times): one file after the other into `<folder>/Imports/Backup <device>/<YYYY>/<YYYY.MM>` (MatPhoto's layout of import folders) while there
  is time (open, the half minute after leaving through `beginBackgroundTask`, a background task, a continued task), the original written by PhotoKit into a file with the time it was taken, uploaded under a
  hidden name and renamed, the times set again; a file of that name and size there = the same photo (a duplicate), another size gets " (2)";
  `NASError` reads SMBClient's English NT-status sentences. `BackupScheduler`: BGAppRefresh, BGProcessing, and "Back up now" as a
  `BGContinuedProcessingTask` (iOS 26, `…backup.continued.<id>`, registered right before it is submitted; progress = units × 100). A notification after a
  run in the background that uploaded (`BackupTargets.notify`).
- **Numbers of the backup** (`App/Backup/BackupStats.swift`, `App/Views/BackupStatsViews.swift`): `BackupStats` keeps per day (`BackupDay`, `stats.json` in
  the app group, 400 days – the history keeps only 300 runs) the files and bytes uploaded, of them in the background (the app not open), duplicates, failed,
  files per hour (all and background) and per target; `BackupService.record` adds what each change of a run's result added. The speed = the bytes of the
  uploads finished in the last 5 minutes (in memory, three or more). `BackupEstimate` (made in `publish` → `BackupStatus.estimate`): the photos left of
  the target with the most, a photo weighing what its files weighed so far (files per photo × bytes per file; 3 MB before any), ÷ the speed now or else the
  typical one (median of the runs of two weeks with ≥ 20 MB). Views: `BackupEstimateCard` (share done, photos and bytes left, time left and "fertig gegen",
  speed now/üblich) at the top of "Jetzt" on the backup page (→ the history) and of the history; `BackupStatsSections` in the history: tiles Heute,
  Gestern, 7 Tage, Insgesamt, the bars per day (Swift Charts, 7/14/30 days, photos or data, app open | in the background stacked, the average as a line,
  a tapped bar names its day), the hours of the last 30 days, records. "Verlauf leeren" clears both. **Turbo** (`BackupTargets.turbo`, the backup page
  › In the background): while the app is open up to `turboFiles` (1000, `turboBytes` 16 GB) instead of `aheadFiles` (300, `aheadBytes` 4 GB) are
  prepared for the upload session (`keepFree` 5 GB left), which sends `uploadsPerServer` (6) at a time. NAS unchanged. DEBUG: `MATPHOTO_DEMO_STATS=1` = a month of made-up days (`BackupStats.demo`) for the screenshots
  (`test7BackupStats`: 17-backup, 17b–e history, 17f-turbo, light and dark; needs `MATPHOTO_BACKUP_LIBRARY` and the simulator's photos).
- **In the background** (10.12.2026, user: "er macht aber einfach nichts im hintergrund"): two rules of iOS. An upload handed to the background session
  while the app is in the BACKGROUND is discretionary whatever `isDiscretionary` says (it waits, often for the charger and Wi-Fi), and the wakes of the
  session come further apart each time (the rate limiter, reset when the app is opened). So: (1) open, the app hands much to the session (`aheadFiles`
  300 / 4 GB, Turbo more) – not discretionary, it goes on after the app was left; a wake hands over only `parallel`. (2) With time in the background
  (`sendsDirectly`: the half minute after leaving, refresh, processing, the continued task) the app sends itself through a normal `URLSession`
  (`direct`, `TargetState.direct`, `uploadsPerServer` + `parallel` ahead), the same delegate (answers keyed by session and task: `key`); when the time
  ends (`whenSettled` – two quiet seconds first –, `expire`, the continued task's end) `handOver` puts what has not finished into the background session
  (same request, body and ticket; the direct task is cancelled and its end ignored: `moved`). (3) The processing task needs the charger
  (`requiresExternalPower`, iOS runs it far more surely at night), up to an hour. (4) The backup page: `nowSection` right under the numbers – while
  photos are left a big "Im Hintergrund sichern" (the continued task, iOS 26; older: "Back up now" while open), while it runs that it goes on.
  (5) "Was bremst" (`BackupBrakes` – Low Power Mode, Background App Refresh, no network, mobile data with a Wi-Fi-only target, how long ago iOS let it
  run, files with iOS, not at the charger; `BackupBrakesSection`): all of it in the history, only the warnings on the backup page. Test
  `test10BackgroundBackup` (`-SimulateBackground refresh`, needs new photos on the simulator: `simctl addmedia` of copies with bytes appended): the
  big button (20-background), the history (20b), the run of the background task with what it backed up (20c).
- **Schedule** (`App/Backup/BackupSchedule.swift`, `BackupScheduleView`; user 10.12.2026: "MatPhoto sollte das Backup Schedulen können"): `mode`
  automatic (the long task not before 30 min – 15 with photos left –, the refresh not before 15 min) / nightly from `start` (minutes after midnight;
  `nightHours` 6: inside the night with photos left again in 15 min, else the next night) / off (both requests cancelled; open, Back up in the
  background and what lies with iOS still go); `onlyCharging` (default on: `requiresExternalPower` of the long task; the refresh checks the battery
  itself – `allowsShortRun`, also outside the night = nothing), `wifiOnly` (what the app sends in the background: `BackupService.wifiOnly`).
  `BackupScheduler.schedule()` reads it (on leaving the app, at the start of every task, on every change of the page); `planned()` = the pending
  requests of iOS ("nicht vor 01:00" – the simulator has none: "Noch nicht"). The page says honestly that iOS decides the moment. Unit test
  `testTheScheduleAsksIOSForTheNextStartAndTheShortTaskFollowsIt`; screenshots `test11Schedule` (21-schedule, 21b page, 21c at night).
- **One backup at a time** (`App/Backup/BackupWindows.swift`; 10.12.2026, user: "habe ich irgendwie 2 tasks … und wenn ich wieder öffne und wieder auf
  background klicke ist es doppelt im hintergrund"): every tap submitted a new continued task (a new identifier each time) and the run of the app ended
  the continued run on returning, so the button came back and the next tap added one; the Live Activity stood beside iOS's progress. `BackupWindows`
  holds who gives the time – `foreground`, `continued` (one id), `continuedRequested` (a request not started yet, forgotten after a minute or when
  refused), `tasks` (background windows with their end: `leaving`, `refresh`, `processing`) – and the rules: a tap while one is asked for or runs
  submits nothing (`backUpNow` → submit/waiting/running); a second continued task iOS starts anyway is finished at once; a background task while the
  app is open or a continued task runs is finished at once; background tasks share one window, the last to close hands the uploads of the app to iOS
  (`BackupService.settle`/`close`; `expire(trigger)` closes only its own); opening the app closes the windows (their tasks finished) but adopts the
  continued run (`BackupWindows.begins`: a continued run is replaced by nothing, a wake of the session joins whatever runs); the Live Activity hides
  while a continued task runs (`BackupStatus.continuedRunning`). Unit tests `BackupWindowsTests` (every order, also open → background → open →
  background twice). The simulator has no continued tasks (the tap falls back to a run while open): their part is tested only in the model.
- **The backup in the Dynamic Island and on the lock screen** (a Live Activity; `WidgetShared/BackupActivity.swift`: `BackupActivityAttributes` – the
  phase uploading/waiting/done/stopped, done, total, bytes left, speed, `endsAt`, the reason –, `BackupActivityLockView`, `BackupActivityRing`,
  `BackupActivityLines`, `BackupCountdown` (counts down by itself); `Widgets/BackupActivityWidget.swift`: the `ActivityConfiguration` – compact: the
  ring and the percent, expanded: name, percent, title, bar, what is left, speed, the countdown; `NSSupportsLiveActivities`). `App/Backup/BackupLiveActivity`
  (main actor, called by every `publish`): started only with the app open while it uploads with photos left (iOS refuses a start in the background),
  updated by every state – also in the background wakes of the upload session – at most every 5 s per phase (a minute with the same numbers), the stale
  date 15 min ahead; ended when all is done (it stays 15 min) or a target stopped (1 h, with the reason); one activity (an earlier start's extra ones end).
  Its name is "MatPhoto", "NAS" or "N Ziele" – never a connection's name (often a server's address, seen by anyone near the iPhone). Switch
  `BackupTargets.liveActivity` (on by default) under In the background. Unit test in `BackupStatsTests`; screenshots `test8LiveActivity` (18-island,
  18b-island-open – held –, 18c-lock-screen; answers iOS's "Live-Aktivitäten erlauben?"; with `MATPHOTO_DEMO_STATS=1` an activity of an earlier run ends
  first).
- **Rejected** (MatPhoto `docs/INBOX-RULES.md`, step 1: "Abgelehnt" = a throwaway photo, not kept): `Media.isRejected` = `marks.flag == "reject"`;
  `marks.rejectedAt` (MatPhoto's moment of the rejection, its timer counts from it; nil from an older MatPhoto or for a reject of Lightroom) is decoded
  and sent back by `PUT …/marks` only while the flag stays `reject` (`Marks.encode`; `setRejected` leaves the new moment to MatPhoto); `Library.rejectedTrashDays`
  (0 = off, nil = an older MatPhoto). Rejected photos leave the memories: `LibraryIndex.sections` (the timeline) and `favorites` leave them out
  (`LibraryIndex.rejected` has them, newest first), the covers of albums and lists skip them, Explore's cards and a person's photos are filtered on the
  device too (`LibraryIndex.memories`: an older MatPhoto still sends them; a photo rejected meanwhile goes at once). Albums and lists show them dimmed
  (`PhotoBrowser(dimRejected:)`, `ThumbnailTile`); `RejectedToggle` ("Hide rejected", `@AppStorage albums.hideRejected`, one setting for every album and
  list) only where the grid has a rejected photo; a smart list filtered by flag reject shows them as they are. "Reject" / "Undo rejection" (`RejectButton`)
  in the context menu of every tile and the viewer's "…" menu, a thumbs-down in the viewer's bar (an Editor). `RejectedView` (Settings › Libraries,
  below the trash): the rejected photos of the libraries shown from the index on the device (not `explore/media?scope=rejected`: the app has every
  photo), what MatPhoto's timer does (`RejectedTimer.lines`), "Move all to the trash" (asks first; `media/trash` of the photos of writable libraries).
- **Never back up** (MatPhoto `docs/INBOX-RULES.md`, step 2): `NotBackedUp` (`App/Backup/BackupSettings.swift`, app group key `backup.notBackedUp`): albums of Photos and single photos (local identifiers, the newest mark first) never backed up, for EVERY target; `BackupService.forEachAsset` leaves them out (`assetIDs()`: the marks and the photos of the albums, read anew per run); hidden photos are never fetched anyway. The device tells MatPhoto through `PUT backup/device` (`selection.notBackedUp`: album names, at most 5000 ids, `photoCount`, `hidden`; an older MatPhoto that answers 400 `selection…` gets it again without the ids – `withoutPhotoList`). Views (`NotBackedUpViews.swift`): the section "Never back up" of the backup page, `AlbumSelectionView(excluding: true)`, `DevicePhotosView` (the photos of the iPhone, a tap marks one, "Never backed up" shows the marked ones; `DeviceThumbnail`). Screenshot test `test6NeverBackUp` (the simulator needs photos and access: `simctl addmedia`, `simctl privacy … grant photos info.schmoldt.matphoto`).
- **The image model** (MatPhoto `docs/INBOX-RULES.md`, step 4): MatPhoto's server decides; the app edits. `InboxRule.When.similar` (`loose`/`normal`/`strict`) and
  `contents` (words), `InboxRuleSet.imageModel` (`ImageModelState`: enabled, available, done, total – nil from an older MatPhoto); `InboxRulesView` shows
  the switch of the library with the progress (`PhotoAPI.setImageModel`: `PUT inbox-rules { imageModel }`), `InboxRuleEditor` the section "When: the
  image model". Screenshot `15f-inbox-rule-model` of `test5Inbox`.
- **The rules of the inbox and the fates of the review** (MatPhoto `docs/INBOX-RULES.md`, step 3): `ImportItem.fate`/`rule` (`ImportRule`: reason,
  then, dismissed; `isCleanup`), `ImportGroup.fate` (`fate(of:)`: a file's own, else the group's; a group left out only a file's own `discard`),
  `ImportRun.cleanup`/`rejected`/`discarded` – all nil from an older MatPhoto. `ImportRunView`: "What happens" per album (Import as usual / Import,
  but reject / Discard / Leave out), a photo's fate by a long press (`tile`: rejected dimmed with an X, discarded red with a bin), the folded "Tidy up?"
  by reason with Discard/Reject/Keep all and a link to the rules; `ImportDecision.of` sends every group with its fate and every file with a fate or a rule
  (`fate` null = as its group, `dismissed`). `InboxRulesView` (+ `InboxRuleEditor`; Settings › Libraries per writable library, and from "Tidy up?"):
  `GET/PUT libraries/{id}/inbox-rules` (`InboxRule`, `InboxRuleSet` in `App/Library/InboxRules.swift`: only the conditions a rule has are written; a
  404 = an older MatPhoto), reordered by dragging, removed by swiping, "Back to the default" sends `null`. The screenshot test `test5Inbox` needs a
  MatPhoto with step 3 and a folder waiting (the throwaway stack `~/inbox-test` on ve-docker-2, port 14832, rules set by `PUT`).
- **Widgets** (`Widgets/`, extension `info.schmoldt.matphoto.widgets`, app group `group.info.schmoldt.matphoto`): "An diesem Tag" (`MatPhotoMemories`:
  small/medium/large, lock screen circular (the number of photos)/rectangular/inline – words and numbers only: a photo is one colour there and
  would show itself to anyone holding the iPhone), "Foto" (`MatPhotoPhoto`, an `AppIntentConfiguration`:
  `PhotoWidgetIntent` in `WidgetShared/` – by chance, favorites, one album (the widgets of before 10.12.) or **"People, albums and more"** (`.chosen`:
  people, albums, keywords, lists – several each, ANY of them; "All of them on one photo" = the people together; "Only favorites"; "Which photos" any of
  them / the newest) and for all of them **"New photo"** every 15/30 minutes, hour, 3 hours, once a day (`PhotoInterval`; user 10.12.2026: "dass ich
  immer ein neues Foto meiner Familie sehe"); `AlbumEntity`, `PersonEntity`, `KeywordEntity`, `PhotoListEntity` from the feed – compiled into the app too,
  which reads what the widgets show through `WidgetCenter.getCurrentConfigurations` and makes the photos of each `PhotoSelection` (ids sorted: the same
  choice is the same selection; the widget finds its `SelectionPhotos` by it)) and "Sicherung" (`MatPhotoBackup`: small/medium, lock screen circular/
  rectangular/inline). They read what the app leaves in the app group (`Shared/WidgetData.swift`, `Widgets/` in the container): `feed.json`
  (`PhotoFeed` of the MatPhoto shown: memories of the next 8 days – that day of the year in earlier years, else the week around it, at most 6 spread over
  the years, favorites and stars first –, 12 favorites, 12 by chance, every album with a few photos, the named people (`people`, `WidgetPeople`: read again after an hour,
  their photos – `people/{id}/media` – after ten minutes; offline the selection of the feed before stays), the keywords (500, most used first), the lists,
  and 24 photos of each selection a widget shows (`WidgetFeedBuilder.photos(of:)`: rejected ones never); `DailyPick` = a choice that changes once a day,
  FNV-1a), the pictures (`Pictures/<sha of connection/library/media/pictureVersion>.jpg`, a preview made ≤ 1024 px) and `backup.json` (`BackupSummary`,
  written by `BackupService.publish` through `BackupWidgetFeed` when it changed, a reload at most every 10 s). `WidgetFeed` (app) makes the feed 3 s after
  every change of the index (`PhotoLibrary.onChange`), flushes it when the app is left, prepares the pictures (from `ImagePipeline`, three at a time),
  removes the others and reloads the timelines; again whenever the app comes to the front (`activated`: a widget set to other photos meanwhile –
  until then it says "MatPhoto öffnen"); no MatPhoto → the feed is removed ("Nicht verbunden"). Only a photo of an album the app has not prepared
  is fetched by the widget itself (`WidgetPictures.fetch`, the token of the keychain group, ≤ 6 in ≤ 8 s). Timelines: **6 entries**, one per interval (`PhotoTimeline.moments`; every 15 minutes = a new
  timeline every 1.5 hours, some 16 a day; memories every hour), the photo of each by `slot` (the interval counted on, also across midnight) – a day of
  large photos made a timeline archive of 13 MB, which WidgetKit refuses: the placeholder shows, each picture decoded no larger than its cell
  (`WidgetImage.load(filling:)` – more pixels than the cell are refused as well). A tap opens `matphoto://photo?connection=…&library=…&media=…` (the
  viewer over the tabs, among the photos of the timeline, once the library has the photo; another MatPhoto is shown first) or `matphoto://backup`
  (`WidgetLink`, `CFBundleURLTypes`). The entries and views (`PhotoEntry`, `PhotoEntryView`, `BackupEntryView` … with `forcedFamily`) are in
  `WidgetShared/` (also in the app); `Widgets/` keeps the providers and configurations. Locked (StandBy shows the home widgets): the photos, the name of
  an album, of a target and why the backup stopped are `.privacySensitive()`; dimmed (always-on, `isLuminanceReduced`) the second lines are white, not
  grey (`secondaryUnlessDimmed`); on the lock screen times are short ("vor 5 Min."). `WidgetGallery` (DEBUG, `MATPHOTO_WIDGET_GALLERY=1|2|3`) draws the
  lock screen on a light and a dark wallpaper, dimmed, tinted and locked (`.redacted(reason: .privacy)`) with the real feed – the one colour of the lock
  screen and the tint only roughly. Strings in `Widgets/de.lproj` (+ stringsdicts) and, as the views are in the app too, in the app's; the header of
  the widget is "Photo backup" (Fotosicherung: "Backup" is the tab, Sichern).
- `ShareExtension`: uploads in the foreground with progress (no background session) into a MatPhoto chosen among the connections; album remembered.
- **iPad** (`App/Views/PhotoSplitView.swift`): `MainView` shows `PhotoSplitView` when wide – the sidebar `PhotoSidebar` (Photos, Albums, Lists – the
  segment `albums.segment` of the phone's switch –, Explore, Backup, Settings, a section MatPhoto with two or more and Libraries with two or more: a tap
  shows that one with its photos, a checkmark on the one shown; ids `sidebar.<tab>`), the detail the page of the tab (`tab` is kept when the window
  changes between wide and narrow). `PhotoBrowser` measures its width: `MatLayout.columns(columns, width:)` when wide (Large/Medium/Small stay the
  phone's sizes; the scrubber gets the same columns); tiles `.hoverEffect(.highlight)`; `PhotoDragSource` (wide, not while choosing): a tile dragged
  out gives its original as a file (`NSItemProvider.registerFileRepresentation`, downloaded only when dropped, under its file name). `ViewerView`:
  the info a sheet on the phone, when wide the `.inspector` beside the photo (`InfoSheet(onClose:)`; it stays open while swiping; upright iPadOS lays
  it over the photo); keys ← → (`step`), ⌘I the info, Esc closes. Every `Form`/`List` page has `.matReadableWidth()`. Widgets "An diesem Tag" and
  "Foto" also `.systemExtraLarge` (iPad only: the photo left, up to four beside it). The share extension is iOS's sheet: on the iPad a form sheet.
  `ExploreView.load` ignores a cancelled load (it showed "Abgebrochen" on the iPad).
- Views of the device backup (`DeviceBackupViews.swift`): `DeviceNameSection`, `WaitingRow` + `SortBackupSheet` (`backup/sort` → `ImportRunView`),
  `AlbumSelectionView` (albums and smart albums of Photos); the backup page shows "Waiting in MatPhoto" per MatPhoto target (`refreshDevices`).
- Strings: English keys in the code, German in `Resources/de.lproj` (app) and `ShareExtension/de.lproj` (extension), "du" like MatPhoto. English is the
  development language and the fallback of every other language; plurals in `Localizable.stringsdict` of `en.lproj` and `de.lproj` ("1 photo", "1 Foto");
  Settings › Language opens the settings of iOS. `node scripts/check-strings.mjs` lists the texts of the code without a German key – run it before a commit.
  Add every new key to both German files that need it; never `Text(flag ? "a" : "b")` (ambiguous: `String(localized:)` in both branches). The same English word in two meanings
  needs two keys ("Share" = Teilen, "Shared folder" = Freigabe).

### MatDo (`Apps/MatDo`)

The phone app of MatDo (as the MatPhoto app is MatPhoto's); ThixDo is the desktop app of the same task family (this app was called ThixDo too until
10.12.2026). The shared docs are ThixDo's `docs/CONCEPT.md`, `FORMAT.md` (the records = cloud items = MatDo's bodies) and `MATDO-API.md` (MatDo's
`/api/apps/v1`; MatDo `docs/APP-API.md`). Bundle `info.schmoldt.matdo`, app group `group.info.schmoldt.matdo` (also the keychain access group),
MatCloud app id `do` (the cloud data of the task family, shared with ThixDo; contract 1.26.0, branch `register-thixdo` of MatCloud), MatDo client
`matdo-ios` (MatDo names it "MatDo für iPhone" and still accepts the old `thixdo-ios`). User agent `MatDo/<version> (ios)`. One extension: the widgets (`MatDoWidgets`, below).

- **Connections** (`Shared/Account.swift`): two kinds (user 10.12.2026: "Lokal ist immer der Sync zur ThixCloud – nicht separat führen"):
  `local` = a list on this iPhone, optionally **synced with ThixCloud** (`server` = the cloud, default https://cloud.thixapps.de, + `accountName`; empty =
  not synced; `syncsWithCloud`) – like a folder of ThixDo on the desktop that MatCloud mirrors; and `matdo` (a server: the server is the truth). Several
  local lists; at most ONE per cloud account syncs (FORMAT.md: an account has one cloud list; `isSameCloudAccount`). A `matcloud` connection of 0.1 is read
  as `local` with the sync on (`wasCloudList`; `Connections.stored` moves its snapshot into the folder of the local lists and saves – same id, same token,
  same cursor: nothing is downloaded again). Name, address and account in the app group's defaults; the token in the keychain (`token.<id>`, the app
  group as access group); never a secret in anything that syncs. `Connections.deviceName` (Settings › This device) is `updatedBy` of what this iPhone saves.
- **Records** (`Shared/Model`): `DoProject`, `DoLabel`, `DoTask`, `DoSettings` keep the JSON they came as (`fields: [String: JSONValue]`) and read it
  through typed properties – a newer client's fields survive; `formatVersion` above 1 = shown, not changed. `LocalDate`/`LocalTime` are the floating days and
  times of MatDo, pure arithmetic (`dayNumber` as .NET's). `ListData` = a list (projects, labels, tasks, settings) with MatDo's rules of a check-off
  (`TaskService.CompleteAsync`: a repeating task moves on with its deadline, opens its sub-tasks, is completed past its end; every check-off a `completions`
  entry, newest first, 100 at most), reopen (the newest one back), delete and move (sub-tasks along), `setDue` (none clears time and repetition).
  `Merge.merge(base:mine:theirs:)` = CONCEPT.md › Conflicts (what this save changed against its base wins, the rest from the newer version, `comments`/
  `completions` by their ids).
- **Parser** (`Shared/Parsing`): `QuickAddParser` and `Recurrence` are PORTS of MatDo's `Services/Parsing/QuickAddParser.cs` and `Services/Recurrence.cs`
  (change all three: MatDo, ThixDo desktop `ThixDo.Core/Parsing`, here). The patterns are MatDo's, written as .NET patterns: `NetRegex` gives the groups that
  share a name in .NET (`bang`, `wdows`, `mday` …) names of their own for ICU and reads them back as one; positions are UTF-16 offsets as in C#.
  `Tests/QuickAddParserTests.swift` carries MatDo's `QuickAddParserTests` and `RecurrenceTests` with the same expected results (Monday 19 Oct 2026, 10:00).
  `RecurrenceText` = MatDo's `Recurrence.Describe` (its texts `Recurrence.*` as keys), `DayText` the dates in words.
- **Lists on this iPhone** (kind `local`): the first start offers "Auf diesem iPhone loslegen" first (`WelcomeView`, one tap = `AppModel.startLocal`,
  named "Mein iPhone", Heute opens), then "Mit ThixCloud anmelden" (a new local list with the sync on at once) and "MatDo-Server verbinden"; Settings ›
  Lists adds the same three. `LocalListView`: name, tasks, the switch "Mit ThixCloud synchronisieren" (on = `SignInView(target: .cloud(listID:))`, the
  sign-in in the browser → `AppModel.linkCloud`; off = `unlinkCloud` after a question: the device signs out of the cloud (`logout`), token and link go,
  the list stays as it is), with the sync on the account, last sync, changes waiting, "Sync now"; delete (asks; the file goes – with the sync on the cloud
  list stays). `linkCloud`: the same list again = only the new token; another list already synced with that account = `LinkError.accountTaken` (the new
  token is signed out again, the sheet names that list); else `ListStore.prepareCloudLink` marks every record to be pushed without a base (the pull merges
  what the cloud has of the same record per field, this device's fields win) – the settings and an inbox without sections only if the cloud has none
  (`ListSnapshot.linkBasics`, decided after the first pull: the account's keywords stay) –, then the store with the sync on reads that file. A new list
  with the sync on makes no inbox/keywords before the cloud was read (`ensureBasics` after the pull). Not synced, the store is the same without the sync:
  `keepsRecords` (every local list) changes the records themselves, `dirty()` marks nothing, `sync()` only says `.ok`, no live loop; its basics (inbox
  `inbox`, MatDo's keywords) are made when the store is created. Deletes made while the sync was off are not taken to the cloud when it is switched on
  again (the records come back down). The snapshot (`ListSnapshot`, the records of FORMAT.md) of every local list lies in the app group:
  `Library/Application Support/Lists/<id>.json` (`ListStore.localFolder`; the app's own folder without an app group; MatDo lists stay in the app's own
  Application Support). Writes are chained (`writing`), `flush()` waits for them, `forget()` deletes the file and stops every later write.
- **Store** (`Shared/Sync/ListStore.swift`, one per connection, all of them loaded): a snapshot in Application Support/Lists/<id>.json (`ListSnapshot`:
  the records; MatDo: cursor, queue, `idMap`, `me`; ThixCloud: `latest`, `bases`, `dirty`). Every change is made locally at once (it works offline) and then
  synced. **MatDo**: the queue of calls (`PendingOp`: method, path, body) replayed in order before the feed is read – a record made here has the id
  `local-<clientId>` until MatDo answers (later calls with that id are sent with MatDo's number); creates carry a `clientId` (`POST tasks`, `tasks/quick`), so
  a lost answer never makes a task twice; a network failure, 408, 429 or 5xx stops the queue (sent again later), another 4xx drops the change with MatDo's
  message (alert "Nicht gesichert") and reads the whole list again; 401 = the list is signed out (`SyncState.signedOut`, the token is deleted, an alert
  offers the sign-in). The quick add of a MatDo list is MatDo's (`POST tasks/quick` with the page's defaults; the task shown at once is the local parser's);
  the live marks ask `POST parse` 350 ms after typing and fall back to the local parser. Feed: `changes?since=`, `full: true` replaces everything, else the
  newer revision wins, `deleted` removes. **ThixCloud** (a local list with the sync on): items of app `do` (`projects`, `labels`, `tasks`, `settings`; `libraries` only kept): pull
  (`allChanges`), then push the dirty items; an item changed here and there is merged on the pull; a push that lost gets `current`, is merged against its
  base and pushed again with an `updatedAt` after the winner's; a delete is a tombstone. The inbox of a ThixCloud list has the fixed id `inbox`
  (FORMAT.md; stored name "Eingang", shown in the language of the app): made, with MatDo's default keywords, once the cloud was read without them
  (`ensureBasics`; two devices that do it at once write the same record); another project with `isInbox` (by hand, an older client) gives its tasks to
  `inbox` – without their sections – and goes (`ListData.adoptStrayInboxes`). A MatDo list keeps MatDo's inbox (its number). Live while in front: MatDo `events` (SSE) + every
  30 s, the cloud's long poll; at the start, on returning to the app, by pull to refresh and after every change.
- **Views** (`App/Views`): tabs Heute (overdue with "Verschieben" – the swipe's `ScheduleSheet` with `many`: only the day, each task keeps its time and repetition (`Schedule.moved`) – + today) · Demnächst (14 days) · Eingang · Projekte (projects with sections,
  sub-tasks indented and foldable, labels, filters, Erledigt) · Suche (text + filter chips: priority, date, label, project, completed); the list switcher at the
  top left with two lists or more, the gear opens the settings; beside it "Ansicht" (`ViewMenu`, user 10.12.2026; `ViewOptions` per page in `@AppStorage("view.<page>")` – sort by, descending, show completed: `CompletedSection`, every check-off of the page's tasks, a repeating task's too) on Heute, Demnächst, Eingang, a project (replaces its old toggle; "Aufgaben sortieren" only with the manual order), a label and a filter (`ViewOptionsTests`, tour `test11View`). **The layout of a project** (list, board, calendar; ThixDo CONCEPT.md › A project as a list, a board or a calendar) is the first section of a project's "Ansicht" (`ViewMenu(layout:)`): the project's field `view` (`ProjectLayout`, `DoProject.layout` – a newer client's view kept and shown as the list), saved by `ListStore.updateProject` (MatDo: a `PATCH` with only `view`, which every member may send), so every device shows it. `App/Views/ProjectLayouts.swift`: `ProjectBoardView` (the title in the bar – `.inline`: the board never scrolls up, a large title stood above it for good and on the iPad left its room empty (user 11.12.2026 "zu viel Abstand oben drüber", tour `test14BoardTop`/`test15BoardTopDark`, 30–30c) –; a column per section plus "Ohne Abschnitt", most of the screen wide, snapping; `BoardCard`; a card dragged – `.draggable`/`.dropDestination` – onto a card goes before it, onto a column to its end: `update` with `sectionId` + `parentId: null` (sub-tasks along), then `reorder` of the column; the long-press menu and VoiceOver move it to the column left or right; "Spalte hinzufügen" = a new section) and `ProjectCalendarView` (month: a compact grid with dots, a tap chooses the day – its tasks and "+" below –, a tap on the chosen day adds a task there; week: a row per day with "+"; `calendar.week` of this iPhone; a task dragged onto a day = `Schedule.moved` (only this date: time and rule stay), onto "Ohne Datum" no date; later dates of a repeating task dimmed, never dragged). `Shared/Model/ProjectCalendar.swift` is a PORT of MatDo's `Services/ProjectCalendar.cs` (ThixDo has one too: change all three). Tests `ProjectCalendarTests`, `ProjectLayoutStoreTests`, tour `test12Layouts`/`test13LayoutsDark` (26–29). "+" on every list opens `QuickAddView` with the page's defaults (`QuickDefaults`; the text
  wins), as MatDo's dialog (`_QuickAdd`) and Todoist: `MarkedTextView` (a UITextView: the parser's marks behind the text), a description, the chips of what the text says – the x of a chip leaves those words in the title (`QuickChoices.off`) –, suggestions while typing `#`/`@`/`/` (`QuickSuggestions`), the buttons Datum (`ScheduleSheet`), Priorität, Labels (`LabelPicker`), Frist (`DeadlineSheet`) and at the foot the project with its sections (teams grouped) and the round add button; a choice by hand wins over the text (`QuickChoices`: a date, priority or deadline picked stops the text's reading of it, labels add, a project wins) – `ListStore.quickAdd(off:)`, then `QuickChoices.changes` as one `update`; a MatDo list with a part switched off gets the task as fields (`POST tasks`: MatDo's `tasks/quick` cannot be told so). Return adds and stays open for the next one (same project). Tests `QuickChoicesTests`, `QuickChoicesStoreTests`, tour `test10QuickAdd` (03b–03e). `TaskRow`: the check in
  the priority's colour (a repeating task moves on), swipe right = complete (full swipe), left = "Planen" (full swipe) / "Löschen", long press = `TaskMenu`
  (edit, Planen, priority, move, delete). The row never presents anything itself: it calls `TaskActions` (environment), and `TaskActionsHost` (on the
  tabs in `MainView`, on `TaskDetailView` for its sub-tasks) presents the schedule sheet and the question before a delete – a swipe button with
  `role: .destructive` made the list take the row away at once and the row's own dialog never came (0.1.0: "swipe, delete" only hid the row); the
  swipe's delete is a red button without that role, the row stays until the delete is confirmed. **`ScheduleSheet`** (`App/Views/ScheduleSheet.swift`,
  "Planen", one sheet for the swipe, the menu and the page of a task, as MatDo's `_DuePop`/`pick.js` and Todoist): the quick days with the day they mean
  (`Schedule.quickDays`: Heute, Morgen, Später diese Woche Mon–Wed = +2, Am Wochenende = Saturday – on the weekend today, as MatDo –, Nächste Woche = the
  next Monday; one falling on a day above it is left out) and "Kein Datum" – a tap takes it at once –, the graphical month (any day), the time, the
  repetition (`RepeatEditor`: MatDo's presets and a rule of one's own) – with "Fertig". `Schedule.resolve`: a new day keeps the time and the rule (a
  repeating task moves only this occurrence), no day clears time and rule, a rule chosen anew starts on its first day on or after the day;
  `Schedule.changes` = the fields that change (`dueDate`, `dueTime`, `recurrence`, `recurrenceText`) → `ListStore.schedule` → `update` (a local record; MatDo
  a `PATCH`, queued offline). No multi-select yet. `TaskDetailView` edits a draft and sends only the fields that changed (the date with `ScheduleSheet` into
  the draft; deadline, priority, labels, project/section/parent, the assignee of a MatDo team project via `projects/{id}/members`, sub-tasks,
  comments – only one's own can be deleted (`authorId`) –, history, "Reihum": `RotationPicker`, the field `rotation`). MatDo's answer to a change queued before a delete never brings the task back (`waitsForDelete`). `CompletedView` (Erledigt) lists the check-offs; the newest one of a task can be taken back. Empty lists offer the first task.
- **iPad** (`App/Views/DoSplitView.swift`): wide, `MainView` shows `DoSplitView` – `DoSidebar` (a `List(selection:)` of `DoPage`: Heute and Eingang with
  their badges, Demnächst, Suche; the sections Projekte – every project, personal then by team, `ProjectRow` –, Labels, Filter – the presets and
  Erledigt – folded by `Section(isExpanded:)`, kept in `sidebar.projects|labels|filters`; "Alle Projekte" = `ProjectsView` with teams and archive; the
  settings as the sheet of the gear; `ListSwitcher` at the top with two lists or more; ids `sidebar.<page>`) beside the page in a `NavigationStack`
  (`.id(page)`, its path reset when the page changes; the gear and the switcher of the phone's tabs are not on it). A task is the `.inspector` of that
  stack (`TaskDetailView(onClose:)`: its × and Speichern at the column's top right, `cancelTask`; upright iPadOS lays it over the list and closes it
  when the iPad is turned), the sheet only when narrow (`openID` drives both). `widePage` and `tab` follow each other when the window changes
  (`DoPage(tab:)`, `.tab`; a project or label of the sidebar becomes the path of the tab Projekte); routes of widgets and Siri set both.
  `DoKeyboardShortcuts` (also narrow, invisible): ⌘N the quick add with `DoPage.quickDefaults` (Heute: today, a project, a label), ⌘F Suche,
  ⌘1–⌘5. Drag: `TaskRow` is `.draggable(task.id)` when wide (`TaskDragSource`; open tasks one may edit), the sidebar's Heute (`Schedule.moved`),
  Eingang and projects (`projectId`, section and parent off) and labels (one more) take it (`SidebarDrop`). `ProjectCalendarView` wide: the month with
  the first three titles per day (+n, later dates dimmed) beside the chosen day's list (320 pt); the board keeps its columns ≤ 340 pt and scrolls
  across. Quick add: iOS's form sheet on the iPad (`presentationSizing(.fitted)` did not make it shorter – the content takes the height). Every
  settings form and `ProjectsView`, `TeamsView`, `CompletedView` `.matReadableWidth()`; task lists, board and calendar the whole width. Widget
  "Aufgaben" also `.systemExtraLarge`. Tour `IPadScreenshotTests` (demo list; `MATDO_NARROW=1`).
- **Parity with MatDo's web** (`docs/MATDO-PARITY.md`, the table of every feature): the long-press menu says "Projekt" (as the web's field) with the
  sections of each project (`TaskMenu.move`); tab badges Heute (due and overdue) and Eingang; Demnächst has a "+" per day. **Projekte** (`ProjectsView`): favourites (projects
  and labels), my projects (sub-projects indented: `ProjectTree`, `parentId`), a section per team (MatDo), Zusammenarbeit › Teams (`managesTeams` = feature
  `teamAdmin` of `me`, read once per start), labels (context menu: edit – `LabelEditor` name/colour/favourite –, favourite, delete), the filters (`TaskFilter.presets(for:)`:
  "Mir zugewiesen" with team projects), Erledigt, Archiv (`ListIndex.archived`). `ProjectEditor`: name, favourite, archived, "In Projekt" (parent), colour, on
  MatDo "Geteilt mit" (personal or a team: `teamId`; asks first when assignees go). A project's menu: sections, "Aufgaben sortieren" (edit mode, `onMove` per
  part → `ListStore.reorder`: `sortOrder` 1…n, MatDo `tasks/reorder`), "Abschnitte sortieren" (`SectionOrderSheet` → `reorderSections`: `PATCH sections/{id}`),
  "Team und Mitglieder" (team project) / "Mit einem Team teilen". **Teams** (`App/Views/TeamsView.swift`, MatDo only, online – `store.api`, the calls in
  `Shared/Sync/MatDoAPI+Teams.swift`): `TeamsView`, `TeamView` (members with roles, add by address, role, remove, leave, delete, its projects, a new team
  project), `TeamEditor`, `PutzplanView` (`teams/{id}/plan`, a week person by person, the check-off of the one due now). Suche: chip "Zugewiesen", `SortMenu`
  (`TaskSort`: manual/date/priority/name/created, descending; also on a filter). `KeywordsView` (Settings › Schlüsselwörter of the list shown: local lists
  edit their `settings` record – `ListStore.setKeywords` –, MatDo shows them with a link to its web; "Ausprobieren" with the local parser). Settings: the app
  at the top (`MatAppHeader`), reminders at the time or 10/30/60 min before (`Reminders.minutesBefore`) and the daily overview (`Reminders.digest`/`digestTime`:
  the next 7 days, each with what is due, ids `digest.<day>…`).
- **Reminders** (`App/Reminders.swift`): local notifications for the nearest 60 tasks with a time of all lists, category `task` with the actions
  "Erledigt"/"Morgen" (handled in `AppDelegate`; a tap opens the task); the number on the icon (opt-in) = due today and overdue. Planned again a second after
  every change and when the app goes to the background.
- **Widgets** (extension `MatDoWidgets`, `Apps/MatDo/Widgets`, bundle `info.schmoldt.matdo.widgets`, iOS 18, app group `group.info.schmoldt.matdo`,
  its own privacy manifest and `de.lproj`; compiled with `Shared/Widget` and `Shared/Model/LocalDate.swift`, flag `MATDO_WIDGETS`). The extension never
  asks the network and never opens a list's file: the app writes `WidgetFeed` (`Shared/Widget/WidgetFeed.swift`: `Widgets/snapshot.json` in the app
  group – per list its open tasks, the nearest first, at most 400, projects, labels; the list shown) 0.3 s after every change, on switching the list and
  when going to the background (`App/WidgetSync.swift`), then `WidgetCenter.reloadAllTimelines`. Widgets: "Aufgaben" (`TasksWidget`,
  `AppIntentConfiguration` with `TaskListConfiguration`: list, view Today/Upcoming/Inbox/Project/Label, project or label – `ListEntity`,
  `FilterEntity` `<list>|p|<id>`; small, medium, large, lock screen circular/rectangular/inline, StandBy by the system), timeline: now, every time of a
  task today, midnight; "Aufgabe hinzufügen" (small, circular: `matdo://add`). The check of a row = `Button(intent: CompleteTaskIntent)` – it runs in
  the extension: a `WidgetAction` file (`Widgets/Actions/<ms>-<id>.json`: list, task, the date shown) + a Darwin notification; the widget leaves the task
  out at once (`hiddenTasks`); the app (`AppModel.applyWidgetActions`: at the start, on becoming active, on the notification) makes it through the
  list's store (`WidgetSync.apply`: only a task still open with that date – a repeating one is not checked off twice), so local, ThixCloud and MatDo
  lists get their rules, sync and queue. Controls (iOS 18): "Aufgabe hinzufügen" (`OpenQuickAddIntent`) and "Heute" (`OpenTodayIntent`), both
  `openAppWhenRun` (run in the app: `AppModel.route`). Links `matdo://today|upcoming|inbox|add`, `matdo://task/<id>`, `matdo://project|label/<id>`, all
  with `?list=<id>` (`AppModel.open` → `route` → `MainView.follow`; `matdo://project|label/<id>` push that page on the tab Projekte – `ProjectsPage`,
  the path of its `NavigationStack`). The views (`Shared/Widget/WidgetViews.swift`) are compiled into the app too:
  `WidgetGallery` (DEBUG, `MATDO_WIDGET_GALLERY=1|2`) draws them in the widget sizes for the screenshots – the simulator cannot place widgets by script.
- **Siri, Shortcuts, Spotlight** (`App/Intents`, `App/Shortcuts.swift`; app only – the intents run in the app's process, which iOS starts in the
  background, so they need no open app and no network: they read and change the lists through the same stores – `IntentLists.live` = `AppModel`'s
  stores, the tests set `IntentLists.override`; a change is saved, then `IntentLists.settle` waits ≤ 6 s for the sync (offline the MatDo queue / the dirty
  ThixCloud records keep it), then widgets and reminders). Entities (`Entities.swift`, ids `<list>|<record>`): `TaskEntity` (`@Property` title, due –
  with its time –, project, list, priority, labels, deadline, description, repetition, completed, link `matdo://task/…`; `EntityStringQuery` over title
  and description, suggested = the open ones, nearest first; a `local-…` id of a MatDo task finds MatDo's number later: `ListStore.currentID`),
  `ProjectEntity` (inbox first, team projects say "Team X"), `SectionEntity`, `LabelEntity` (`<list>|+<name>` = a new label the shortcut makes – offered
  by the search while adding; names cleaned as MatDo's: no "@", spaces → `-`), `MemberEntity` (the team of a MatDo project, `store.members` online),
  `ListEntity` of the widgets; `TaskEntity`/`ProjectEntity` are `IndexedEntity` (iOS 18: `SpotlightTasks.update` indexes the open tasks ≤ 1000 and
  the projects when the app goes to the background; a tap = `OpenTaskIntent`/`OpenProjectIntent`). The queries read the choices of the intent that asks
  through `@IntentParameterDependency` – ONE parameter each (a dependency on two is there only when both have a value). Intents (`TaskIntents.swift`):
  **`AddTaskIntent`** "Aufgabe hinzufügen" (text; Liste – nil: the project's, else the one shown –; Projekt – nil: what the text says, else Eingang –;
  Abschnitt; Labels; Priorität `TaskPriority` p1–p4; Fällig – midnight = no time; Wiederholung in words, read by the parser of the list; Frist;
  Beschreibung; Zuweisen an – a MatDo team project only): the text goes through `quickAdd` (MatDo: `tasks/quick`) with project, section and labels as
  its defaults, then what was chosen and differs goes as one `update` (MatDo: a `PATCH` of the queue) – the choices win over the text; a repetition it
  cannot read or an assignee without a team project is refused BEFORE anything is made; the summary "Aufgabe ‹Text› zu ‹Projekt› in Liste ‹Liste›
  hinzufügen" (`When(\.$list, .hasAnyValue)`), returns the `TaskEntity`. **`GetTasksIntent`** "Aufgaben abrufen" (`TaskScope` today/upcoming (7 days)/
  inbox/project/label/assignedToMe/all, list – nil: all –, priority, only overdue; returns the tasks, Siri says "3 Aufgaben: A, B, C"),
  **`SearchTasksIntent`**, **`MarkTaskDoneIntent`** (the store's check-off: a repeating task moves on), **`RescheduleTaskIntent`** (today/tomorrow/next
  week/a date/no date via `Schedule.resolve`: time and rule stay), **`OpenProjectIntent`**/**`OpenTaskIntent`** (`OpenIntent`, `AppModel.route`
  `.project`/`.task`). `MatDoShortcuts`: 9 App Shortcuts, at most one parameter per phrase (an entity or an enum), `updateAppShortcutParameters` on
  `reload` and in the background; German phrases in `Resources/de.lproj/AppShortcuts.strings` (`${applicationName}`, `${list}` …), the summaries in
  `Localizable.strings` as `${name}`. Errors: `ShortcutError`. "Liste" stays the word (a list may live only on this iPhone or in ThixCloud – not a server).
- Strings: as MatPhoto (English keys, `Resources/de.lproj`, plurals in the stringsdicts; the extension: `Widgets/de.lproj`, and `Shared/Widget` in both
  tables); `check-strings.mjs` checks every app (also App Intents titles, `IntentDescription`, `@Property`, parameter descriptions, `Summary` with its
  `${parameter}`s, `.configurationDisplayName`, `dialog:` … and the `phrases:` of App Shortcuts against `AppShortcuts.strings`).
- Decisions: one cloud list per cloud account (FORMAT.md) – ThixCloud is the sync of a list on this iPhone, not a list of its own; a MatDo list never makes projects from the text (`allowNewProjects` false, as MatDo's dialog);
  label names have no spaces (MatDo makes them `-`); the inbox is shown as "Eingang"/"Inbox" whatever its stored name; teams exist only on a MatDo server
  (a local or ThixCloud list shows none – never faked); the keywords of a MatDo account are changed in its web.

### MatPaper (`Apps/MatPaper`)

The phone app of MatPaper, the self-hosted DMS (as the MatPhoto app is MatPhoto's); ThixPaper is the desktop app of the same paper family. Server
contract: MatPaper's `/api/v1` (MatPaper `docs/API.md`; ThixPaper's `MatPaperClient` is the desktop client of the same contract) – refusals are
`{"errors": {"<field>": "<message>"}}`, which `MatAPIError.from` reads since 10.12.2026. Bundle `info.schmoldt.matpaper` (+ `.share`, `.widgets`), app
group `group.info.schmoldt.matpaper` (also the keychain access group), device client `matpaper-ios` (MatPaper names it "MatPaper (iOS)" since its branch
`feature/matpaper-ios`; an older MatPaper shows the raw client). User agent `MatPaper/<version> (ios)`. Accent MatPaper green: `MatTheme.paperGreen`
#268538 only as a FILL (scan button, swipe "Confirm"), `paperGreenText` (#1b6b2d light / #7fd98f dark) for text, symbols and the tint; the asset
AccentColor the same, `LaunchBackground` #268538. iOS 17 (the widgets 18).

- **Connections** (`Shared/Account.swift`): one or more MatPapers (name, address, account – never a secret) and libraries on a NAS (below) in the app group's defaults, the key of the
  device (`mp_…`, `token.<id>`) in the keychain; `Connections.currentID` = the MatPaper shown (`ConnectionSwitcher` top left with two or more).
  Sign-in in the browser: `SignInView` → `DeviceSignIn` on `/api/v1/device/start|poll`, the page `/Account/Apps/Link` in an `SFSafariViewController`;
  a sign-in of the same server and account only replaces the key (`AppModel.connected`). Removing forgets key, snapshot and files.
- **API** (`Shared/PaperAPI.swift`): `PaperMe` (`features` decide every function: `filing` + `canWrite` = `canFile` – an older MatPaper is read-only
  here; `delete`, `block`, `inbox`, `trash`, `share`, `thumbnail`, `upload-filing`, `web-view`), `PaperDocument` (every field of a newer MatPaper
  optional), `DocumentFilter` (ids, never names: `correspondent`, `type`, `tag` + `tagMatch=all`, `project`, `from`/`to`, `sort`; `view=web` = the lists
  of the browser), `DocumentChange` (a `PATCH` of only the fields set, `.null` clears), names, storage locations, suggestions, share links, the next
  archive number, `uploadRequest`.
- **Store** (`App/PaperStore.swift`, one per connection): `snapshot.json` in Application Support/MatPaper/<id> – `me`, the names, the storage
  locations, the inbox (`review=pending`), the ignored, the newest 200 of the archive – so the app opens with the last state and works offline
  (`Status.offline` shows "Offline – Stand …"; 401 = `signedOut`). Every change goes to MatPaper first, its answer into the lists (`take`); `changed`
  makes open lists load again; `createNames` loads the names again. `DocumentQuery`: the list of a filter page by page (50, more on scrolling);
  offline the kept newest filtered on the device (`filtered`). `FileCache`: opened files in Caches/Files/<connection>/<id>-<hash of contentHash>/<file
  name> (≤ 400 MB, oldest opened go first) – an opened document opens again offline; `Thumbnails` (WebP of `/thumbnail`, memory + Caches).
- **Views** (`App/Views`): tabs Dokumente · Eingang · Scannen · Aufgaben (only an administrator of a MatPaper with `tasks`) · Einstellungen. `DocumentsView` (search always shown – text, title, a number is an
  archive number –, `FilterSheet` with `NamePicker`s, `ActiveFilters` chips, sort menu; documents still in the inbox are marked "Im Eingang" as in
  the web – not in the inbox's own rows, `DocumentRow(marksInbox:)`), `DocumentView` (the first page, a tap = QuickLook (`quickLookPreview`, PDF pages, search, markup); inbox: MatPaper's suggestions as
  buttons, "Prüfen und übernehmen", Ignorieren; filing, invoice, details, `RecognizedTextView`; Bearbeiten; "…": share the original (`ActivityView`),
  a public link for 30 days, analyse again (empty fields / everything), delete (bin, or delete and block)), `FilingEditor` (`FilingDraft.change` =
  the changed fields only; new correspondents and tags by name with `createNames`, types only for an administrator, projects never; the archive
  number with "Nächste freie"; confirming picks the storage location), `InboxView` (Wartet | Ignoriert; swipe right = confirm into the location it is
  meant for, left = ignore / delete – a red button without the destructive role, the question first), `ScanView`, `SettingsView` (MatKit's
  `MatAppHeader` at the very top: logo, "MatPaper", the version – never a server or its address), `ConnectionView`, `WelcomeView`.
- **iPad** (`App/Views/PaperSplitView.swift`): wide, `MainView` shows `PaperSplitView` – for Dokumente and Eingang a three-column `NavigationSplitView`
  (`PaperSidebar` | `DocumentsView(selection:)` / `InboxView(selection:reviewAll:)` – `List(selection:)`, rows tagged by id, no stack of their own
  | the detail in a `NavigationStack`: `DocumentLoader`, the review `InboxReviewView(onShow:)` of a waiting document – made anew only when another one
  is chosen in the list (`reviewStart`; the one it shows marks the list, `reviewShown`) – or `DocumentView` of an ignored one), for Scannen, Aufgaben,
  Einstellungen a two-column one. The columns are set, not iPadOS's `.automatic` (it showed only the empty detail across): `.all` from 1100 points,
  else `.doubleColumn`; "Einzeln durchgehen" = `.detailOnly` (the review has the width; the sidebar button brings the rest back). A sidebar row's
  `.badge` goes BEFORE its `.tag` (after it the row could not be chosen – Eingang never opened). `closeDocument` (environment) clears the choice where
  a pushed page would `dismiss` (a delete, "Show the inbox"). `DocumentView` measures its width: wide and ≥ 760 points (the review alone, held across)
  = `LargeDocumentPreview` – the file itself (`FileCache`; a PDF in `PDFFileView` = PDFKit, a picture, else the thumbnail; ↗ opens QuickLook,
  `openFile`) – beside the facts (≤ 440 points); narrower but wide the first page up to 640 points. A library on a NAS: `LibrarySplitView` (the sidebar
  beside its pages, two columns). The **scanner** follows the device: `ScanCamera` keeps an `AVCaptureDevice.RotationCoordinator` (KVO of
  `videoRotationAngleForHorizonLevelCapture`) → `rotationAngle` for the preview (`CameraPreview(angle:)`) and the photo connection, and
  `frameOrientation` for Vision and the fingerprint (`orientation(of:)`: 90 → `.right` as before, 0 → `.up`, 180 → `.down`, 270 → `.left`; the
  frame size swapped only turned); the outline found is dropped when it turns. The simulated camera draws its desk upright (held across it is cut).
  Forms, the scan page, tasks, the name browsers `.matReadableWidth()`. Tour `IPadScreenshotTests` (`MATPAPER_NARROW=1`, `test4Sidebar` every
  page from every kind of page; it decides nothing in the inbox).
- **Searching by names** (`App/Views/NameSearch.swift`, user 10.12.2026 "Wo kann man nach Tags gut suchen?"; MatPaper and a NAS library alike):
  `NameSuggestions` – the tags, correspondents, types and projects whose name contains what is typed, as chips ABOVE the results (iOS's
  `searchSuggestions` would hide the results of the text): a tap makes it a filter and empties the field; `BrowseBar` above the list while nothing is
  searched – Schlagwörter · Korrespondenten · Dokumenttypen · Projekte (`NameBrowser`: every name with its colour and number of documents, by number
  or name, searchable) and the twelve most used tags one tap each; on a document's page `FilingLinks`: its correspondent, type, project and every tag
  open the documents that have it (`DocumentResultsView` with a `DocumentQuery` of its own, `LibraryResultsView`). `DocumentFilter.add`/`only`.
- **The review of the inbox** (`App/Views/InboxReview.swift`, user 10.12.2026 "Wenn man eins abhakt, sollte das nächste kommen"): a document
  waiting opens `InboxReviewView` (also "Einzeln durchgehen" at the top right of the inbox): `DocumentView(flow: InboxFlow)` – the first page larger
  (470 pt; 420 outside the review; the rows' thumbnails 56 × 76), "2 von 7" and up/down in the bar at the top, the tab bar hidden, the decisions in the
  bar at the bottom: Löschen und sperren (or Löschen), Ignorieren, Bearbeiten (the confirm editor), **Übernehmen** at once (into the location it is meant
  for). Ignorieren only where MatPaper allows it: `PaperDocument.isStaged` (MatPaper 1.0.207, 10.12.2026: a file still in the staging area – an upload, a scan, an import – is confirmed or deleted, never ignored; nil from an older MatPaper = offered as before, its 409 shown) → `mayBeIgnored`, also for the swipe. Every decision shows the next document (the one that moved up into its place; `PaperStore.take` keeps a document changed in the inbox at its
  place) with a line for 4 s – ignoring and deleting into the bin can be undone (back at its place: `moveInInbox`); the last one leads to "Alles
  erledigt". A haptic per decision.
  **MatPaper's suggestions** (`GET documents/{id}/suggestions`; user 11.12.2026: a tapped one must show it was chosen) are a section of their own
  ("Vorschläge von MatPaper", in the review and on the page of a document waiting): an existing correspondent, up to three new names, the archive
  number of the label – each a row with a circle; a tap sends it at once (`PATCH`, a new name with `createNames`) and the row is checked, green and
  "Gewählt" (the trait `isSelected`, a haptic); a second tap puts the field back to what the document had when it was opened (`original`; a new
  correspondent made stays in MatPaper's list). Listed are the suggestions that differ from that original value, so a taken one stays. In the review
  "Übernehmen legt es so ab" shows what confirming files – correspondent, type, archive number, storage location – and changes with every tap.
- **MatPaper's tasks** (`App/Tasks/PaperTasks.swift`, `App/Views/TasksView.swift`; MatPaper docs/API.md "Import, export and connections", as ThixPaper's
  page Aufgaben › In MatPaper): the tab Aufgaben with Import (groups with their rules, single rules), Export, Verlauf (all/failed/running, pages of 50).
  A row: kind, schedule in words (`CronText` = ThixPaper's `DescribeCron`), next run, how the last run went; swipe right = Jetzt ausführen / Stoppen
  (`runs/cancel`), left = aus/ein (`PATCH enabled`). A rule's page: on/off, run/stop, schedule, source, target, the dry run (`preview`, window 500),
  Neu beginnen (asks), its latest runs (→ the log, a running one stops), what it brought in (→ the document). A group: its rules in order, its source
  and target. An export: backup or the filters and the target. Everything asked again every 3 s while something waits or runs. Making and changing
  rules, mailboxes, shares and passwords stays in MatPaper's browser ("In MatPaper bearbeiten" opens `System/ImportTasks` …). The phone never
  shows a password (MatPaper sends none).
- **Scan and upload** (user 10.12.2026: "schneller, live Dokumenterkennung und Ausschnitt erkennen – später anpassen"): MatPaper's own scanner
  (`App/Scan`, no VisionKit camera). `ScanCamera`: AVFoundation (`.photo`, a video output for the analysis, a photo output for the pages, the torch);
  about eight frames a second go through `DocumentDetector` (Vision's `VNDetectDocumentSegmentationRequest`, else `VNDetectRectanglesRequest` – the
  simulator has only the latter; frames read `.right` = upright portrait) → `Quad` (normalised corners, top-left origin; sorted, convex, area,
  distance, blended for a smooth outline). `AutoCapture` takes a page once the outline held still 0.8 s (corners within 2 %) and the next one only after
  another page lay there (the outline lost or moved > 8 %, or the coarse picture `Fingerprint` – 16 × 16 grey – changed > 10 %); the ring around
  the shutter shows the hold. The photo (full resolution, made upright ≤ 3000 px, `PageRenderer.upright`) is searched again, else the live outline
  counts, else the whole photo. `ScanPage` keeps the original, the quad, the quarter turns and the look (`PageFilter`: document = Core Image's document
  enhancer – the default, Settings › Scan –, photo, gray, black and white) and the page drawn (`PageRenderer.render`: perspective correction, the
  filter, the turn, ≤ 1800 px). `ScannerView`: the outline over the picture (`QuadShape`, `PictureMapping` aspect fill/fit), hints, torch, Auto/Manuell
  (`scan.automatic`), the last page with the count, Fertig. **Faster:** choosing the tab Scannen opens the camera at once (`scan.openWithTab`, on by
  default), as do the widget and the control. `UploadSheet`: the pages as tiles – a tap opens `PageEditorView` (the four corners dragged on the
  original with a loupe, kept convex; turn, look, "Neu erkennen", "Ganzes Foto", a preview of the result), the menu of a tile turns, moves, deletes;
  "Weitere Seiten" opens the scanner with the pages; the title read on the device (`TitleSuggestion`: Vision, the tallest line of the upper half that
  is no date/mail/address – sent with `upload-filing` and into a library's sidecar), the MatPaper. Photos are cut and straightened as scans; Files
  go as they are. `ScanPDF`: ≤ 1240 px wide, JPEG pages. DEBUG `MATPAPER_FAKE_CAMERA=1` = `FakeCamera`: a drawn desk with the invented letter askew,
  the empty desk 0.7 s after each page (a hand takes the sheet away), then the next sheet – the real detection, auto capture and straightening run on
  it in the simulator; `MATPAPER_FAKE_SCAN=1` still skips the camera (two drawn pages).
  The **outbox**: `Outbox/outbox.json` + the files in the app group (file coordinator: app and share extension write it), done items keep no file,
  40 stay as history. `UploadService`: the background `URLSession` `info.schmoldt.matpaper.upload` (multipart body file next to the item; waits for
  network by itself, goes on after the app was left; `handleEventsForBackgroundURLSession`); `Outbox.outcome` = MatPaper's answer (`created`,
  `duplicate`, `blocked`, `nostorage`; 4xx refused with the message; 408/429/5xx/lost connection = waiting, again after a minute or on return).
- **Share extension** (`ShareExtension/`): PDFs, pictures (HEIC → JPEG), XML, ZIP from any app into the outbox and sent at once with the sheet open
  (`byShare` + `handedAt`: the app leaves such an item alone 10 minutes); what cannot go now waits for the app.
- **Widgets** (`Widgets/`, `WidgetShared/` also in the app; flag `MATPAPER_WIDGETS`): "Eingang" (small/medium with the newest titles and a scan
  button, lock screen circular/rectangular/inline; titles `.privacySensitive()`), "Scannen" (small, circular) and the control "Scannen" (iOS 18,
  `OpenScanIntent`, `openAppWhenRun` → `AppModel.route(.scan)`). They read `Widgets/summary.json` (`InboxSummary`, written by `WidgetSummary.publish`
  after every change of the inbox or the queue; reloaded only when it changed). Links `matpaper://scan|inbox|documents`,
  `matpaper://document/<id>?connection=<id>`. `WidgetGallery` (DEBUG, `MATPAPER_WIDGET_GALLERY=1`) draws them for the screenshots.
- **Libraries on a NAS** (as ThixPaper, no server; user 10.12.2026 "dann wäre es wie bei ThixPaper?"): a connection of kind `nas` (host with port,
  share, folder of the library, user; the password in the keychain `password.<id>`) is a folder of ThixPaper's format (ThixPaper `docs/FORMAT.md`):
  `Shared/LibraryFormat.swift` reads it – `LibraryMeta` = MatPaper's `.matpaper.json` (names, never ids; read loosely), `LibraryManifest`,
  `LibraryCatalog`, `LibrarySearch` (the saved searches), `LibraryFile` → `PaperDocument` (the number = FNV-1a of the path, `LibraryID`; `path` set;
  `canEdit`/`isOwner` false), `LibraryLayout` (Eingang, `.thixpaper/cache/<xx>/<hash>.png|.text.json`, ThixPaper's document types, what a walk skips).
  `NAS/NASShare.swift` (SMBClient, app + share extension): paths of the library, `scan(known:)` walks every folder and reads a sidecar only when its
  time changed, `putIntoInbox` = the file under a free name in `Eingang/` (written as `.part`, renamed) plus a sidecar with `version`, `token`, the
  title, `reviewed: false`, `contentHash` (SHA-256), `generator` "MatPaper iOS <version>" – no date, correspondent or type, so ThixPaper still fills it
  from the text (it fills only an untouched inbox document); `NASProbe` lists shares and folders and reads `library.json` for the setup.
  `App/NASStore.swift` (one per library; Application Support/Libraries/<id>/snapshot.json): files, manifest, catalog, searches and the texts of
  ThixPaper's cache (≤ 400 per refresh, by content hash); one SMB connection used one call at a time (`run`), closed in the background; the search
  (`query`) also in the recognised text; thumbnails: ThixPaper's PNG of the content, else drawn here with PDFKit from the file (fetched up to 4 MB);
  files in `FileCache`. Views (`App/Views/LibraryViews.swift`): `LibraryMainView` (the same four tabs), `LibraryDocumentsView` (search, `FilterSheet`
  with the library's names, order, the saved searches of the library), `LibraryInboxView` (Eingang and not reviewed), `LibraryDocumentView`
  (QuickLook, the sidecar's fields, folder, text, share; Löschen und sperren / Löschen), `LibrarySetupView` (NAS, account, "Freigaben anzeigen", the folders browsed – a
  folder with `library.json` says "Die Bibliothek … von ThixPaper"). Settings and the welcome add one; `ConnectionView` changes its password. The
  queue sends a library's items over SMB while the app is open (`UploadService.startNAS`, no background session for SMB; the network failing = waiting
  and again after a minute); the share extension too. **Delete and block** as ThixPaper (`NASStore.delete`, its inbox swipes as MatPaper's): the file with its
  sidecar into `.thixpaper/trash/<yyyy-MM-dd HHmmss>/<its path>`, with block first its SHA-256 onto `.thixpaper/blocklist.json` (`LibraryBlock`: id =
  hash, contentHash, name, originalFileName, blockedDate, blockedBy; the file's other fields kept), a `Trashed` line in this iPhone's own journal
  `.thixpaper/journal/<LibraryDevice.id>.jsonl` (`iphone-<8 hex>`, device name "MatPaper iOS") – ThixPaper's scans and imports leave a blocked content
  out. Filing and editing stay with ThixPaper for now (the template and the sidecar must stay ThixPaper's/MatPaper's `PathTemplate` and
  `DocumentSidecar` exactly).
- No notes and no saved views in MatPaper: it has neither (10.12.2026); a library has its saved searches. The trash (`review=deleted`, restore) is in the store but has no page yet.
- Strings: English keys, `Resources/de.lproj` (app; `WidgetShared` in both tables), `ShareExtension/de.lproj`, `Widgets/de.lproj`, plurals in the
  stringsdicts; "du".
- Icon: MatPaper's OWN mark (user 11.12.2026 "matpaper hat falsches icon?" – it wore ThixPaper's filed sheet): the white paper clip on #268538 of
  MatPaper `src/MatPaper/wwwroot/icons/maskable.svg` (full bleed, the clip in the safe area – the same picture as MatPaper's `apple-touch-icon.png`,
  the icon of its web app on the home screen), rendered with resvg at 1024 px (`AppIcon.png`) and 256 px (`Logo.imageset`, the head of the settings and
  the welcome) as RGB without an alpha channel. Never draw another mark here: when MatPaper's logo changes, render its `maskable.svg` again.

### MatGate (`Apps/MatGate`)

The remote desktop client of the gate family (Matgate on the server, ThixGate on Windows and macOS): RDP and VNC with OUR OWN engines (Swift ports of
Matgate's `Mat.Remote` in `Packages/MatRemote`, user 11.12.2026: "rdp selbst implementieren ist die bessere wahl"), first without any server, Matgate as
an add-on. The concept, the engines and the build steps: `docs/MATGATE.md`. Bundle `info.schmoldt.matgate`, app group `group.info.schmoldt.matgate`
(also the keychain access group), Matgate device client `matgate-ios`, iPhone and iPad, iOS 17, `UIApplicationSupportsIndirectInputEvents`,
`UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes` (sessions in windows of their own: `WindowGroup(id: "session", for: String.self)`),
`ITSAppUsesNonExemptEncryption` NO (TLS is the system's). Accent: `MatTheme.gate` #0a7d57 (Matgate's MatUi accent, `MatgatePlatform.Accent`) only as a
FILL, `gateText` (#176b5b light / #5bc2a8 dark – Matgate's own palette) for text, symbols and the tint; AccentColor the same, `LaunchBackground` #0a7d57.

- **Scale** (11.12.2026, as Matgate's page): "An Fenster anpassen" (`auto`) takes `SessionModel.scale` (25–300 %, default 50 % phone / 100 % tablet, `screen.scale.<SessionID>` in the defaults): `fit` = view ÷ scale, `fitSize` clamps 320×200…4096×2304. The toolbar's display button opens `DisplayPanel` (a popover: quality, resolution, scale steps + slider, the numbers in the picture and their corner, the safe area on the phone, Ganzes Bild); the bar stays while it is open. Tests: `SessionModelTests.testTheScaleOfFitToWindow…`, tour `test4DemoSession` (33, 33b).
- **Engines** (`Packages/MatRemote`, iOS 17 / macOS 14, no UIKit, no MatKit; tested with `swift test` on the Mac, not in a simulator). PORTS of
  Matgate's `Mat.Remote` (and of ThixGate where noted) with their names, comments and unit tests as vectors – **change both** (Matgate and here; the
  table of origins and deviations is `docs/MATGATE.md` › 14):
  - `MatRemoteCore`: the contract `ScreenBackend.swift` (Matgate `Mat.Remote/ScreenBackend.cs`), `Framebuffer` (BGRX top-down, 64-byte aligned,
    `stride == width*4`, dirty rects ≤ 16 taken by the renderer), `Wire`, `ByteStream`, `Zlib` (`Inflater` over the system's libz, `CZlib`);
    `UnicastDNS` (`CResolv` over libresolv: the network's DNS servers asked directly when the system's resolver – iOS sends *.local only by
    multicast – does not find a name; then `<name>.local`; MATGATE.md › 2);
    `NetworkTransport` + `StartTLSFramer` + `Certificate` (our own – Matgate uses `SslStream`: TCP, a framer below TLS for the plaintext part, then
    `startTLS()` on the same connection; the certificate to `TLSSettings.check`, `TLSPeer.publicKey` for CredSSP; no resumption; MATGATE.md › 2 has its
    design and limits); `KeyTables`/`KeyBar` (Matgate `Agent/AgentScreenPage.cs` tables, `Matgate/Models/KeyBar.cs`; ThixGate `Sessions/KeyMap.cs` as
    parity), `TouchInterpreter`/`ViewTransform` (the touch and pan-and-zoom code of `AgentScreenPage.cs`), `ReconnectPolicy`, `DemoBackend` (no C#).
  - `MatRDP`: `Security/` (`Mat.Remote/Rdp/Security`: MD4, RC4, NTLMv2, TsRequest DER, CredSSP v6), `Graphics/` and `Orders/` (`Rdp/Graphics`,
    `Rdp/Orders`), `Channels/` (`Rdp/Channels` without drives: static/dynamic, cliprdr, DisplayControl, rdpsnd, rdpdr), `RdpBackend` (`RdpBackend.cs`
    + `Rdp/RdpClient*.cs`: `RdpClient` with `+Connection` (X.224, STARTTLS – once more with TLS 1.2 when the system's TLS 1.3 refuses Windows' own RDP certificate, MATGATE.md › 2 –, CredSSP, MCS/GCC, Client Info), `+Session` (licence, Demand/Confirm Active, fast-path, bitmaps and orders under the framebuffer lock per bitmap, pointers, error info), `+Input`; `RdpOptions`, `RdpErrorInfo`; a running read loop closes the channels when it ends, else `dispose`, else `deinit` – an open dynamic channel keeps its manager alive).
  - `MatVNC`: `Mat.Remote/Vnc/*` + `Mat.Remote/VncBackend.cs` (RFB 3.3–3.8, VNC auth, ARD, VeNCrypt – X509 only with the certificate checked, over a
    second connection –, Tight/ZRLE/Hextile/RRE/CopyRect/Raw, cursor, desktop size, fence, extended clipboard).
  - `MatgateScreen`: Matgate's screen socket `/app/api/screen/{id}` as ThixGate `ThixGate.Core/Business/MatgateScreen.cs` (`MatgateScreenBackend`,
    `WebSocketChannel` – `NWProtocolWebSocket` with the Bearer header –, `ScreenWire`, `TileDecoder`, `ScreenJSON`).
  - `MatSSH` (its own product – only it pulls in SwiftNIO; our own, no C# – Matgate's `EndpointMapping.Ssh.cs` is the reference of behaviour):
    `SSHTerminal` on SwiftNIO SSH 0.15.4 (Apache 2.0) over NIO Transport Services (Network.framework): host key → `SSHHost.trust`
    (`SSHHostKey`: SHA-256 hex + OpenSSH's "SHA256:…"), sign-in key first (passphrase asked, three tries) then the stored password once then asked
    three times (cancel = `.cancelled`, out of tries = `.logonFailure`; MatGate closes the connection itself when it gives up), a PTY
    (`xterm-256color`) and a shell, `resize` = window change, `exit N`/signal = `.remoteClosed("exit N")` (never reconnected by itself).
    `SSHPrivateKey`: OpenSSH files (bcrypt_pbkdf ported from OpenBSD – `BcryptPBKDF`, `BlowfishConstants` from π – AES CTR/CBC), PKCS#8, SEC1;
    Ed25519 and ECDSA only – SwiftNIO SSH signs nothing else: RSA is refused with words, no keyboard-interactive (docs/MATGATE.md › 16).
  - **The contract**: `ScreenBackend` (`connect(host:)`, `run() -> EndReason`, `send(RemoteInput)`, `resize(to:)`, `setClipboard(_:paste:)`,
    `secureAttention()`, `requestFullUpdate()`, `setQuality(_:)`, `close()`, `framebuffer`, `capabilities`), `ScreenHost` (`credentials`, `trust`,
    `event`), `RemoteInput` (the browser's `t` = m/b/w/k/u/r), `BackendEvent`, `EndReason`, `ScreenError`. The app talks to the engines only through it.

- **Library** (`Shared/Library.swift`, `LibraryStore.swift`): ThixGate's `library.json` (ThixGate `src/ThixGate.Core/Models/Library.cs`, written by
  System.Text.Json with its defaults and string enums): PascalCase keys (read in any case), lowercase GUIDs, `null` written, moments as .NET writes them
  (`NetDate` keeps the text it came as while unchanged – seven digits of a second, the offset), enums by name (numbers read too). `RemoteFolder`,
  `RemoteConnection` with ALL of ThixGate's fields (monitors, drives, key file, URL … kept) and MatGate's own `PointerMode`/`CmdKey`/`GfxVideo` (written
  only when set), unknown keys of every record in `others`; `LibraryData` keeps ThixGate's credentials, tombstones and sync marks as they came.
  `RemoteProtocol`: `rdp`, `vnc`, `ssh` (`isTerminal`), `other(name)` – ThixGate's other protocols are kept and shown dimmed ("In MatGate noch nicht"); an SSH connection keeps `KeyFile` (the NAME of the key here, its text in the vault). `LibraryRules` =
  ThixGate's `Normalize` + `Validate` (name ≤ 120, its host pattern, port, resolution `auto|native|WxH`, notes ≤ 4000, folders: no twin names on a
  level, no folder in itself) with English keys (German "du"); `NextStamp`; deleting a folder moves its content up; deletes leave ThixGate's tombstones.
  `LibraryStore` is an actor writing atomically into `MatGate/` of the app group; a broken file is kept as `library.json.broken-<time>`. A connection
  made in MatGate checks its certificate (`ignoreCertificate` false; ThixGate's default stays true for read files).
- **Tree** (`Shared/LibraryTree.swift`): ThixGate's `LibraryService.Tree` – own folders, then connections, by name; then one section per SIGNED-IN
  Matgate from the copy of its library (the folders of the library and the paths of its connections, protocols ThixGate knows), Matgates by name; a search
  keeps the matches and the folders above them. Matgate folder ids = ThixGate's `LibraryTreeRow.MatgateFolderId` (SHA-256 of `"{accountId:N}/{path.lower}"`,
  the first 16 bytes read as .NET's `new Guid(bytes)` – vectors computed by .NET in the tests). `ConnectionEntry` (`local:<uuid>` /
  `matgate:<account>:<connection>` = the SessionID), `SessionTarget`.
- **Secrets** (`Shared/AppGroup.swift`): MatKit `KeychainStore(…, accessible: .afterFirstUnlockThisDeviceOnly)` – `Vault` (service
  `info.schmoldt.matgate.vault`, account `conn:<uuid>`, only with "Im Schlüsselbund speichern") and the Matgate tokens (`info.schmoldt.matgate.matgate`,
  account `<accountId>`). Never in a file, the defaults or a screenshot. `MemorySecrets` for the tests and `MATGATE_RESET`/`MATGATE_DEMO`.
- **Certificates** (`Shared/KnownHosts.swift`): `known-hosts.json`, `host:port` (lowercase, IPv6 in brackets) → SHA-256 (+ subject, trusted at);
  `verdict` = known / unknown / changed(previous). Thread-safe (the sessions ask while they connect). Settings › Zertifikate forgets one or all.
- **Matgate** (`Shared/MatgateAPI.swift`, `MatgateAccount.swift`): MatKit `MatClient` on `<server>/app/api`; `health` (`GET <server>/health`, `app ==
  "matgate"`), `startSignIn` (`device/start`, client `matgate-ios`), `waitForToken`, `me`, `library(revision:)` (`If-None-Match: "<revision>"` → 304 =
  `.notModified`; its own `URLSession` without a cache), `logout`; every 401 = `MatgateError.signedOut`. `MatgateAccounts` (actor): `accounts.json`
  (`MatgateAccount`, never the address as the default name: "Matgate", "Matgate 2"), the copies `matgate/<id>.json` (the bytes as Matgate sent them), a
  sign-in of the same server and person keeps the account; `signIn` (the end of a device sign-in: `me`, tried again after 1 and 2 s – when it still
  cannot be read the account is KEPT with the token and the sign-in's `accountName` – Matgate's DISPLAY name, shown, never taken as the user name;
  the one signed-out account of that server is reused, else a new one –, because Matgate lists the device from that moment; only a 401 keeps nothing; an account not saved restores the keychain and signs the token out); `refresh` (`/health` first, as ThixGate's
  `RefreshLibraryAsync`: no token to an address that is no Matgate (`notMatgate`), `unreachable` (also a 5xx of `/health`: a Matgate restarting
  behind its proxy) without asking further, the version into
  `lastVersion`; 304 keeps the copy; 401 deletes token and copy, the account stays signed out), `signOut` (`POST logout`, best effort).
  `AppModel.refreshAll`: at the start, on returning (at most once a minute), pull to refresh, every 5 min. Matgate's library JSON is camelCase;
  ThixGate's `library.json` PascalCase.
- **Views** (`App/`): `WelcomeView` ("Auf diesem Gerät loslegen" first, "Mit Matgate anmelden"), `SignInView` (address → `/health` → the code; the code
  step never shows the address; `SFSafariViewController` unless `MATGATE_NO_BROWSER`), phone: `PhoneRootView` tabs Verbindungen · Sitzungen · Einstellungen
  (`LibraryHome`: Favoriten, Auf diesem Gerät, one section per Matgate, a search over all; `ScopeView` = a level; the session full screen), wide
  (`@WideLayout`): `LibrarySplitView` – sidebar Offene Sitzungen, Favoriten, Auf diesem Gerät (folder tree, `OutlineGroup`), one section per Matgate, the
  settings as a sheet; detail = a `ScopeView` or the session. `ConnectionRow` (tap = connect; context menu Verbinden, In neuem Fenster öffnen (iPad),
  Bearbeiten, Favorit, Löschen; swipes; badges Unverschlüsselt (VNC), Zertifikat nicht geprüft, Nur ansehen, In MatGate noch nicht). `LibraryEditor` +
  `libraryEditing()` (the form, folder names, the questions before deleting – presented at the root of the window). `ConnectionForm` (name, RDP/VNC,
  host, port, user, domain (RDP), password + "Im Schlüsselbund speichern" – typing a password switches it on unless it was set by hand (11.12.2026:
  a typed password was thrown away with the switch off and asked for again) –, folder, quality, resolution, keyboard layout and certificate (RDP), notes,
  favourite). `SettingsView` (`MatAppHeader` – logo, name, version only –, Matgate accounts → `AccountView`, Touch, Tastatur, Zwischenablage – the keys
  in `Shared/Preferences.swift` –, Zertifikate → `KnownHostsView`, Lizenzen → `LicencesView`). Every Form/List `.matReadableWidth()`.
- **Sessions** (`Session/`, docs/MATGATE.md › 6–8): `SessionManager` (one `SessionModel` per target, kept across scenes; `open(_:present:)`,
  `close`, `sessions`, `presented`, `session(_:)`, `model(_:)`; soft caps 4/8 = `capWarning`; the background task and `NWPathMonitor` – a new path
  reconnects live sessions). `SessionContext` injects everything (connections, Matgate tokens, vault, known hosts, defaults, `SessionClock`,
  `makeBackend` → `BackendRequest` → `SessionBackends.make`: `RdpBackend`, `VncBackend`, `MatgateScreenBackend`, `DemoBackend`). `SessionModel`
  (@MainActor @Observable; each backend gets a `SessionHost` bound to its generation – it holds the model weakly, so a closed
  session is freed, and drops what a backend replaced by a reconnect or of a closed session still asks or says): phases waiting/connecting/authenticating/certificate/live/reconnecting/suspended/ended; the view's size in
  points, even, 640×400…4096×2304 (`fitSize`), "auto" resized 400 ms after the last change; credentials → `CredentialSheet` ("Passwort speichern" only
  for own connections, into the vault; what was typed is used again on a reconnect, never kept for Matgate); trust → `KnownHosts` (known: silently,
  unknown: `CertificateSheet` Vertrauen/Nur diesmal/Abbrechen, changed: a blocking red warning, Abbrechen first); reconnect by `ReconnectPolicy`
  (1/2/4/8/15 s, ≤ 60 s; never after taken, a refused sign-in or certificate, a close); background: `.releaseAll`, no drawing, suspended when iOS's
  time is up, connected again (+ `requestFullUpdate`) on return. `RenderView` (Metal from a source string – no .metal file –, one bgra8Unorm texture,
  only dirty rects, alpha forced 1, linear < zoom 2 ≤ nearest; CoreGraphics without Metal or with `MATGATE_RENDER=cg`). `SessionInputView` (touches →
  `TouchInterpreter` with the settings right click, hold ring and `Preferences.holdMs` 400/550/850, iPad mouse/trackpad: hover, `.indirectPointer` buttons, scroll ×1.2, pinch; hardware keys → `KeyTables.hardwareKey` with ⌘ = Ctrl
  or Win and ⌥-characters as text; `UIKeyInput`; paste via `UIPasteControl`/⌘V only; the remote cursor layer, the hold ring; a `CADisplayLink`;
  DEBUG `accessibilityValue` "phase=… size=WxH frames=N variety=0.xx … view=WxH" of `sessionScreen`). `KeyBarView` (the inputAccessoryView: MatRemoteCore's
  `KeyBar` + page 2, paste, pointer mode, zoom, hide; one row on a phone, two on an iPad; every key ONE line – `titleLineBreakMode` clipping,
  compression resistance required, a pressed sticky key changes only its colour). `SessionView` (phone: full screen, auto-hiding toolbar
  `toLibrary`/`switchSession`/`keyboard`/`pointerMode`/`secureAttention`/`paste`/`display`/`disconnect`, `showToolbar`; iPad: a tab strip
  `sessionTabs` above the session, "In neuem Fenster öffnen"; one view shows a session at a time – `claim`; a window that closes hands it back to the tab on screen; black only behind the picture – painted into
  the safe areas it greyed the light window under iPadOS 26's glass). DEBUG: `MATGATE_DEMO` opens every
  invented connection as `DemoBackend` ("NAS-Konsole" as `DemoTerminal`, an invented shell that asks an invented host key); `MATGATE_LIVE_VNC` (+ `_PASSWORD`), `MATGATE_LIVE_RDP_TLS` (+ `_USER`, `_PASSWORD`) and `MATGATE_LIVE_SSH` (+ `_USER`, `_PASSWORD`) add "Live VNC"/"Live
  RDP"/"Live SSH" to the demo library (`DebugHooks.liveConnections`).
- **Terminals (SSH)** (`Session/TerminalModel.swift`, `TerminalSessionView.swift`, `DemoTerminal.swift`; docs/MATGATE.md › 16): an own SSH
  connection opens a `TerminalModel` (the manager keeps it beside the desktop models: `terminal(_:)`, the same `sessions`, caps and background) –
  `SessionView` only branches to `TerminalScreen`. The model OWNS SwiftTerm's view (`MatTerminalView`, SwiftTerm 1.10.1, MIT – the last release
  without build plugins): screen and scrollback stay while views come and go (`TerminalContainer` re-parents it; `claim` as for desktops); a
  steady cursor (a blinking one keeps XCUITest from ever seeing the app idle); Option left to the keyboard layout (`optionAsMetaKey = false`).
  Sheets: `CredentialSheet` (reused), `PassphraseSheet`, `HostKeySheet` (the known hosts under `ssh://host:port`, "SHA256:…"). The size in
  characters follows the view (turning, keyboard, text size 9–28 pt `terminal.fontSize`) → a window change. `TerminalKeyBarView`: Esc, Tab, Ctrl/Alt
  sticky (SwiftTerm's modifiers), arrows, | ~ / -, page 2 Pos1/Ende/Bild/Entf/F1–F12 (iPad: one row of all), `UIPasteControl` →
  `paste(itemProviders:)` (bracketed), hide. "Neu verbinden" = a new shell under "— Neue Verbindung —"; no reconnect by itself (a new connection is
  a new shell); suspended when iOS's time is up, connected again on return. The form: SSH with the section Schlüssel (import a file, paste, remove;
  `Vault` `key:<uuid>`, `passphrase:<uuid>`; `AppModel.save(…, key: KeyChange)`). A Matgate's SSH connections open as a terminal ON Matgate from Matgate
  0.75.0 on (`MatgateAccount.hasTerminals` → `opensTerminal`; `MatgateScreen/MatgateTerminal` on `/app/api/ssh/{id}/terminal`: Matgate's login or its
  questions in the terminal, no sheets; the background detaches, the return gets the same shell when Matgate keeps it; docs/MATGATE.md › 16); older
  ones stay dimmed. Licences: `Resources/ThirdPartyNotices.txt` under Lizenzen.
- **Safe area** (11.12.2026, user: "dass man die SAFE SPACES … nicht mitverwendet! Option!"): `Preferences.safeArea` (`screen.safeArea`, default
  on) – Einstellungen › Bildschirm "Sicheren Bereich einhalten" and the same switch ("Sicherer Bereich") in the display panel of the phone's session: on, the picture keeps
  clear of the Dynamic Island, the rounded corners and the home indicator (until then the phone drew under them); off, the whole screen. The phone's
  full screen only (also an iPad's narrow window): the iPad's split view already reaches the bottom edge, and `ignoresSafeArea(.container, edges:
  .bottom)` there made the picture 20 points SHORTER. The keyboard never shrinks the picture by its height (`ignoresSafeArea(.keyboard)`; on the
  iPad it resized an "auto" desktop each time – the split view still takes the home indicator's 20 points then). "auto" follows the area used (the
  view's bounds → `viewSizeChanged`; the DEBUG probe has `view=WxH`). Tests `test12SafeArea` (iPhone 13 mini – the smallest width – and 18 Pro:
  the desktop grows when it is off, upright and across; the key bar one line high on both pages) and the iPad's `test5SafeArea`.
- **Numbers in the picture** (11.12.2026, user: "Können wir auch den Graph anzeigen den Desktop und Web hat?"; Matgate `AgentScreenPage.cs`
  `#perf`, ThixGate `SessionView.Status.cs`): `Preferences.perfSize` (`screen.perf`: off – the default –, small = one line, medium = two lines, large =
  two lines and the last minute as a graph) and `perfCorner` (`screen.perfCorner`), in Einstellungen › Bildschirm and the display panel.
  `SessionMeter` (one per `SessionModel`, a sample a second by the view that owns the session, 60 kept): the pictures with something new this device
  drew (`RenderView.pictures` → `meter.pictures`, every protocol) and what the backend reports – only Matgate's `screen.stats` (fps sent, rtt to
  Matgate + `hostRtt` on to the remote desktop as "12 + 30 ms", kbps, encoder, agentMs, fpsLimit; `SessionStats` carries them, stale after 5 s).
  Direct RDP/VNC (12.12.2026): `NetworkStream` counts the bytes read and written and asks the system for TCP's smoothed round trip since the last
  look (`startDataTransferReport`, `Traffic`/`TrafficCounting`, `ScreenBackend.traffic()` through `RdpClient`/`VncClient`); `SessionModel.measure`
  makes the data rate of two looks at the same connection (a reconnect or the TLS 1.2 retry starts anew) – no frames sent, no host RTT; nothing
  guessed. Tests `TrafficTests`, `SessionModelTests.testADirectConnectionsBytes…`.
  `PerformanceOverlay` (Matgate's colours, monospaced, `allowsHitTesting(false)`, a SwiftUI layer: the remote picture is not drawn again) +
  `PerformanceGraph` (Canvas: fps line against the limit, latency on its own scale, data rate as a faint area); on the phone inside the safe area and
  below the toolbar while it shows, on the iPad over the picture. The status line shows chips while live (fps, the latency green < 60 / amber < 150 /
  red, the data rate); its dot takes the latency's colour. The display is a panel (`DisplayPanel` in a popover, with the scale of "fit to window"): the
  toolbar stays while it is open (it hid and closed the `Menu` under the finger). Tests `test13Performance`/`test14PerformanceDark` (39…39c),
  the iPad's `test6Performance`/`test7PerformanceDark` (ipad-50, ipad-51).
- DEBUG hooks (`App/DebugHooks.swift`): `MATGATE_RESET=1` (a first start; everything in a throwaway folder and memory), `MATGATE_DEMO=1` (an invented
  library – Büro, Zuhause/Werkstatt, RDP, VNC, an SSH one – and the invented Matgate "Matgate Büro" with its library, never refreshed; seeded anew each
  start), `MATGATE_SERVER` + `MATGATE_TOKEN` (the test Matgate as account `DebugHooks.testAccountID`, kept only with `MATGATE_KEEP=1`),
  `MATGATE_APPEARANCE`, `MATGATE_NARROW=1`, `MATGATE_NO_BROWSER=1` (the sign-in opens no page: the tests allow the code themselves),
  `MATGATE_NAME`/`MATGATE_ACCOUNT` (the test account's name and person). `testflight.sh` refuses a Release binary with `MATGATE_(RESET|KEEP|SERVER|
  TOKEN|NO_BROWSER|APPEARANCE|NARROW|DEMO|RENDER|LIVE_…)` or `gate.example.invalid`.
- **Live variables** (only for the TEST Matgate and the throwaway targets of `docs/MATGATE.md` › 15; never a real Matgate): the app's tests read
  `MATGATE_SERVER` + `MATGATE_TOKEN` (`LiveMatgateAPITests`; `MATGATE_REVOKE_DEVICE` names the device it signs in and revokes) and
  `MATGATE_SIGNIN_SERVER` (`MatgateSignInTests`); `MATGATE_LIVE_SSH` (+ `_USER`, `_PASSWORD`; `test10LiveSSH`; the engine's `LiveSSHTests` also
  `MATGATE_LIVE_SSH_KEYS`, the Mac's throwaway keys `~/matgate-ssh-test/keys`) = the throwaway SSH server ve-docker-2 `~/matgate-ssh-test`
  (`10.10.238.204:14854`, demo / demo-ssh-pw – removed 11.12.2026, docs/MATGATE.md › 16 says how to build it again); the engines' tests `MATGATE_LIVE_RDP_TLS`, `MATGATE_LIVE_RDP_NLA`, `MATGATE_LIVE_VNC`
  (+ `_PASSWORD`), `MATGATE_NLA_TEST_HOST`/`_USER`/`_PASSWORD`/`_DOMAIN`/`_SECOND_HOST`, `MATGATE_LIVE_SERVER`/`_TOKEN`/`_CONNECTION`/
  `_CONNECTION_ASK`, `MATGATE_GRAPHICS_BENCHMARK`. The token comes from `MATGATE_TEST_DEVICE="MatGate-<name>" node scripts/matgate-test-token.mjs
  http://10.10.238.204:14850 [--seed]` (signs in as admin@example.com / Start12345, allows a `matgate-ios` device, prints ONLY the token; one device
  per name – a second run revokes the first token; keep it in a scratchpad, never print or commit it).
- Strings: English keys, `Resources/de.lproj` ("du"); `check-strings.mjs` checks `App`, `Shared` and `Session`. Texts say "device", never "iPhone".
- Icon: MatGate's icon, the icon of the Matthix icon system (Matthix.Apps `docs/ICONS.md`, 11.12.2026: one main colour as the tile, the motif in white: a gate with an arrow on #0a7d57) – the same icon on web, desktop and iOS. Source: `Matthix.Apps/proposals/icon-system/icons/MatGate-bleed.svg` (full bleed; once the product's own repository has `branding/icon-bleed.svg`, that one), rendered with `node Matthix.Apps/tools/icon-system/render.mjs MatGate --png bleed 1024 AppIcon.png --rgb` (1024 px, RGB without alpha) and `… --png bleed 256 Logo.png --rgb` (`Logo.imageset`, 256 px). Never drawn by hand here (no CoreGraphics, no own SVG): when the icon changes, render both again.

## Build / test

- The project is generated: `xcodegen generate` (`project.yml`); never commit `*.xcodeproj`.
- **On the Mac mini** (`ssh mac-mini`, key `~/.ssh/mac-mini`, user `administrator`): from the PC `scripts/mac.sh <kit|build|test|run|screenshots>` copies the
  sources to `~/Development/MatMobile` and runs `scripts/build.sh` there; every `MATPHOTO_*`, `MATDO_*`, `SCREENSHOT_*`, `SIM_UDID` and `LAUNCH_ARGS` goes along.
  `run` opens the simulator on the Mac's screen (Xcode 27: DeviceHub, there is no Simulator.app any more). A second checkout (a worktree) builds in a
  folder of its own: `MAC_DIR=Development/MatMobile-<name>`.
- The Mac mini has no Homebrew: XcodeGen is its release in `~/opt/xcodegen` behind the wrapper `~/bin/xcodegen` (a symlink loses its setting presets);
  `build.sh` puts `~/bin` on the PATH. Without a simulator runtime `build.sh build` still compiles (`generic/platform=iOS Simulator`).
- **Test connections (DEBUG builds):** `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` (a token of the device sign-in of a test MatPhoto with `admin@example.com` /
  `Start12345`) = the connection `test-matphoto`; `MATPHOTO_NAS_HOST` (with `:port`) + `_SHARE` + `_USER` + `_PASSWORD` (+ `_FOLDER`, `_NAME`) = `test-nas`;
  `MATPHOTO_NAS_BACKUP=1` and `MATPHOTO_BACKUP_LIBRARY=<id>` make them targets of the backup; `MATPHOTO_KEEP=1` (`run` sets it) keeps all of it;
  `MATPHOTO_RESET=1` starts as if nothing were connected (the sign-in test). `MATPHOTO_CONNECTION_ID=<id>` (+ `MATPHOTO_ACCOUNT`) adds the MatPhoto as a
  connection of its own beside the test MatPhoto and shows it: a real one (photo.schmoldt.it) with the token of a device sign-in the person allowed in
  the web (`device/start` with client `matphoto-ios`, the person opens the link, `device/poll`) – never print or keep that token. `LAUNCH_ARGS="-SimulateBackground refresh"`: nothing is backed up while the
  app is open; once it is left, the handler of that background task runs as iOS would call it (the simulator has no `BGTaskScheduler`) – the run shows in
  the history as "Hintergrundaktualisierung".
- Screenshots: the variables above → `scripts/mac.sh screenshots`, then `scripts/mac.sh fetch-screenshots` (PNGs, and `<name>-failed.png/.txt` of a step that
  failed). Without `SIM_UDID`, `build`/`run` take the newest iPhone Pro and `test`/`screenshots` the newest iPhone Pro Max; `test` and `screenshots` shut
  their simulator down again when they booted it (`SIM_KEEP=1` keeps it running). The Mac lists the runtime iOS 27.2 twice (two builds; the first only
  with an iPhone Duo): every section of the newest name counts. The tour writes: three stars, three photos onto the list "Fotobuch Gardasee" (`SCREENSHOT_LIST` names another), two imports left in their review
  (the folder Inbox and the backup of the device: cancel them with `POST import/{token}/cancel`). New photos for the backup: `xcrun simctl addmedia` (a
  copy of a sample with bytes appended has another hash). The viewer is a full-screen cover over the tab bar: close it before tapping a tab. Run tests and
  screenshots on a simulator of their own (`SIM_UDID`, the iPhone 18 Pro Max) – never on the one the person tries the app on (iPhone 18 Pro).
  `SCREENSHOT_ONLY=test3Scrubber` runs one test of `ScreenshotTests` (the scrubber, light and dark: it writes nothing). `SCREENSHOT_ONLY=test9Video SCREENSHOT_VIDEO=65` opens that video through the link of the widgets, plays it, shows the controls and drags the time bar (19-video …: writes nothing). `SCREENSHOT_ONLY=test4People SCREENSHOT_PEOPLE=1` (every `SCREENSHOT_*` goes to the tests) opens Explore → People with the connections the app has – the one way to look at the grid of people (the test MatPhoto finds no faces): it writes nothing, its screens are a person's own photos – delete them, never into the docs. DEBUG hooks of the screenshots:
  `MATPHOTO_APPEARANCE=dark|light` (whatever the simulator is set to; `XCUIDevice.appearance` did not change it), `-ScrubberLinger <seconds>` (the
  handle stays that long after scrolling – XCUITest takes longer than a finger to find it).
- **iPad**: the simulator "MatMobile iPad Pro 11 (iPad-Layouts)" (`SIM_UDID=FC26D5EB-E0CE-4DC2-924F-838D232841B7`, iPad Pro 11" M5, iOS 27.2; for
  the tests and screenshots of the iPad of every app – not the person's) and "MatMobile iPhone 18 Pro Max (iPad-Layouts)" (`BB1688DE-58D0-4E35-9FE7-B7ACACFF4559`)
  to check that the phone stayed as it was. `SCREENSHOT_CLASS=IPadScreenshotTests` (every app has one, on `UITestSupport/IPadScreenshotCase.swift` –
  compiled into every UI-test target by project.yml –; skipped on an iPhone, the phone's tours do not
  run on an iPad – they tap the tab bar): across and upright (`XCUIDevice.orientation`), light and dark (`<APP>_APPEARANCE`), and a narrow window
  (`MATPHOTO_NARROW=1` / `MATDO_NARROW=1` / `MATPAPER_NARROW=1`, DEBUG: the horizontal size class compact – XCUITest cannot make Slide Over).
  XCUIScreen gives a device held across as the upright panel: `upright` turns the picture before it is written. `scripts/ipad-shots.sh <app> <folder>
  <names…>` makes JPEGs (≤ 1400 px, sips on the Mac) in `docs/images/ipad/` – never one with the address of a server (no settings, no sign-in).
- **Widgets** on the home screen: `SIM_UDID=D6F57B3A-2B8B-4939-8667-B0ACA7332BBA` ("MatPhoto Widgets iPhone 18 Pro Max", only for this: it is ERASED,
  set to German and its home screen changed) `MATPHOTO_SERVER=… MATPHOTO_TOKEN=… MATPHOTO_KEEP=1 MATPHOTO_BACKUP_LIBRARY=1 MATPHOTO_WIDGET_DAY=2026-12-24
  scripts/mac.sh widget-shots` (`WidgetScreenshotTests`): the app fills the feed, the test adds the widgets through the editing of the home screen
  (`SCREENSHOT_WIDGETS=1,3,6;2,7;4,5` – the pages of the gallery per page of the home screen), sets the top one of the last page to the album
  `SCREENSHOT_ALBUM` (Gardasee), taps the small photo (the viewer must open), then light and dark (`simctl ui appearance`); `WIDGET_TESTS=shots` only
  photographs, `WIDGET_TESTS=gallery` only the gallery (`test3Gallery`, pages 1–3 light and dark), `WIDGET_TESTS=selection` (`test4Selection`) sets the
  large photo widget of the last page to "Personen, Alben und mehr" with `SCREENSHOT_ALBUM` and `SCREENSHOT_KEYWORD` (the test MatPhoto: "Familie" on
  three photos, set by `PUT …/marks` on 10.12.; it has no people) and every 15 minutes, photographing the edit dialog. `MATPHOTO_KEEP=1` is needed: the widget reads the connection from the app group. `MATPHOTO_WIDGET_DAY` (DEBUG) gives the memories of
  that day as today's (the test MatPhoto has no photo near every day). The real lock screen is not photographed (no automation for its editing yet): the gallery stands in.
- Test stack on ve-docker-2 (`~/matmobile-test`, throwaway): MatPhoto (port 14830, image `matphoto:mobile-test` built from the MatPhoto worktree
  `.claude/worktrees/app-api-mobile`, since 7.12. on `feature/device-backup`; its library "Beispiele" has the import folder `Imports` and one video, `2022.12.24 Weihnachten/IMG_0420.MP4`, media 65 – a test picture of 12 s made with the ffmpeg of the container), Postgres for MatPhoto's tests (`matmobile-test-pg`, 15433), a Samba share (`matmobile-test-nas`, port 14445, share `Data`,
  user `matmobile`, its password in the scratchpad of the session). The sample folder of the test MatPhoto is `chmod -R a+rwX` (the container runs as uid
  1654; else `PUT …/marks` answers 500 "Der Server hat den Zugriff verweigert.").
- **MatDo**: every command of `build.sh`/`mac.sh` takes `APP=MatDo` (default MatPhoto): `APP=MatDo scripts/mac.sh test|screenshots|run|archive`
  (`TEST_ONLY=<class>` runs one class of the unit tests). Its own simulator on the Mac mini: "MatDo iPhone 18 Pro Max"
  (`SIM_UDID=DF678547-21C8-433A-894E-191D9E3EF725`); a worktree builds in `MAC_DIR=Development/MatMobile-<name>`. DEBUG hooks (`Shared/Account.swift`):
  `MATDO_DEMO=1` = the list "Privat" on this iPhone, synced with the ThixCloud `DemoCloud` (a MatCloud in memory, `Shared/Debug/FakeServer.swift`, with sample tasks around
  today – the screenshots; seeded anew every start, so the copy of the list on the iPhone of an earlier start is removed then); `MATDO_SERVER` + `MATDO_TOKEN` = the connection `test-matdo` (the token of a device sign-in of a test MatDo:
  `node scripts/test-token.mjs <MatDo> matdo-ios "<device name>"` in the MatDo repository – it signs in as `admin@example.com` / `Start12345`; never print
  or commit the token, keep it in the scratchpad); `MATDO_CLOUD_SERVER` + `MATDO_CLOUD_TOKEN` a test cloud; `MATDO_SHOW=<id>` shows that list;
  `MATDO_RESET=1` starts as if nothing were connected (what is added then is kept only in memory: the first start every run); `MATDO_KEEP=1` (`run` sets it) keeps them; `MATDO_APPEARANCE=dark|light`; `MATDO_NO_ASK=1` asks
  no permission for notifications (the screenshots). `test` hands the `MATDO_*` to the unit tests: `LiveMatDoTests` then runs a quick add, change, comment,
  check-off, reopen, schedule (a day, time and rule, then none) and delete against the test MatDo (skipped without). The unit tests talk to `FakeCloud` and `FakeMatDo` (`Tests/FakeMatDo.swift`) through
  `FakeServerProtocol` (offline, a lost answer, a push that loses, a revoked token). The tour (`UITests/ScreenshotTests.swift`): welcome, then the demo list
  light (`test2Tour`: Heute, quick add, Demnächst, a task, its date, the menu, Eingang, Projekte, a project, Erledigt, Suche, settings) and dark, the test
  MatDo (`test4MatDo`, skipped without it; it ADDS a task there each run), the first start on this iPhone (`test5Local`/`test6LocalDark`: welcome,
  "Auf diesem iPhone loslegen", an empty Heute, two quick adds, settings, the list's page, its switch of the sync → the sign-in), and the widgets
  (`test7Widgets`: the gallery, home and lock screen, light and dark), the swipe and the schedule sheet (`test8SwipeAndSchedule`: swipe → Löschen → the
  question → gone, also from Eingang; swipe → Planen → Morgen keeps 18:00; the menu's Planen opens the sheet, its Löschen deletes; `test9SwipeAndScheduleDark`
  the swipe and the sheet in dark); `ParityScreenshotTests` (`SCREENSHOT_CLASS=ParityScreenshotTests`, needs a test MatDo seeded with a team – the
  throwaway on ve-docker-2 port 14861 of 10.12., `seed.mjs` in the scratchpad of that session: Ben, "WG Lindenstraße", "Haushalt" with a rotation): the menu with
  Projekt, Projekte with the team, Teams, the team, the Putzplan, a team project, sorting, a task with assignee and Reihum, Mir zugewiesen, the settings head and
  the keywords, light and dark – every screen fails on English words left in German (`german(_:)`). `ParityMatDoTests`/`ParityLocalTests` (order, sections,
  a team project, rotation, archive, labels, Mir zugewiesen, teams and plan, keywords of a local list); `LiveMatDoTests.testATeamWithAProjectARotationAndItsPlan`
  (skipped without `teamAdmin`). `ScheduleTests` (quick days, resolve, changes), `TaskActionStoreTests` (delete with the sub-tasks in a local list –
  a restart, the widgets' snapshot –, a ThixCloud list – tombstones –, a MatDo list – a change queued before the delete –; schedule in all three). `LocalStoreTests`: a new list, quick add, a repeating check-off, a restart,
  deleting, switching the sync on (push, the cloud list down, the account's keywords stay) and off, a new synced list, the migration of 0.1, one list per
  account; `WidgetTests`: the snapshot, the views, a check-off in a widget made once by the store, the links; `ShortcutTests` (the intents' `run`/`perform`:
  add with project, section, labels – a new one –, priority, date, deadline, description on this iPhone; the text alone; a repetition in words; refusals
  that make nothing; get today/upcoming/inbox/project/label/overdue/priority; complete – repeating – and reschedule; a MatDo through its queue with a new
  label, a project chosen over `#Arbeit`, a section, a team member as assignee, complete, reschedule; offline: the entity finds MatDo's number later;
  the queries of tasks, projects, sections, labels). Test MatDo of the MatDo agent: http://10.10.238.204:14860 (9.12.2026).
- **MatPaper**: `APP=MatPaper scripts/mac.sh test|screenshots|run|archive`; its own simulator "MatPaper iPhone 18 Pro Max"
  (`SIM_UDID=80F3215E-BAFD-467A-94C4-C607965674FD`), a worktree builds in `MAC_DIR=Development/MatMobile-<name>`. The throwaway test MatPaper: ve-docker-2
  `~/matpaper-mobile-test` (`docker compose`, image `ghcr.io/real-ttx/matpaper:latest`, http://10.10.238.204:14840, invented letters only);
  `node scripts/matpaper-test-token.mjs http://10.10.238.204:14840 --seed` sets it up (admin@example.com / Start12345, a storage location "Archiv",
  eleven drawn letters – eight filed, three in the inbox (the Quittung's letterhead and web address make MatPaper suggest two new names – once the
  tour made "Bäckerei Sonnenschein GmbH", it is the existing one –; the Abschlagsplan gets the Stadtwerke by itself; a letter missing by its file name is uploaded again, so a changed letter is deleted on the test MatPaper and seeded anew) – and, for an administrator with `tasks`, two import rules ("Scanner Flur" on `/data/scanner`, "Rechnungen Postfach" switched off on an invented server) and the backup "Nachts sichern", each run once) and prints the key of a device sign-in – keep it in the scratchpad, never print or commit it.
  DEBUG hooks (`Shared/Account.swift`, `App/Scanner.swift`): `MATPAPER_SERVER` + `MATPAPER_TOKEN` = the connection `test-matpaper` (`MATPAPER_KEEP=1`
  saves it for the extensions), `MATPAPER_RESET=1` (nothing connected; a sign-in kept in memory), `MATPAPER_APPEARANCE=dark|light`,
  `MATPAPER_FAKE_CAMERA=1` (the simulated camera of the scanner), `MATPAPER_FAKE_SCAN=1` (Scan gives two drawn pages without the camera), `MATPAPER_NO_BROWSER=1` (the sign-in opens no page),
  `MATPAPER_WIDGET_GALLERY=1`. `test` hands them to the unit tests: `LiveMatPaperTests` (the store, search, thumbnail, file; a scan uploaded, filed with
  new names, changed, into the bin, back, away; ignore and back) – skipped without. The tour (`UITests/ScreenshotTests.swift`): `test1SignIn` (welcome,
  address, code – the test allows it on the test MatPaper as the test account, then the documents), `test2Tour` (documents, search, filter, a
  document, QuickLook, the editor, a tag found by typing (11b, 11c) and by browsing (12a), the inbox and its review (21: "1 von 3", down to the next; writing: 21a the bakery suggested, 21b taken – checked, named under "Übernehmen legt es so ab" –, tapped again = put back), the tab Scannen → the scanner takes two sheets by itself → the upload sheet
  with the title read → the page editor and its preview → upload → the queue → the confirm editor → a swipe "Löschen und sperren" → the question (cancelled) → the review of the scan: no Ignorieren (it is staged), Löschen und sperren in the bar → the next document with its line (22) →
  gone: it WRITES – a blocked scan stays on the test MatPaper's blocklist), then the tab Aufgaben (70 rules, 71 a rule – run now when writing –, 72 the history, 73 a log, 74 the exports); `test3TourDark` (the same without writing), `test4Widgets` (the gallery light and dark). Screenshots in `docs/images/matpaper/` (none that shows the address of a server: the sign-in code and the settings stay out of the docs).
  The test NAS: Samba `matpaper-test-nas` on ve-docker-2 (`dockurr/samba`, 10.10.238.204:14446, share `Ablage`, user `matpaper`, its password in the
  scratchpad of the session, `matpaper-nas.env`), the folder `Familienablage` = ThixPaper's own `SampleDocuments` (15 invented letters, the catalog, two
  saved searches) with thumbnails and texts in `.thixpaper/cache` (made by a small console program over ThixPaper.Core, `~/matpaper-mobile-test/nas`).
  `MATPAPER_NAS_HOST` + `_SHARE` + `_FOLDER` + `_USER` + `_PASSWORD` = the connection `test-nas`, `MATPAPER_NAS_SHOW=1` shows it; `LiveLibraryTests`
  (the walk, names, a saved search, the text search, both kinds of thumbnails, a file; a scan into Eingang with its sidecar, " (2)", deleted and
  blocked: trash, blocklist, journal) and
  the tour `test5Library` (documents, the text search, a saved search, a document, QuickLook, the inbox, a scan into Eingang, deleted and
  blocked by a swipe, settings, the setup) / `test6LibraryDark`.
- **MatGate**: `APP=MatGate scripts/mac.sh test|screenshots|run|archive`; its own simulators "MatGate iPhone 18 Pro Max"
  (`SIM_UDID=0E0E172D-63E4-438E-B289-E8B2698A04B4`) and "MatGate iPad Pro 13 (M5)" (`SIM_UDID=8CE75E6A-3313-4F49-9A5D-43629776D371`, iOS 27.2); a
  worktree builds in `MAC_DIR=Development/MatMobile-<name>`. Unit tests (`Apps/MatGate/Tests`): `LibraryTests` (a library.json written by ThixGate's own
  records and serializer on .NET 10 as the fixture: every field, an unchanged round trip, unknown keys and other cases kept, enums as numbers, the rules,
  the store), `LibraryTreeTests` (own and Matgate folders, ThixGate's folder ids, search), `KnownHostsTests` (+ vault, the keychains), `MatgateAPITests`
  (`MatgateStub` URLProtocol: health, the device sign-in, me, library 200/304 with If-None-Match, the accounts – copy, 304, 401 signs out, logout),
  `MatgateSignInStoreTests` (the token kept when `me` fails, asked again, a 401 keeps nothing, no token to an address that is no Matgate) and
  `LiveMatgateAPITests` (`MATGATE_SERVER` + `MATGATE_TOKEN`: health, me, the library and its 304, the store, a revoked token = signed out
  everywhere, a refused code; skipped without). The live sign-in: `MATGATE_SIGNIN_SERVER=http://10.10.238.204:14850
  SCREENSHOT_CLASS=MatgateSignInTests scripts/mac.sh screenshots` (Welcome → Mit Matgate anmelden → the address → the code, allowed by the test on
  `/app/device` through `Tests/MatgateWebSignIn.swift` – also compiled into the UI tests – → the section Matgate with "Labor" and its four
  connections; its screenshots show the address: never into the docs). Pass the token through a variable read from the scratchpad and filter it
  out of the output (`sed "s/$T/<token>/g"`).
  Screenshots: `ScreenshotTests` (`test1FirstStart` with `MATGATE_RESET`: welcome, sign-in, empty, the form, the first connection; `test2Library` /
  `test3LibraryDark` with `MATGATE_DEMO`: library, the Matgate, a folder, the menu, the form, a session, sessions, settings, search;
  `test4DemoSession`/`test5DemoSessionDark`: a picture, a click, typing, the key bar and its second page, the display menu, held across;
  `test6LiveVNC`, `test7LiveRDP` (needs the RDP engine), `test8Matgate` ("Test VNC", "Test RDP" of the test Matgate), `test9Terminal` (the demo shell:
  host key, `ls`, Ctrl+C from the bar, page 2, text size, across, exit and "Neu verbinden", the SSH form – 40…46), `test10LiveSSH` – skipped without their
  variables, their screens `live-*` never for the docs), `SessionModelTests` (a fake backend and clock), `TerminalModelTests` (a fake SSH backend) and
  `SCREENSHOT_CLASS=IPadScreenshotTests` on the iPad simulator (sidebar, a folder, the Matgate, a session across and upright, settings – light and dark –,
  `test4Terminal` a desktop and a terminal in two tabs,
  `test3Narrow`). The engines are tested with `swift test` on the Mac (no simulator): `MAC_PKG_DIR=Development/MatRemote-<name>
  scripts/mac-package.sh MatRemote test --filter <Module>Tests` (MatRemoteCoreTests, MatRDPTests, MatVNCTests, MatgateScreenTests, MatSSHTests; every `MATGATE_*`
  goes along; `MAC_TAIL` lines of output; a release run: `test -c release -Xswiftc -enable-testing`). Parallel work: a Mac folder each
  (`MAC_DIR`, `MAC_PKG_DIR`), one build at a time per folder; the two MatGate simulators are shared – check `ssh mac-mini "pgrep -fl xcodebuild"`
  first, else `xcrun simctl create "MatGate <name> iPhone" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max
  com.apple.CoreSimulator.SimRuntime.iOS-27-2` and delete it afterwards.
- MatDo's icon: from the Matthix icon system (Matthix.Apps `docs/ICONS.md`), never drawn by hand – the rule and the commands are in MatDoMobile's CLAUDE.md (the app lives there since 11.12.2026; `Apps/MatDo` here is an old copy).
- CI: `.github/workflows/ios.yml` (macos-26 with its newest Xcode – 26.6 on 13.12.2026, older than the Mac mini's 27.2: an expression its compiler cannot type-check is split up –; MatRemote's `swift test` and MatGate's unit tests; dispatch and pull requests; GitHub's macOS runners sometimes get no machine – dispatch again). MatPhoto, MatDo and MatPaper are tested in their own repositories.
- **Release** (`docs/RELEASE.md`): `scripts/mac.sh archive` = an unsigned Release archive checked (every bundle – MatPhoto: app, share extension, widgets; MatDo: app and `MatDoWidgets.appex`; MatPaper: app, `MatPaperShare.appex`, `MatPaperWidgets.appex`; MatGate: the app – with `PrivacyInfo.xcprivacy`, one build
  number, no `MATPHOTO_*` / `MATDO_*` / `MATPAPER_*` / `MATGATE_*` of the DEBUG hooks in the binary) – run it after a change of `project.yml` or of a DEBUG hook; `scripts/mac.sh testflight` = signed
  (automatic signing with the team key of App Store Connect, `-allowProvisioningUpdates`) and uploaded (`scripts/testflight.sh`). Over SSH the login
  keychain is locked: the script uses `matmobile-build.keychain` (its own password in `~/.appstoreconnect/keychain-password`) as the default while it
  runs. The key (`~/.appstoreconnect/private_keys/AuthKey_<id>.p8`) lies only there (chmod 600) – never in the repo, a log or a chat, never print it; `matmobile.env` holds TEAM_ID and
  ASC_ISSUER_ID. A new use of an API with a required reason (UserDefaults, free space, file times, uptime …) goes into the privacy manifests.
- App icon: every app's icon comes from the Matthix icon system (Matthix.Apps `docs/ICONS.md`): source `Matthix.Apps/proposals/icon-system/icons/<Id>-bleed.svg` (until the product's own repository has `branding/icon-bleed.svg`), rendered with `node Matthix.Apps/tools/icon-system/render.mjs <Id> --png bleed 1024 AppIcon.png --rgb` (and `Logo.png` of `Logo.imageset` in its size, `--rgb` too); never drawn by hand. MatPhoto, MatDo and MatPaper live in their own repositories since 11.12.2026 (their `Apps/` folders here are old copies).
