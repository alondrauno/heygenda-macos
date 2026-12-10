# Screenshots (macOS)

Real captures of the running app, not mockups: `scripts/screenshots.sh` starts the app once per screen with
`HEYGENDA_FIXTURES=1` and the app writes its own window content (SwiftUI/AppKit view tree plus WKWebView snapshots of
the notes editor) as a lossless PNG at the display's backing scale. No screen-recording permission is involved.

- **Data:** synthetic fixtures only (`HeyGendaUI/Fixtures.swift`): invented tasks, notes, events and contacts with
  `example.com` addresses; no real data, no credentials, no debug overlays or error banners.
- **Clock and locale:** Monday 2026-11-23 10:00 in Europe/Berlin, Monday-first weeks, 24-hour time, system locale of
  the machine that generated them (English).
- **Resolution:** window content 1440 × 862 pt on a Retina display → 2880 × 1724 px. The native window buttons are not
  part of the window content and so are not in the images.
- **Files:** `docs/screenshots/macos/{light,dark}/<screen>.png`; index with screen, theme, resolution, device, build
  commit and intended use: [screenshots/macos/INDEX.md](screenshots/macos/INDEX.md).

Regenerate:

```sh
scripts/screenshots.sh     # needs a logged-in macOS session; each shot shows a window for a few seconds
```

Screens: My Day, Planned, a list, task detail with attachment and tags, notes list, notes editor with table and
picture, calendar month, contacts, search, Mail (not available state), Settings → Account & Cloud (sign-in),
Settings → Tags, Settings → About (bird and two-tone wordmark, AL1-SPEC-0026). Plan for me needs a signed-in DEV
account and is not captured. The first-run welcome is a sheet (a separate window, not part of the window capture); the
XCUITest `FirstLaunchUITests` covers it. Mac App Store screenshots are not prepared: the CI captures are 1440 × 640 px
(the window size that fits GitHub's macOS runners), not an App Store size (16:10, e.g. 2880 × 1800), and there is no
App Store release (D-024).

The landing repository (heygenda-www) is not modified; pick images from the index for landing use.

## App Store screenshots (prepared, not submitted)

`scripts/store-screenshots.sh` builds the app in release, runs it with fixtures and `HEYGENDA_STORE=1` (the only change:
the Dev badge is hidden; every other run shows it) in a 1280 x 800 pt window and checks each image is 2560 x 1600 px,
an App Store Connect Mac size. Six screens in both themes: My Day, a task's details, Planned, a list (To-do only, the
default modules) and the Notes editor and Calendar (desktop extras, D-001). Output and index: `docs/store/macos/`
([INDEX.md](store/macos/INDEX.md)). It needs a Retina Mac whose screen fits the window; CI runners do not
(1x display). Nothing is uploaded: a listing needs a production build and the owner's submission (AL1-SPEC-0026
BRAND-16, BRAND-23).
