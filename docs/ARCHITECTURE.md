# Architecture: Hey Genda Apple clients

The Mac app (this repository) and the iPhone app ([heygenda-ios](https://github.com/heygenda/heygenda-ios)) share
one Swift package, `HeyGendaKit`. Only the thin platform shells differ.

```
heygenda-macos/                        heygenda-ios/
├─ HeyGendaKit/  (canonical)  ──►    ├─ HeyGendaKit/  (mirror, identical; CI compares the content hash)
├─ Sources/HeyGendaMac/  AppKit shell├─ App/  UIKit shell (PhoneRoot, BGTask, notifications)
├─ App/ Info.plist, entitlements     ├─ UITests/  XCUITest (functional + screenshots)
└─ scripts/ build-app, screenshots   └─ project.yml (XcodeGen), scripts/
```

Mirroring keeps each repository self-contained and buildable offline. `scripts/sync-kit.sh` (here) copies the package;
`scripts/kit-hash.sh` gives the same content hash in both repositories, and heygenda-ios CI fails when they differ.

## Layers

| Layer | Where | What |
| --- | --- | --- |
| Model | `HeyGendaKit/Model` | `TodoTask`, `TaskList`, `ListGroup`, `Note`, `NoteFolder`, `CalendarEvent`, `Tag`, `TagLink`: typed views over the **contract JSON** (todo-v1, notes-v1, calendar-v1, tags-v1, tag-links-v1). Setters edit the JSON in place, so fields written by other clients survive (the golden fixture round-trips unchanged). `Wire` strips device-local state (reminder delivery, group collapse) for the cloud and restores it on the way in. |
| Rules | `HeyGendaKit/Rules` | Ports of the normative Windows/Android rules: recurrence with series anchor, completion, smart views and sort, overdue, events (UTC + zone vs. dates, DST), tags (NFC case fold, derived link ids), note merge (LCS), meeting-note template, attachment three-way merge. Pure functions. |
| Store | `HeyGendaKit/Store` | SQLite through GRDB 7: `records(kind, id, json, version, remote_json, deleted_utc)`, `outbox`, `completions`, `sync_issues`, `kv`, `blobs` (content-addressed files), FTS5 `search`. Every user action in `Workspace` is one transaction; once Cloud Sync is set up the outbox row is written in the same transaction. Deletes are tombstones. Migrations through `DatabaseMigrator`. |
| Isolation | `Store/Partitions.swift` | One database directory per partition. An unbound local partition joins the first account that signs in; a different account gets a new, empty partition. Sign-out keeps the partition bound to its account or removes it. |
| Cloud | `HeyGendaKit/Cloud` | `APIClient` (URLSession, bearer tokens, refresh rotation, failover across discovered endpoints only on transport errors and 502/503/504), `Discovery` (Ed25519 with CryptoKit; all rules of infra `discovery/README.md`), `SyncEngine` (actor; ADR 0005), `Planner` ("Plan for me"). |
| UI | `HeyGendaKit/Sources/HeyGendaUI` | SwiftUI shared by both apps: `AppModel` (`@Observable`, snapshots reloaded after each committed write), theme tokens, To-do, Notes (WKWebView host for the shared editor), Calendar, Tags, Search, Settings, Contacts, Fixtures. |
| Shell | Mac `Sources/HeyGendaMac`, iPhone `App/` | Windows-style header, module tabs and split panels on the Mac; Android-style tabs on the iPhone. Menus, shortcuts, deep links, notification routing, background refresh. |

## Sync (ADR 0005, same behaviour as Android `SyncEngine`)

- **Local first.** The UI writes the local copy; the outbox stores *which* record changed (kind, id, mutation id), not a
  payload. At push time the mutation is built from the current state: `create` (never synced), `delete` (tombstone with
  a version), or `patch` = merge patch from the last server copy (`remote_json`) with removed fields as `null`. Several
  offline edits therefore coalesce into one mutation; a create followed by a delete sends nothing.
- **Order.** Push (parents first: groups, lists, tasks, folders, notes, events, tags, links), then pull the change feed,
  then merge duplicate tags, download pictures, and push again if conflict copies were created.
- **Pulled changes never overwrite unsent edits.** Records with an outbox row are skipped; the server decides on push.
- **Conflicts keep both.** The server copy takes the original id; the local version becomes "… (conflict copy)" and is
  pushed in the same run; a Sync issue is recorded (notes remember the copy for Compare). Task attachments merge
  three-way first; when only attachments differ there is no copy.
- **Errors never delete local data.** `410 CURSOR_EXPIRED` → bootstrap again, outbox kept. `404 TENANT_NOT_FOUND` →
  sync off, data kept. `ENTITLEMENT_REQUIRED` → plan required / read-only plan. Network errors → Offline.
- **Files.** Note pictures and task files are content-addressed (SHA-256), uploaded before the record that uses them,
  downloaded after a pull (pictures) or on demand (files), and verified by hash.

## Notes editor

The editor is the shared Tiptap bundle from heygenda-backend `contract/notes-editor` (manifest checked into
`HeyGendaUI/Resources/notes-editor`, byte-identical to Android's copy). `EditorController` implements the documented
host bridge (`ready`, `change`, `storeImage`, `pickImage`, `openLink`, `checklistToTask`, `flush`, `insertAsset`, …).
The page is served through the private scheme `alondra-editor://`; pictures through `alondra-asset://` from local
files. WebKit cannot serve `https://assets.alondra1.invalid` from an app, so the host maps that origin to its private
scheme while serving the bundle (documents store picture ids only, so stored notes are unaffected). Every other request
and navigation is refused; web, mail and phone links open in the default app.

## Security

- Refresh tokens and the session live in the Keychain (`…ThisDeviceOnly`, after first unlock); access tokens only in
  memory. No secrets in synced data, logs, diagnostics or screenshots (fixtures use in-memory secrets).
- Mac: App Sandbox with network client, user-selected files and Contacts; ad-hoc signed DEV build. iPhone: data
  protection `completeUntilFirstUserAuthentication`, data excluded from backup.
- TLS only to dev endpoints from signed discovery; a fixed address is accepted only for loopback or dev hosts.
- Attachments: type sniffed from bytes, names sanitised, apps and scripts never opened (share only). Note HTML is never
  rendered outside the sandboxed editor page with its CSP.

## Choices

| Concern | Choice | Why |
| --- | --- | --- |
| Minimum OS | iOS 17, macOS 14 | `@Observable`, `NavigationStack`, SwiftUI `Layout`, `fileExporter`; GRDB 7 supports both. |
| Persistence | GRDB 7.5.0 (pinned) over system SQLite, FTS5 | Same SQLite model as Windows/Android; raw SQL migrations. |
| Concurrency | Swift Concurrency (`SyncEngine` actor, async API), Swift 5 language mode | Strict Swift 6 checking left for a later pass. |
| Project | SwiftPM for the Mac app; XcodeGen spec for the iPhone app | The Mac app builds with Command Line Tools only; the iOS project is generated in CI. |
