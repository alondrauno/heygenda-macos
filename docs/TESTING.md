# Testing

## Unit tests (HeyGendaKit)

```sh
cd HeyGendaKit && swift test
```

Swift Testing (works with the Command Line Tools; XCTest is not needed). Suites: contract (golden todo-v1 fixture,
device-local fields, attachment merge cases, 32 discovery cases), tags (shared link-id vectors), recurrence and
completion, smart views, calendar (all-day across zones, DST), notes (titles, document text, merge, meeting notes,
picture checks), Cloud Sync client rules against an in-memory fake cloud (enable and merge, coalesced patch with
removed fields as null, create+delete sends nothing, conflict keeps both, pull never overwrites unsent edits, remote
changes and deletes, expired cursor, lost access, completion history, duplicate tags), account isolation, API client
(failover rules, token storage and refresh).

Last local run (2026-11-29, macOS 15.6, Swift 6.1.2): **35 passed, 0 failed**, 1 skipped (the integration suite below,
skipped when its environment is not set).

## End-to-end against the real backend

`DevServerIntegrationTests` signs in two devices of one disposable account (`…@example.invalid`) on the backend's own
devserver and checks convergence, conflicts, completion history, deletes and logout.

```sh
# in heygenda-backend (read-only use; build output outside the repository)
go build -o /tmp/devserver ./cmd/devserver
/tmp/devserver -addr 127.0.0.1:18080 -dir /tmp/a1dev -grant-paid -db-port 55433
# in HeyGendaKit
HEYGENDA_DEVSERVER_URL=http://127.0.0.1:18080 HEYGENDA_DEVSERVER_DIR=/tmp/a1dev swift test --filter DevServer
```

The devserver currently needs its planning ceilings set in code (see DELIVERY-NOTES, backend requests). Last run
2026-11-28: **passed** in 70.5 s (it waits 61 s between the two sign-ins because of the per-address rate limit).

## App checks

```sh
scripts/build-app.sh release          # build, sandbox entitlements, ad-hoc sign, verify, zip
scripts/check-environment.sh "build/Hey Genda Dev.app"   # DEV only: no production endpoints
scripts/screenshots.sh                # runs the app on fixtures for every screen and theme
```

The screenshot run doubles as a smoke test of every Mac screen on fixtures (each capture fails the script when the
image is missing). Manual checks done on the Mac build: module tabs and shortcuts, task create/complete/undo, detail
editing (steps, dates, repeat, reminders, list, tags, files), drag a task to a list, notes editor typing and saving,
calendar month/agenda, Settings pages.

## UI quality gate (AL1-SPEC-0014)

HeyGendaKit pins design system 1.0.0 in `design/` (tokens copied from heygenda-strategy `design-system/tokens`,
version in `design/DESIGN_SYSTEM_VERSION`). `design/token-map.json` says which token each `Palette` field is, in the
desktop and the phone palettes, or names an exception with its reason (calendar event, task and progress markers,
as on Windows and Android). The tag palette is the one Windows, Web and Android use.

```sh
python3 -I tools/design_lint.py                              # palettes, tags, contrast, no literals or gradients
python3 -m unittest discover -s tools -p "test_*.py"        # negative fixtures (needs Pillow for the visual test)
python3 tools/visual_compare.py BASELINE CANDIDATE DIFF      # screenshots against the reviewed baselines
```

CI runs the lint and its self-tests (`ui-gate`) and compares the screenshots generated on the runner with the
committed set in `docs/screenshots/macos` (`ui-visual`): a missing image, a size change or more than 0.002 % of changed
pixels fails, and the job uploads the new set (`macos-screenshots-ci`) and the diffs (`macos-visual-diff`).

Visual baselines: the committed screenshots are the reviewed baselines. To change them, download
`macos-screenshots-ci` from the `ui-visual` run of the change, look at every changed image at real size in both
themes, commit the set with the change and say in the commit message which images changed and why. Never commit a
set that was not looked at. heygenda-ios mirrors HeyGendaKit, `design/` and `tools/` and runs the same gate on its
iPhone set.

## CI

`.github/workflows/ci.yml` on `macos-15`: kit tests, release app build with environment check (artifact
`macos-dev-build`), UI gate (design lint and self-tests), screenshots on the runner compared with the baselines (artifacts), Markdown links, gitleaks. The iPhone repository
additionally runs the kit tests on the iOS Simulator, XCUITests and the iPhone screenshot set.

## Not covered yet

Cross-client sync with the Android and Windows apps and with the DEV deployment (see DELIVERY-NOTES blockers),
XCUITest for the Mac (no Xcode locally; the Mac app is built with SwiftPM), ten mail accounts and mail rules (mail is
not available on Apple yet).
