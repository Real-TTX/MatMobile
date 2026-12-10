# MatDo: the web app (PWA) and the iPhone app

What MatDo's web app (`MatDo/src/MatDo/Pages`, README "Auf einen Blick", 10.12.2026) offers, and what the iPhone app (`Apps/MatDo`) had before and has
now. "MatDo" = a list on a MatDo server; "local" = a list on this iPhone, with or without the sync of ThixCloud – there are no teams there (FORMAT.md: a
cloud list belongs to one account), so the team features are not shown for it, never faked.

Server side (MatDo branch `feature/app-api-teams`, not deployed): `GET|POST|PATCH|DELETE teams`, `teams/{id}/members` (add by address, role, remove,
leave), `teams/{id}/plan` (the Putzplan of a week), `teamId` on `POST|PATCH projects`, the field `rotation` of a task (`PATCH tasks/{id}`), `authorId` of a
comment, features `teamAdmin`, `rotation`, `reorder` in `me` (MatDo `docs/APP-API.md`, tests `AppTeamsTests`).

| Feature (web) | PWA | App before | App now | Note |
|---|---|---|---|---|
| **Teams** | | | | |
| List of one's teams, role, members, projects (`/Teams`) | ✓ | – | ✓ MatDo | Projekte › Zusammenarbeit › Teams (`TeamsView`); needs the network |
| Create a team (name, description, colour) | ✓ | – | ✓ MatDo | `TeamEditor`, the creator is its owner |
| Change / delete a team (owner) | ✓ | – | ✓ MatDo | deleting keeps its projects as the deleter's own |
| Members with roles ("who is in it") | ✓ | – | ✓ MatDo | `TeamView`: name, address, Eigentümer/Mitglied, "(du)" |
| Add a member by the address of their account | ✓ | – | ✓ MatDo | one message for "no account" and "already a member", as the web |
| Change a role, remove a member (owner); leave (every member, not the last owner) | ✓ | – | ✓ MatDo | context menu / swipe; tasks of someone who goes lose the assignee |
| Team projects in the menu, grouped by team | ✓ | marked only | ✓ MatDo | Projekte: a section per team with a link to the team |
| Make a project a team project / personal again | ✓ | – | ✓ MatDo | `ProjectEditor` "Geteilt mit"; asks first: assignees and rotations go |
| From a team project to its team and members | ✓ (menu icon) | – | ✓ MatDo | project menu › "Team und Mitglieder" (personal: "Mit einem Team teilen") |
| Assign a task to a member | ✓ | ✓ | ✓ | task page; the row shows the assignee |
| Filter "Zugewiesen" (to me / to others) | ✓ | – | ✓ MatDo | Suche chip "Zugewiesen", preset "Mir zugewiesen" (with team projects) |
| Rotation of a repeating task ("Putzplan") | ✓ | – | ✓ MatDo | task page › "Reihum" (order by dragging); MatDo hands over at each check-off |
| Putzplan of a team (week, person by person, check-off, done by) | ✓ | – | ✓ MatDo | `PutzplanView`, week back/forward |
| **Tasks** | | | | |
| Quick add with marks, chips, keywords, defaults of the page | ✓ | ✓ | ✓ | MatDo lists: MatDo's parser (`tasks/quick`, `parse`); per-day "+" in Demnächst now too |
| Date panel (quick days, calendar, time, repeat presets and own rule) | ✓ | ✓ | ✓ | `ScheduleSheet` |
| Priority, labels, deadline, description | ✓ | ✓ | ✓ | |
| Project and section of a task | ✓ | ✓ (page); menu "Move to" | ✓ | the long-press menu says "Projekt" (as the web's field) with the sections of each project |
| Sub-tasks (tree, fold, add) | ✓ | ✓ | ✓ | |
| Comments with author | ✓ | ✓ | ✓ | only one's own can be deleted (as the web; `authorId`) |
| History of check-offs (who, when, for which date, next) | ✓ | ✓ | ✓ | task page "Verlauf", Erledigt (by whom in MatDo lists) |
| Reopen the newest check-off | ✓ | ✓ | ✓ | |
| Swipe: complete / schedule / delete; long-press menu | ✓ | ✓ | ✓ | |
| Drag & drop order | ✓ | – | ✓ | project menu › "Aufgaben sortieren" (each part, sub-tasks go along); MatDo `tasks/reorder` |
| Heute with overdue and "Verschieben" (the sheet of the swipe for all of them) | ✓ | ✓ | ✓ | |
| Demnächst (14 days) | ✓ | ✓ | ✓ | |
| Counts in the menu (Heute red when overdue, Eingang, projects) | ✓ | projects only | ✓ | tab badges Heute and Eingang |
| **Filter & search** | | | | |
| Text search | ✓ | ✓ | ✓ | also labels and comments |
| Filter priority, label, date (overdue/today/7 days/none), project | ✓ | ✓ | ✓ | |
| Filter assigned | ✓ | – | ✓ MatDo | see Teams |
| Sort (manual, date, priority, name, created; descending) | ✓ | – | ✓ | Suche and the filters (icon in the bar) |
| Completed as a filter | ✓ | ✓ | ✓ | |
| Saved filters | – | – | – | the web has none (presets only, as the app) |
| **Projects, sections, labels** | | | | |
| Project: name, colour, favourite | ✓ | ✓ | ✓ | |
| Archive / restore a project | ✓ | – | ✓ | editor and context menu; Projekte › Archiv |
| Favourites group | ✓ | star only | ✓ | projects and labels |
| Sub-projects (`parentId`) | API only | – | ✓ | editor "In Projekt", indented under the parent (the web shows them flat) |
| Sections: add, rename, delete | ✓ | ✓ | ✓ | |
| Sections: order | ✓ (sort order field) | – | ✓ | project menu › "Abschnitte sortieren" |
| Delete a project (with its tasks) | ✓ | ✓ | ✓ | |
| Completed tasks of a project (filter "Erledigt") | ✓ | – | ✓ | project menu › "Erledigte zeigen" |
| Labels: add, delete | ✓ | ✓ | ✓ | |
| Labels: rename, colour, favourite | ✓ | – | ✓ | `LabelEditor`, context menu |
| A project as a list, a board (Kanban) or a calendar – the project's field `view`, the same on every device | ✓ (10.12.2026) | – | ✓ | Ansicht › Darstellung; board: a column per section, drag a card or its menu; calendar: month/week, drag onto a day, tap the chosen day to add |
| **Settings** | | | | |
| Keywords (Schlüsselwörter) with "Ausprobieren" | ✓ | – | ✓ | local lists: editable (the cloud account's); MatDo: shown, changed in its web (link) |
| Reminder at the time or 10/30/60 min before | ✓ | at the time | ✓ | local notifications of this iPhone |
| Daily overview at a time | ✓ | – | ✓ | the next 7 days, each with what is due |
| Number on the app icon | ✓ | ✓ | ✓ | |
| Head of the menu: logo and name | ✓ | – | ✓ | `MatAppHeader` (MatKit) at the top of the settings, with version and the list shown; MatPhoto too |
| Profile (name, language, time zone, theme) | ✓ | – | – | the iPhone's language and appearance; the name of this device |
| Webhooks, connected apps, password, your data (GDPR), hotkeys | ✓ | – | – | web only (account and server matters; the app is one of the connected apps) |
| Administration (users, connections, system) | ✓ | – | – | web only |
| **Sync** | | | | |
| Live changes | ✓ | ✓ | ✓ | events / long poll |
| Offline | notes only | everything, queued | everything, queued | the app is better here |

Still missing, and why: the profile, webhooks, password, data export and administration stay in the web (they belong to the account or the server, not to
a list on a phone); saved filters exist in neither. Teams need the network (the list of teams, members and the plan are read when opened); a team change
reaches the tasks with the next sync. The keywords of a MatDo account are changed in its web (the app API has no call to write them).

## German everywhere

The long-press menu had "Move to" (in German "Verschieben nach" – the key was there, so `check-strings.mjs` had nothing to report); it is "Projekt" now,
as the field of the web's page of a task, with the sections. `ParityScreenshotTests` walks every screen of a MatDo list in German (Heute, the menu and
its submenu, Projekte, Teams, a team, the Putzplan, a team project and its menu, sorting, a task, Reihum, Suche, the settings) and fails on any text or button
that is one of the app's English words – the run of 10.12. found none (the keywords screen is left out: its words are data in both languages).

## Screenshots (10.12.2026, German, test MatDo with a team)

| Menu: Projekt with sections | Projekte with the team | The team | Putzplan |
|---|---|---|---|
| ![](images/matdo-21b-menu-project.png) | ![](images/matdo-22-projects-team.png) | ![](images/matdo-24-team.png) | ![](images/matdo-25-putzplan.png) |

| A team task (assigned, Reihum) | Settings with the app at the top | The team, dark | MatPhoto's settings |
|---|---|---|---|
| ![](images/matdo-28-task-team.png) | ![](images/matdo-30-settings-header.png) | ![](images/matdo-24-team-dark.png) | ![](images/16b-settings-header.png) |
