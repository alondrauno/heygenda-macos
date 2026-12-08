#!/bin/sh
# Regenerates the macOS screenshots in docs/screenshots/macos/{light,dark}/ from the running app with synthetic
# fixtures (HEYGENDA_FIXTURES=1: fixed clock Monday 2026-11-23 10:00 Europe/Berlin, temporary data, in-memory secrets).
# The app captures its own window content (view tree + WKWebView snapshots) at the display's backing scale, so no
# screen-recording permission is needed. Window size 1440x640 pt (SHOT_SIZE): small enough to fit the visible frame of
# GitHub's macOS runners (1x display, menu bar and Dock), so the size never depends on how the window was clamped;
# CI compares the set with the reviewed baselines (docs/TESTING.md, UI quality gate).
# Usage: scripts/screenshots.sh            Requires a logged-in macOS session (a window is shown briefly per shot).
set -eu
cd "$(dirname "$0")/.."
swift build -c debug --product HeyGendaMac >/dev/null
BIN="$(swift build -c debug --show-bin-path)/HeyGendaMac"
OUT=docs/screenshots/macos
shot() { # theme name module select [settings] [features, e.g. todo; fixtures show every module by default]
  mkdir -p "$OUT/$1"
  env HEYGENDA_FIXTURES=1 HEYGENDA_THEME="$1" HEYGENDA_MODULE="$3" HEYGENDA_SELECT="${4:-}" HEYGENDA_SETTINGS="${5:-}" HEYGENDA_FEATURES="${6:-}" \
      HEYGENDA_SIZE="${SHOT_SIZE:-1440x640}" HEYGENDA_SCREENSHOT="$PWD/$OUT/$1/$2.png" "$BIN" >/dev/null 2>&1
  [ -s "$OUT/$1/$2.png" ] || { echo "missing $OUT/$1/$2.png" >&2; exit 1; }
  echo "$OUT/$1/$2.png"
}
for theme in light dark; do
  shot $theme my-day todo "My Day"
  # Todo-first desktop: a new installation uses To-do only; Settings > Features turns Mail and Notes on.
  shot $theme todo-only-my-day todo "My Day" "" todo
  shot $theme settings-features todo "" features todo
  shot $theme planned todo "Planned"
  shot $theme list-launch todo "Close the books"
  shot $theme task-detail-attachment-tags todo "Send the workshop agenda"
  shot $theme notes-editor-table-picture notes "Weekend in Lyon"
  shot $theme notes-list notes ""
  shot $theme calendar-month calendar ""
  shot $theme contacts contacts ""
  shot $theme search todo "search:pass"
  shot $theme mail-unavailable mail ""
  shot $theme settings-account-sign-in todo "" account
  shot $theme settings-tags todo "" tags
  # About: the bird and the two-tone wordmark (AL1-SPEC-0026 BRAND-06).
  shot $theme settings-about todo "" about
done
scripts/screenshot-index.sh
