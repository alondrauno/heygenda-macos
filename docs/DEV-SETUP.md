# Development setup (Mac app)

Requirements: macOS 14 or later with the Xcode Command Line Tools (Swift 6.0+). Xcode is optional for the Mac app.

```sh
git clone git@github.com:alondrauno/heygenda-macos.git && cd heygenda-macos
swift build                          # debug build of the app and HeyGendaKit (fetches GRDB 7.5.0)
swift run HeyGendaMac                # run without bundling (resources load from the build folder)
scripts/build-app.sh                 # build/Hey Genda Dev.app (release, sandboxed, ad-hoc signed) and a zip
open "build/Hey Genda Dev.app"
```

Fixtures instead of your data: `HEYGENDA_FIXTURES=1 swift run HeyGendaMac` (synthetic data in a temporary folder,
fixed clock, in-memory secrets). Other launch variables: `HEYGENDA_THEME=light|dark`, `HEYGENDA_MODULE=todo|notes|…`,
`HEYGENDA_SELECT=<task or note title>`.

## Cloud (DEV only)

The app is fully usable without an account. Sign-in uses the signed DEV discovery (`config.heygenda.dev`, key
`dev-2026-1`) and is offered under Settings → Account & Cloud. To use a local backend instead:

```sh
HEYGENDA_API_BASE_URL=http://127.0.0.1:18080 swift run HeyGendaMac
```

Only loopback addresses and `*.heygenda.dev` API hosts (and the former `*.alondra1.dev`) are accepted. Codes from the devserver are in `<dir>/codes.json`.
Never put credentials in `.env` or the repository; tokens are stored in the login Keychain
(service `com.alondra1.mac.dev`). Local data: `~/Library/Containers/com.alondra1.mac.dev/Data/Library/Application
Support/Alondra1 Dev` (sandboxed build) or `~/Library/Application Support/Alondra1 Dev` (`swift run`).

## Shared package

`HeyGendaKit/` is the canonical copy. After changing it, mirror it into a sibling heygenda-ios clone and commit
there too:

```sh
scripts/sync-kit.sh ../heygenda-ios && scripts/kit-hash.sh
```

The notes editor bundle in `HeyGendaKit/Sources/HeyGendaUI/Resources/notes-editor` comes from heygenda-backend
`contract/notes-editor` (same bytes as Android's copy; see its `manifest.json`). Contract fixtures in
`HeyGendaKit/Tests/HeyGendaKitTests/Fixtures` are copies of heygenda-backend `contract/fixtures/todo-v1` and
heygenda-infra `discovery/tests/fixtures`.
