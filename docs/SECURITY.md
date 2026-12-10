# Security review: Apple clients (macOS and iPhone)

Client audit for [AL1-SPEC-0020](https://github.com/alondrauno/heygenda-strategy/blob/main/13-specifications/in-progress/AL1-SPEC-0020-security-resilience-resource-protection.md)
CTRL-13 ("secure credential storage, local databases, TLS validation, session termination, redacted logs, temporary
files, permissions, dependencies and signed distribution; MASVS for mobile"). Reviewed 2026-12-10 on heygenda-macos
`candidates/mac-gate` (HeyGendaKit, the Mac shell) and heygenda-ios `candidates/apple-gate` (the iPhone shell, the same
HeyGendaKit). The same file is kept in both repositories. Server-side enforcement is the backend's; the clients never
rely on their own checks for authorization (plans, quotas and roles are answered by the server and shown as such).

## Result

No High or Critical finding. One Low finding fixed in this review, one Low finding open, signed distribution blocked
on a paid Apple Developer membership (owner decision, CTRL13-02).

| ID | Severity | Area | Finding | Status |
| --- | --- | --- | --- | --- |
| CTRL13-04 | Low | Temporary files | Opening an attachment copied it to a new temporary folder that was never removed | Fixed: copies go to `heygenda-open/` and are removed at the next launch (`OpenedCopies`, `OpenedCopiesTests`) |
| CTRL13-05 | Low | iOS app switcher (MASVS-PLATFORM) | The system snapshot in the app switcher shows the last screen (task titles) | Open: a to-do list is not secret by default; a "hide content in the app switcher" option is a product decision |
| CTRL13-02 | Medium (paid) | Distribution | Mac builds are ad-hoc signed and not notarised; iPhone builds are simulator-only (no signing team) | Blocked: needs the paid Apple Developer membership (owner) |

## Controls checked

| Control | MASVS | Evidence | Result |
| --- | --- | --- | --- |
| Credentials | STORAGE-1, AUTH | Refresh token and session in the Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (`Cloud/APIClient.swift` `KeychainSecrets`); access token only in memory; fixtures and UI tests use in-memory secrets | Pass |
| Local data | STORAGE-1/2 | One SQLite database per account partition (`Store/Partitions.swift`); iPhone files `completeUntilFirstUserAuthentication`, excluded from backup (`Store/Store.swift`, `Workspace.storeBlob`); Mac App Sandbox container | Pass |
| Account isolation | STORAGE, AUTH | A different account never opens another's partition; the partition is reconciled with the session at start; Cloud Sync merges only the account's own partition (MIG-09 fix); shared-list offline copies live in the account's database and are deleted at sign-out (`GuestMigrationTests`, `SharedListsTests`, devserver `DevServerMigrationTests`) | Pass |
| TLS | NETWORK-1/2 | `URLSession` defaults, no custom trust evaluation, no ATS exceptions; endpoints only from the Ed25519-signed discovery (32 shared cases) or a loopback / `*.heygenda.dev` / `*.alondra1.dev` address; failover never on 401/403/404/429 | Pass |
| Session termination | AUTH-2 | Sign-out calls `/v1/auth/logout`, deletes the tokens and the session, offers to remove the account's data; refresh-token reuse is answered by the server (whole sign-in revoked) | Pass |
| Logs | STORAGE-2 | No `print`, `NSLog` or `os_log` in the app or the kit; diagnostics carry counts and states only (no email, ids or content); usage statistics are opt-in, registry values only, no titles or ids (`TelemetryTests.everyEventUsesRegistryNamesAndValuesOnly`) | Pass |
| Temporary files | STORAGE | Attachment copies for other apps (CTRL13-04, fixed); fixtures and UI-test profiles live in temporary folders and never touch the user's data | Pass after fix |
| Web content | PLATFORM-2 | The notes editor (Mac) runs in a `WKWebView` with a non-persistent data store, the bundle served from a private scheme, every other navigation refused, links opened by the system after a scheme check; no `JavaScript` bridge beyond the documented host messages | Pass |
| Deep links | PLATFORM-1 | `heygenda://`, `alondra1://`, `alondra1-dev://`: object ids are only looked up locally; shared-list invitations are parsed strictly (scheme, host, path, token format) and only open a preview, never a join (`SharedListRules.inviteToken`, `SharedInviteLinkTests`) | Pass |
| Permissions | PLATFORM-1 | Notifications asked when a reminder is set; Contacts (Mac, desktop module) asked only when opened; photos through the system picker (no library permission); Mac sandbox entitlements: network client, user-selected files, Contacts | Pass |
| Pasteboard | PLATFORM | Only "Copy diagnostics" writes to it (no content) | Pass |
| Attachments | CODE-4 | Type sniffed from bytes, names sanitised, size and count limits from the server, apps and scripts never opened (share only), free plans cannot add files (T18) | Pass |
| Dependencies | CODE-3 | One third-party package (GRDB, pinned exact version); Dependabot; gitleaks on every push | Pass |
| Environment | RESILIENCE | DEV builds only; `scripts/check-environment.sh` fails a Mac bundle that contains a production endpoint | Pass |
| Signed distribution | RESILIENCE-1 | Ad-hoc Mac signing, no notarisation; no iPhone signing team | Blocked (CTRL13-02) |

## Notes

- Locally built Mac binaries contain the build machine's path to the SwiftPM resource bundle (SwiftPM's generated
  accessor); the app looks in `Contents/Resources` first. Distributed DEV builds come from CI, so they carry the
  runner's path only.
- Jailbreak and tampering detection (MASVS-RESILIENCE L2) is out of scope for a to-do app with server-side enforcement.
