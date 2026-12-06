#!/bin/sh
# DEV-only guard (like Android OPS-ENV-01): the app bundle must not contain production endpoints or keys.
# Usage: scripts/check-environment.sh "build/Hey Genda Dev.app"
set -eu
APP="$1"
if grep -rIl -E 'config2?\.heygenda\.com|(^|[^.a-z0-9-])api\.heygenda\.com|-api\.heygenda\.com' "$APP" >/dev/null 2>&1 || \
   strings -a "$APP/Contents/MacOS/HeyGendaMac" | grep -E 'config2?\.heygenda\.com|https://([a-z0-9-]+-)?api\.heygenda\.com' >/dev/null; then
  echo "Production endpoint found in a DEV build" >&2; exit 1
fi
strings -a "$APP/Contents/MacOS/HeyGendaMac" | grep -q 'config.heygenda.dev' || { echo "Dev discovery source missing" >&2; exit 1; }
echo "Environment check passed: dev only"
