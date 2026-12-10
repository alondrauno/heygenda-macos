# Feature map and parity matrix: Hey Genda for Mac and iPhone

One table for both Apple clients, because they share `HeyGendaKit` (core and SwiftUI). The Mac follows the
**Windows** app, the iPhone follows the **Android** app. IDs match the Windows and Android maps (`TODO-…`, `NOTE-…`).
The same file is kept in heygenda-ios.

**Status:** **Done**: implemented and covered by the named tests. **Partial**: works with the stated limit.
**Gap**: not implemented. **Blocked**: needs something outside these repositories (see
[DELIVERY-NOTES.md](DELIVERY-NOTES.md#blockers-and-owner-decisions)). Nothing is marked Done without a test or a
recorded manual check.

**Tests:** `K` = HeyGendaKit unit tests (Swift Testing, `swift test`), `E2E` = two-device test against the real
backend devserver (`DevServerIntegrationTests`), `UI-i` = iPhone XCUITest (CI), `S` = shown in the committed
screenshots (Mac: generated locally; iPhone: generated in CI). Code paths are relative to `HeyGendaKit/Sources/`.

## Shell and navigation

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| SHELL-NAV-01 | iPhone: My Day, Planned, Lists tabs (no standalone Notes or Mail: Todo-first desktop spec §8); calendar is Planned's Calendar view | Android `AppNavigation.kt` | iPhone `App/PhoneRoot.swift` | UI-i `testTodoTabsAndModuleSwitcherWithoutNotesOrMail`, `testANoteIsNeverOpenedOrFound`, S | n/a | Done |
| SHELL-NAV-02 | Mac: header with rounded module tabs (To-do, Calendar, Contacts, plus Notes and Mail when turned on), sidebar · content · details panels, resizable | Windows `MainWindow.xaml`, UI-DESIGN | Mac `Sources/HeyGendaMac/MacShell.swift` (HSplitView) | S | Done | n/a |
| SHELL-NAV-04 | AL1-SPEC-0024 §4 limits: the To-do sidebar width (and the Notes scopes and list columns) is kept across restarts, clamped to each panel's range; lists and groups reorder by drag and drop in the navigation (list on list: its place in that group, after it when dragged downwards; list on group: end of that group; group on group: its place), with the same synced `position` semantics as Move up/down and Move to group, which stay as the keyboard alternative; tasks still drop on lists (Mac) | Web `Sidebar.tsx` | `PanelWidths.swift`, Mac `SplitMemory` (NSSplitView divider restore and save), `AppModel.dropNav`, `NavDrag`, `TodoNavigation.listItem/groupBlock` (`NavDraggable`, `dropDestination`; shared with the iPhone Lists screen) | K `NavigationDragTests` (3); manual 2026-12-10: a saved 340-pt sidebar is restored on launch and the first layout does not overwrite it (window captures); dragging itself not driven by an automated UI test (XCUITest runs in CI only) | Done | Done (shared view; not checked on a device) |
| SHELL-NAV-03 | Deep links `alondra1://task|note|event/{id}` | Android | `App.swift` / `HeyGendaApp.swift` (`AppDelegate.open`) | manual | Done | Done |
| SHELL-MOD-01 | iPhone module switcher for Mail, Calendar, Contacts (accessible menu) | spec | `PhoneRoot.toolbar` | UI-i | n/a | Done |
| SHELL-KEY-01 | Menu bar commands and shortcuts (⌘N task, ⇧⌘N note, ⌘1–5 modules, ⌘E search, ⌘R sync, ⌘↩ complete, Delete) | Windows shortcuts | `AppCommands` | manual | Done | n/a |
| SHELL-DND-01 | Drag a task onto a list in the sidebar | Windows | `TodoModule.listRow` (`dropDestination`) | manual | Done | n/a |
| SHELL-CTX-01 | Context menus on tasks, lists, notes, events | Windows | `TaskMenu`, `ListContextMenu`, `NoteMenu` | manual | Done | Done (long-press) |
| SHELL-ONB-01 | First run: welcome, start with examples or empty; on the Mac also choose Notes and Mail (both off by default) | Android `WelcomeScreen`, Todo-first desktop spec §5 | `HeyGendaUI/Fixtures.swift` (`WelcomeView`) | manual | Done | Done |
| SHELL-FEAT-01 | Mac optional modules: To-do always on; Notes and Mail off until chosen; Settings → Features; an existing install with notes keeps Notes; a damaged saved choice falls back to To-do only and says so; a turned-off module shows no tab, menu command, search results, links or picture downloads | Todo-first desktop spec §4–§7 | `HeyGendaKit/Core/Features.swift`, `AppModel.setModule`, `FeaturesSettings`, `MacShell` | K `FeatureTests`, S `todo-only-my-day`, `settings-features` | Done | n/a (no Features page: spec §8) |
| SHELL-SRCH-01 | One search across tasks, notes (full text, only while Notes is on: Mac), events, #tags; module-scoped on Mac | Android `SearchRepository`, Windows | `Workspace.search` (SQLite FTS5), `SearchView` | K, UI-i `testSearchFindsTasks`, S | Done | Done |
| SHELL-UNDO-01 | Undo for complete, delete, trash | Android | `AppModel.offerUndo`, `UndoBar` | UI-i `testQuickAddCompleteAndUndo` | Done | Done |
| SHELL-WIN-01 | Native window controls, multiple monitors, resizable panels | Windows | AppKit window, `WindowConfigurator` | manual | Done | n/a |

## To-do

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| TODO-TASK-01/02 | Create, edit, delete, complete, reopen; title 1–500, notes, important | Windows `TaskBoard`, Android | `Workspace` tasks, `TaskDetailView` | K, UI-i, E2E | Done | Done |
| TODO-TASK-03 | Steps: add, check, reorder, remove; unknown keys kept | Android `TaskJson` | `TodoTask.subtasks` over contract JSON | K `typedViewsReadTheFixture`, E2E | Done | Done |
| TODO-TASK-06 | File attachments: private copy by SHA-256, upload before the task, download on demand with hash check, risky types share-only | Android `TaskFiles` | `Workspace.attach`, `SyncEngine.uploadTaskFiles/downloadTaskFile`, `AttachmentRow` | K `picturesAreCheckedFromTheirBytes`, S | Done | Done |
| TODO-TASK-06c | Files and the space's plan (AL1-SPEC-0014 T18, shared lists §3.9): the plan is read from `GET /v1/task-files/limits` when the account or space changes, with or without Cloud Sync, and remembered per space for offline starts; `unavailable` (Free) and `recovery` hide "Add file" and show the neutral note; existing files stay openable (downloadable in recovery); the server's `max_file_bytes`, `max_per_task` and quota are enforced; no account: local files as before | Windows `AttachmentAccess`, Android `36a2f97` | `Cloud/TaskFileLimits.swift`, `AppModel.refreshFileLimits/attachFiles`, `Workspace.attach(limits:)`, `TaskDetailView.attachmentsCard` | K `TaskFileAccessTests` (6: `withoutAnAccountLocalFilesWorkAsBefore`, `aFreeSpaceHidesAddingButKeepsExistingFiles`, `recoveryKeepsFilesDownloadableButAddsNothing`, `aPaidSpaceEnforcesTheServersSizeAndCountLimits`, `thePlanIsReadAgainWhenTheAccountChangesAndRememberedOffline`, `limitsParseTheContractAndKeepDefaultsForUnknownValues`) | Done | Done |
| TODO-TASK-06b | Attachment three-way merge on conflict | backend fixture `merge-attachments.json` | `AttachmentMerge` | K (shared cases) | Done | Done |
| TODO-TASK-08 | Move a task to another list (menu, detail, drag on Mac) | Android | `TaskMenu`, `TaskDetailView.listRow` | manual | Done | Done |
| TODO-TASK-10 | Task remembers the note it came from (`sourceNoteId`) | Android | `Workspace.taskFromChecklist` | manual | Done | Done |
| TODO-DATE-01…05 | Due date and time, My Day (explicit), repeats with series anchor, completion moves to next occurrence, start date | Windows `Recurrence` (normative) | `Rules/TaskRules.swift` | K `RecurrenceTests`, E2E | Done | Done |
| TODO-HIST-01 | Completion history, one record per occurrence, sent as `append_completion` | Android | `TaskCompletion`, `SyncEngine.mutation(for:)` | K, E2E | Done | Done |
| TODO-REM-01 | Several reminders per task; delivery state device-local | Android | `TaskReminder`, `Wire.outgoing/incoming`, `NotificationScheduler` | K `deviceLocalStateNeverTravels` | Done | Done |
| TODO-LIST-01…03 | Lists: create, rename, reorder, color, delete (asks: move tasks or delete); groups, collapse (device-local) | Android, Windows | `Workspace` lists/groups, `ListsManager`, `ListContextMenu` | K | Done | Done |
| TODO-VIEW-01 | My Day, Important, Planned, Upcoming, Overdue, All, Completed, Unscheduled | Windows `TaskQueries` | `TaskRules.matches` | K `viewsFollowTheSharedRules`, S | Done | Done |
| TODO-VIEW-02/03/06 | Sort (my order, due date, importance, created, title), status filter, counts from the same rules | Windows | `TaskRules.sort/counts`, `TaskListView.header` | K | Done | Done |
| TODO-ADD-03 | Quick add in context (My Day, Important, list) | Android | `AppModel.addTask(_:in:)`, `Composer` | UI-i | Done | Done |
| TODO-ADD-01 | Natural-language quick add (BL-030): today/tonight/tomorrow, weekdays, next week/month, in N days, month names, ISO and numeric dates (day or month first from the locale), times (3pm, 9:15, noon), repeats (every month, every 2 weeks, every weekday, daily…), "!" for important; offline, English keywords | Windows `NaturalDateParser` (same rules and vectors) | `Rules/NaturalDateParser.swift`, `AppModel.addTask(_:in:)` | K `NaturalDateParserTests` (17 vectors + recurrence/numeric), `NavigationDragTests.quickAddReadsNaturalLanguage` | Done | Done |
| TODO-DATA-01 | Export and import the `alondra1-todo` document | Windows | `TodoTransfer`, Settings → Privacy & data | K golden fixture | Done | Done |
| TODO-MAGIC-01 | Magic Lists ("Plan for me", backend `/v1/planning`); access gate (AL1-SPEC-0011 §8): guests get the "Unlock Magic…" account banner and no request; a plan without Plan for me (quota `entitled: false` or 403 `PLAN_REQUIRED`) gets the plan banner and no generate request; Create account / Sign in and View plans (read-only catalog) | Android `PlanForMe.kt`, Web | `Cloud/Planning.swift` (`Planner.access`, `generate(access:)`, `MagicGateText`), `PlanForMeView`, `MagicGateBanner` | K `MagicGateTests` (`guestsGetTheAccountGateWithoutAnyRequest`, `aPlanWithoutPlanForMeGetsThePlanGateAndNoGenerateRequest`, `planRequiredFromTheServerIsThePlanGate`, `theBannerUsesTheSharedWording`); generating itself manual (needs an entitled DEV account) | Partial | Partial |

## Notes

Standalone Notes are an optional module of the Mac app (off until chosen; Settings → Features) and are not shown on the
iPhone (Todo-first desktop spec). The rows below describe the Mac.

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| NOTE-EDIT-01 | Same rich editor as Windows and Android (shared Tiptap bundle): headings, font size and color, lists, checklists, tables, pictures, links, find | backend `contract/notes-editor` | `NoteEditor.swift` (WKWebView, host bridge, private schemes) | S | Done | n/a |
| NOTE-EDIT-08 | Unknown content kept; newer schema read-only | note-document-v1 | `NoteDocument.isReadOnly`, JSON store | K, E2E (unknown node round trip) | Done | n/a |
| NOTE-ORG-02…10 | All notes, Favorites, folders, Archive, Trash with counts; favorite, pin, archive, move; folders new/rename/delete (notes kept); Trash 30 days, empty (asks); sort; previews and thumbnails | Android | `NotesViews.swift`, `Workspace` notes | K, S | Done | n/a |
| NOTE-ORG-07 | Nested folders UI | Windows | parent ids kept, flat UI | — | Gap | Gap |
| NOTE-PIC-01/02/05 | Pictures from the picker (photo picker on iPhone, file picker on Mac) or paste; PNG/JPEG/GIF/WebP checked from bytes; 20 MB each | Android | `Workspace.storePicture`, `EditorController` | K | Done | n/a |
| NOTE-PIC-06 | Loading pasted web pictures | Windows | refused with a message (no outgoing requests from notes) | — | Gap | Gap |
| NOTE-SAVE-01/02/04 | Autosave after typing stops; save on leave/background; 2 MB limit | Android | `EditorController.flush`, `saveFromEditor` | manual | Done | n/a |
| NOTE-SRCH-01 | Full-text search | Android FTS4 | FTS5 `search` table | K | Done | n/a |
| NOTE-LINK-01/02/04 | Link a task or event; chips open it; meeting notes from an event | Android | `LinkPicker`, `NoteScreen.linkChip`, `Workspace.meetingNote` | K `meetingNotesTemplate` | Done | n/a |
| NOTE-LIST-03 | Checklist item → task, linked | Android | `checklistToTask` bridge message | manual | Done | n/a |
| NOTE-SHARE-02 | Share a note as text | Android | `NoteMenu` ShareLink | manual | Done | n/a |
| NOTE-SHARE-01 | Share text/pictures from other apps into a new note | Android | needs a Share extension target | — | n/a | Gap |
| NOTE-SYNC-01…05 | Notes, folders, pictures sync; conflict keeps both; banner and Compare; keep either, combine, keep both | Android `NoteMerge` | `SyncEngine.keepBoth`, `NoteMerge`, `NoteConflictView` | K `conflictKeepsBothVersionsAndReportsAnIssue`, `mergeKeepsEveryLine`, E2E | Done | Data synced, not shown |

## Calendar

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| CAL-VIEW-01/04/05/06 | Month grid with day panel, 60-day agenda, filter Events/Tasks/Both, add task or event from a day | Android | `CalendarViews.swift` | S | Done | Done |
| CAL-EDIT-01…04 | Create, edit, delete (Undo): title, description, all day, start, end, reminder; timed = UTC + zone, all-day = dates; end ≥ start; moving keeps duration | Android `EventRules` | `CalendarEvent`, `EventRules`, `EventEditor` | K `EventTests` (DST, all-day across zones) | Done | Done |
| CAL-MEET-01 | Meeting notes from an event | Windows template | `Workspace.meetingNote` | K | Done | Done |
| CAL-REP-01 | Repeating events | — (Android Gap; calendar-v1 has no recurrence) | — | — | Gap | Gap |
| CAL-ATT-01 | Attendees, provider calendars (Microsoft 365, Google) | Windows providers | needs provider OAuth for Apple bundle ids | — | Blocked | Blocked |

## Tags

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| TAG-01…06 | One tag across tasks, notes, events; unique by case-folded name; link ids identical to other clients; picker; filters; Settings → Tags with usage; show items; sync with offline duplicate merge | Android `TagRules`, backend | `EventTagRules.swift`, `Workspace` tags, `TagViews.swift`, `SyncEngine.mergeDuplicateTags` | K `TagTests` (shared vectors), `duplicateTagsMadeOfflineMerge`, E2E | Done | Done |

## Mail and contacts

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| MAIL-* | Accounts (Microsoft 365, Google, IMAP/POP/SMTP), folders, unified views, reading (HTML sanitized), compose/reply/forward/drafts, flags, archive, spam, delete, signatures, tags, archive search; ten accounts | Windows only | Mail module shows an explicit "not available yet" state | S | Blocked | Blocked |
| RULE-*, BLOCK-* | Incoming/outgoing rules, blocked senders | Windows only (single rule processor by design) | — | — | Blocked | Blocked |
| CONT-LIST-01/02 | Contacts list and search | Windows (provider contacts) | Apple Contacts (permission-based) | S (fixture source) | Partial | Partial |
| CONT-EDIT-01 | Create, edit, delete; pictures, several phones and emails, groups | Windows Gap | `AppleContacts.save/delete`, `ContactEditor` | manual | Done (device contacts) | Done (device contacts) |
| CONT-SYNC-01 | Provider contact sync | Windows | needs provider OAuth | — | Blocked | Blocked |

## Shared lists (AL1-SPEC-0010 §3, BL-050)

Free with an account (no plan, no Cloud Sync needed); the server decides every permission. Code: `HeyGendaKit/Cloud/SharedLists.swift`
(model, rules, links, errors, API), `Cloud/SharedListsRepository.swift` (offline copy and queue), `HeyGendaUI/SharedListsModel.swift`,
`SharedListViews.swift`, `NavigationViews.swift` (section). K = `SharedListsTests`, `SharedInviteLinkTests`; E2E =
`DevServerIntegrationTests.sharedListsBetweenTwoAccounts`.

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| SHARE-NAV-01 | Shared lists section under My lists (kept apart, person icon, open count, muted icon); signed out: free sign-in prompt | Android `SharedListsSection`, Windows | `TodoNavigation.sharedLists`, `TaskSource.shared` | K `signedOutThereIsNothingToRefreshOrQueue` | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-LIST-01 | Create (three modes explained, fixed), shared list screen: tasks, ticks, progress “n of m done” (zero said), add (owners, editors) | Android, backend `TestSharedLists` | `SharedCreateSheet`, `SharedListScreen` | K `listsAndDetailAreReadWithoutASpaceHeader`, `requestsCarryTheContractBodies`, `rulesFollowTheRoleTable`, E2E | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-TASK-01 | Task: instructions, edit with base version (conflict overwrites nothing), due date and repeat (server makes instances), assignee, delete, publish to later members, progress state | backend §3.1/§3.4 | `SharedTaskSheet` | K `aConflictingEditOverwritesNothingAndShowsTheCurrentTask`, E2E | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-COMM-01 | Comments (one thread, or per participant in individual lists), submission notes, ask for corrections, delete own (owner: any) | backend `TestSharedListCommentsAndRecurrence` | `SharedTaskSheet.comments` | K, E2E | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-PEOPLE-01 | Members and roles, editors' progress access, make owner, remove, leave (owner must transfer), delete for everyone; invitations with role, expiry, revoke | backend | `SharedPeopleSheet`, `SharedLeaveDialog` | K `leavingRemovesTheListFromThisDevice`, E2E | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-INV-01 | Invitation links `heygenda://`, `alondra1://`, `alondra1-dev://shared/join#<code>` (and the Web link) previewed, never joined by the link alone; join with a pasted code; accept/decline; “Invitation waiting” | Android `SharedInviteLinkTest` | `AppModel.openLink`, `SharedInvitePresenter`, `SharedJoinSheet` | K `invitationLinksAreReadOnlyFromKnownLinks`, `invitationTokensTravelOnlyInTheBody`, `anInvitationLinkShowsTheInvitation`, E2E | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-OFF-01 | Offline copy per account in the partition database: lists, people, tasks (cursor, tombstones), progress, invitations, opened threads; queued ticks, tasks, comments replayed in order; refused ones dropped with a notice; lost lists pruned; partial or foreign answers never empty it; sign-out deletes it | spec §3.5 | `SharedListsRepository` | K `theCopyOpensOfflineAndQueuedChangesReplayInOrder`, `refusedQueuedChangesAreDroppedWithANotice`, `listsTheAccountLostLeaveTheCopyButPartialAnswersNever`, `eachAccountHasItsOwnCopyAndSigningOutDeletesIt`, E2E | Done | Done |
| SHARE-NOTIF-01 | Email preferences (assigned, feedback, due today with this device's time zone, digest) and per-list mute | backend `TestSharedListNotifications` | `SharedEmailSettingsSheet`, list menu | K `requestsCarryTheContractBodies`, E2E | Done | Done (shared UI; iPhone shell wiring `PhoneRoot` Lists tab and invitation links; iOS build and XCUITests pass in heygenda-ios CI) |
| SHARE-ERR-01 | Plain-language errors (ENTITLEMENT_REQUIRED, LIMIT_REACHED, RATE_LIMITED, INVITE_*, FORBIDDEN, OWNERSHIP_TRANSFER_REQUIRED, offline …) | contract | `SharedListRules.message` | K `errorsAreSaidInPlainLanguage` | Done | Done |
| SHARE-GAP-01 | Rename, resend invitation, activity history, share an existing local list (a new list is offered instead), pending invitations without a link (no endpoint) | spec §3.2/§3.3 | — | — | Gap | Gap |

## Account, cloud and sync

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| CLOUD-AUTH-01/02 | Passwordless email code, unified sign-up/sign-in, refresh rotation, logout; refresh token in Keychain only | Android | `APIClient`, `KeychainSecrets`, `AccountSettings` | K `signInStoresTheRefreshTokenOnlyInTheSecretStore`, E2E | Done | Done |
| CLOUD-DISC-01…03 | Signed discovery (Ed25519), primary/mirror/cache, failover only on transport and 502/503/504 | infra `discovery/README.md` | `Discovery`, `EndpointResolver`, `APIClient.send` | K all 32 shared cases, `failsOverOnGatewayErrorsButNotOnClientErrors` | Done | Done |
| CLOUD-ENV-01 | DEV only: dev discovery and keys, no production endpoints | Android flavors | `BuildEnvironment`, `scripts/check-environment.sh` | CI | Done | Done |
| CLOUD-PLAN-01 | Plans and entitlements from the server; Settings → Plans & usage shows the approved catalog prices from `/v1/billing/plans` (monthly and annual, "Price not yet available" while pending); nothing can be bought in the app (D-006) | backend billing, AL1-SPEC-0023 §3 | `Cloud/Billing.swift` (`PlanCatalog`), `UsageSettings`, `PlansSection` | K `PlanCatalogTests` | Done | Done |
| CLOUD-ISO-01 | Account isolation: one database per partition; another account never sees it; sign-out keeps or removes it | spec §11 | `Partitions`, `AppModel.verify/signOut` | K `accountsNeverShareALocalDatabase` | Done | Done |
| CLOUD-MIG-01 | Guest data and an account (AL1-SPEC-0011 §9.3): MIG-01 new account keeps every object, file bytes and completion history; MIG-02 existing account, both datasets kept, guest default list merged; MIG-03 local only and Free plan upload nothing; MIG-04 explicit merge confirmed on a second device; MIG-05 an id collision keeps both versions; MIG-06 outage, server rejection, interrupted file upload, lost answer and restart resume without duplicates; MIG-07 repeat and restart create nothing twice; MIG-08 the plan ending mid-merge deletes nothing; MIG-09 another account never sees or syncs the first's data, also when the session and the partition registry are out of step; MIG-10 the merge goes to the personal space, never a family space; MIG-11 no analytics requests; MIG-12 wrong code or abandoned sign-in changes nothing; MIG-13 600 guest tasks plus offline edits merge once. MIG-14 n/a (no provider connections on Apple). Fixed on the way: guest completion history was never uploaded; a first merge silently replaced a never-synced local item whose id the cloud already had; a lost push answer followed by an edit made a conflict copy of the user's own item (and lost a list rename); an app stopped between saving the session and switching partitions opened one account's data under another session or signed out | Windows `GuestMigrationTests`, Android `SyncEngineTest` | `AppModel.reconcile/verify/enableSync`, `SyncEngine.keepNeverSyncedLocal/adoptOwnEarlierCreate`, `Workspace.setCompleted` | K `GuestMigrationTests` (13, `AccountsCloud` fake with membership checks), E2E `DevServerMigrationTests.guestDataJoinsTheAccountReachesASecondDeviceAndNeverAnotherAccount` (MIG-01/03/04/09/12, passed 2026-12-10) | Done | Done |
| CLOUD-SPACE-01 | Choose among several spaces | Android Gap | Personal space | — | Gap | Gap |
| CLOUD-SPACE-02 | Partial space lists (AL1-SPEC-0022 §13, T04): `partial: true` from `/v1/tenants` never creates a personal space; the space known on this device (partition or session) is kept; without one the account stays signed in without a space, says so plainly ("Some of your spaces can't be reached right now…") and retries with backoff, on start and on account refresh | Web `539d83d` | `APIClient.spaceList/personalSpace(known:)`, `AppModel.resolveSpace` | K `PartialSpaceListTests` (3), `PartialSpaceSignInTests` (2) | Done | Done |
| SYNC-* | Outbox in the same transaction, push then pull, patch with removed fields as null, pull never overwrites unsent edits, conflicts keep both, expired cursor re-bootstrap, lost access stops sync and keeps data, pictures and files before their object | ADR 0005, Android `SyncEngine` | `SyncEngine`, `Store` | K `SyncTests` (fake cloud), E2E (real backend) | Done | Done |
| SYNC-BG-01 | Background sync | Android WorkManager | iPhone `BGAppRefreshTask` (best effort); Mac while running | manual | Partial | Partial |

## Settings, privacy, accessibility

| ID | Feature | Reference | Apple implementation | Tests | Mac | iPhone |
| --- | --- | --- | --- | --- | --- | --- |
| SET-GEN-01/02 | Theme (dark default, light, system), first day of week, 24-hour time, default list | Android | `AppearanceSettings`, `GeneralSettings` | S | Done | Done |
| SET-PRIV-01/02/03 | Delete local data with typed DELETE; no OS cloud backup of data; no ads | Android | `PrivacySettings`, `Store` (`isExcludedFromBackup`) | manual | Done | Done |
| SET-STATS-01 | Optional usage statistics (AL1-SPEC-0011 §3–§6): off by default, Settings → Privacy & data → Share usage statistics; random installation id made on opting in, deleted with the queue on opting out; nothing before consent; registry names and values only (launches, sessions, tasks by view, lists, tags and color tags, Planned and Calendar month adoption, Plan for me gate and results, registration, sync on); bounded queue (1,000 events, one week), batches of 50, backoff with jitter and Retry-After, refused batch dropped; account's token when recorded signed in, no credentials for a guest's; never in fixture, demo, screenshot or UI-test runs | Android `Telemetry.kt`, Windows `UsageStatistics` | `HeyGendaKit/Core/Telemetry.swift`, `AppModel.track/setUsageStatistics` | K `TelemetryTests`, `UsageStatisticsTests` | Done | Done |
| SET-STATS-02 | Identity bridge (§3.2–3.3): `registration_done` recorded signed in right after the code is verified (new or existing account); events recorded before stay a guest's; an account's events left after signing out are dropped | Android, Web | `AppModel.verify`, `Telemetry.flush` | K `identityBridgeSendsGuestEventsWithoutAndRegistrationWithTheAccount` | Done | Done |
| SET-STATS-03 | Crash-free sessions (§4): a running marker per session, cleared on a clean exit (Mac: quit; iPhone: background); left behind it is sent as `app_crashed` fatal at the next start with its session and time; uncaught-exception handler refreshes it. Never a message or stack | Android, Windows | `Telemetry.start/cleanExit/resume/installCrashHandler`, `AppModel.startTelemetry` | K `aRunWithoutACleanExitIsSentAsAFatalCrashAtTheNextStart`, `aCrashMarkerWithoutConsentIsForgotten` | Done | Done |
| SET-ABOUT-01 | Version, environment, Copy diagnostics (no email, ids, contents), Send feedback; Privacy Policy and Terms of Service links (About and sign-in; Dev website `https://heygenda.dev/privacy/`, `/terms/`, AL1-SPEC-0023 §11.2) | Android, Web | `AboutSettings`, `LegalLinks`, `BuildEnvironment.privacyURL/termsURL`, `AppModel.diagnostics` | K `legalLinksPointAtTheDevWebsite` | Done | Done |
| REM-* | Reminder notifications, permission asked when a reminder is set, lock-screen privacy on by default, all-day at 09:00 | Android | `NotificationScheduler` | K `EventTests` | Done | Done |
| SET-ACC-01 | Accessible labels, Dynamic Type, keyboard on Mac | Android | labels throughout | UI-i `testAccessibilityLargeText` (accessibility audit) | Partial | Partial |
| SET-BG-01 | Background picture | Windows | built-in Misty mountains, on/off | S | Partial | Partial |
