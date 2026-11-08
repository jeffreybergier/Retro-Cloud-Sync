# Retro-Cloud-Sync

rCloud provides independent iCloud cache downloads and local compatibility
proxies for older Macs and rootful jailbroken iPhones. Its panes are
**Status · Connections · Sync · Log**.

## Choose what rCloud should do

| Platform | Contacts/Calendars modes in Sync | Native applications |
| --- | --- | --- |
| Mac OS X 10.4–10.6 | Disabled, Cache only, One-way, Two-way | Legacy Sync Services publication |
| Mac OS X 10.7+ | Disabled, Cache only | Separately configured native DAV accounts through Connections |
| iOS | Disabled, Cache only | Separately configured native DAV accounts through Connections |

Contacts and Calendars are configured independently. The 10.7 cutoff is a
product policy, not a claim that Sync Services was absent in Lion. There is no
production AddressBook/EventKit backend or fallback when a DAV connection fails.
Historical adapters remain available to explicit test/recovery builds only.

- **Disabled:** no downloader work for that service.
- **Cache only:** download into SQLite without reading or changing native
  Contacts/Calendar stores, requesting native permissions, publishing records,
  collecting local edits, or executing queued uploads. Existing journals and
  publication checkpoints remain untouched.
- **One-way, on 10.4–10.6:** publish the downloaded mirror through Sync Services;
  do not upload local edits.
- **Two-way, on 10.4–10.6:** additionally process supported local changes through
  the existing conditional-write journal and conflict handling. This is opt-in.

Mail, CardDAV, CalDAV, and the cache downloader can be enabled independently.
Proxy-only, cache-only, both, and neither are supported. **Cache only does not
make a native DAV account read-only:** its edits and deletions can change iCloud.

The DAV listener and synthetic protocol tests are implemented, but **real iCloud
account interoperability, native Contacts/Calendar account setup, and this
redesign on an iPhone have not been validated**. Use disposable data for the
first integration checks. See `docs/dav-proxy.md` for boundaries and a checklist.

## Set up cache downloads

1. In **Sync**, save the Apple ID and app-specific password. Passwords stay in
   Keychain; a blank password field preserves the saved password for that account.
2. Choose each service's mode. New configurations start with both Disabled.
3. Set the shared polling interval and calendar history window.
4. In **Status**, enable rCloud and, if downloading is wanted, enable Sync.

On iOS and Mac OS X 10.7+, an old `OneWay`/`TwoWay` configuration is rejected;
choose Disabled or Cache only manually. There is no account migration wizard,
automatic native-account conversion, or automatic deletion of old local records.

Complete inventories and DAV sync tokens commit atomically. Failed or partial
downloads preserve the previous committed inventory. Malformed resources retain
original bytes and last usable projections. Accounts keep separate identities,
mirrors, journals, and generations.

The history control (`Contacts.CalendarHistoryYears`: 0/1/2, default 2) limits
new calendar downloads. It does not constrain native DAV accounts or establish
remote deletion. Cache-only refreshes conservatively retain bodies downloaded
under older/wider scopes, so cache storage can grow. The cache is a synchronized
mirror, **not an archival backup**; remote deletions can change it.

Status distinguishes **Last cache refresh** (`LastCacheSuccess`) from legacy
publication success (`LastSuccess`). A cached refresh does not mean the native
apps were updated. Failed downloads do not advance either success timestamp.

## Set up native DAV connections

In **Connections**, select Contacts/Calendars (DAV) on Mac, or Contacts (CardDAV)
and Calendars (CalDAV) on iOS. Save the upstream account in Sync even if both
sync modes are Disabled. Then enable/save the desired listener, copy its local
password, and follow Setup Instructions in the pane.

| Native account field | CardDAV | CalDAV |
| --- | --- | --- |
| Server | `127.0.0.1` | `127.0.0.1` |
| Port, by default | `8843` | `8844` |
| Initial account URL | `http://127.0.0.1:8843/` | `http://127.0.0.1:8844/` |
| SSL on the local connection | Off | Off |
| Username | `rcloud` | `rcloud` |
| Password | Copied local DAV password | Copied local DAV password |

Use a manual native account with those server/advanced settings; exact controls
vary by OS. The upstream app-specific password is **not** the native account's
local proxy password. Replace the clipboard contents after pasting the local
secret. Account installation/profile generation is not automated.

Listeners bind IPv4 loopback only. Upstream requests use verified HTTPS, a TLS
1.2 minimum, and an iCloud host allowlist. Discovery and DAV URL rewriting keep
clients on loopback while preserving upstream shard paths. Resource bodies,
ETags, conditions, sync tokens, and scheduling metadata are not reconstructed
from SQLite. The proxy neither reads the cache nor replays failed writes.

**Test Connection** performs an authenticated, read-only discovery request.
Status shows listener health and observable HTTP activity—not proof that a
native application has completed synchronization. Authentication, redirects,
write conflicts, invitation handling, and old-client behavior still need the
real-account validation described in `docs/dav-proxy.md`.

## Mail

**Connections → Mail** retains the independent IMAP/SMTP TLS bridge. Enable Mail
proxy in Status. A Mail-only setup needs no account/password saved in Sync.

Configure Mail itself with `127.0.0.1`, incoming port `1143`, outgoing port
`1587`, SSL off for both local connections, and Password authentication. Enter
Mail's iCloud credentials/app-specific password in Mail itself. Upstream defaults
are IMAP TLS to `imap.mail.me.com:993` and SMTP STARTTLS to
`smtp.mail.me.com:587`, with certificate/hostname verification. Ports and upstream
hosts remain configurable. Local Mail/DAV ports must not collide.

Mail/native DAV account setup is manual; installation never rewrites existing
system accounts or removes another proxy.

## Installation, data, and lifecycle

### Mac

Start/stop rCloud from its desktop app so launchd and Keychain use the graphical
login session. Enabling rCloud installs the embedded daemon and loads
`~/Library/LaunchAgents/com.altivecintelligence.rcloudd.plist`.

Configuration, `Status.plist`, `Contacts.sqlite`, `Calendar.sqlite`, and the
installed daemon are under `~/Library/Application Support/rCloud`. The daemon
log is `~/Library/Logs/RetroCloudSync/RetroCloudSyncDaemon.log`. Passwords are in
the login Keychain, never configuration/status/log files. The local DAV secret
uses a separate Keychain service from the upstream password.

Stopping cancels transfers, rolls back incomplete downloads, safely stops legacy
publication, and closes proxy listeners/workers. Native DAV accounts are then
offline; they do not fall back to reading rCloud's SQLite cache.

### Rootful jailbroken iOS

`make ios-package` builds `build/iOS/release/rCloud/rCloud-rootful.deb` with the
8.4 SDK: armv7 targets iOS 5.0; arm64 targets iOS 7.0. Install using
`dpkg -i rCloud-rootful.deb`. Package hooks register the application with
`uicache`; launchd runs `/Applications/rCloud.app/rCloud --daemon` as **mobile**.
Production rCloud no longer requests Contacts/Calendar access.

The GUI/daemon share `/var/mobile/Library/Application Support/rCloud/Config.plist`,
with mirrors and status alongside it. Logs are under
`/var/mobile/Library/Logs/RetroCloudSync`. The example configuration has no account,
both sync modes Disabled, and both DAV listeners disabled. Mail is independent.

Sync options save automatically; account, Mail, and DAV edits have explicit Save
actions. Saving restarts the service after cooperative shutdown. **Enable rCloud**
in Status pauses/resumes configured services persistently; the launchd process
can remain present while paused to observe settings. Status and Log refresh
while visible. Log viewers display at most the last 1 MiB, not disk rotation.

Command-line setup retains `rCloud --set-password USERNAME` as mobile, reading
the password from stdin, and the read-only `--inspect-recovery` / private
`--export-recovery` commands. Native access/restoration CLI actions are confined
to explicit historical native-test builds. Removal preserves account data and
Keychain credentials. No device execution of this redesign is claimed.

## Build and validation

Build through Altivec Intelligence, with SDK volumes installed:

```sh
git submodule update --init --recursive
docker compose run --rm altivec-sdk install
docker compose run --rm altivec 'make macOS-release'
docker compose run --rm altivec 'make ios-package'
docker compose run --rm altivec 'make test-business-linux'
```

PPC/i386 use the 10.5 SDK targeting 10.4; x86_64/arm64 use the 11.3 SDK targeting
10.9/11.0. Production Mac apps are quad-fat. Do not execute Mach-O tools in Linux.
Dependencies are patched only in build copies, never in their submodules.

Modern Mac slices use `rcodesign` by default; PPC/i386 are unsigned. For unsigned
VM validation, use `MAC_SIGN=0`, optionally `ARCHS=x86_64`. Signed modern releases
require a persistent certificate/private-key PEM through `ALTIVEC_SIGNING_PEM`.
The standard location is host `~/.altivec/signing/development.pem` (mode 0600),
mounted as `/root/signing/development.pem`. Export the existing identity with
`swift bin/altivec-export-signing.swift --local` in the AltivecIntelligence checkout.
The helper refuses overwrites. Never commit identity material. Debug may use
ad-hoc signing; self-signed identity is not Developer ID/notarization.

Use the same identity locally and in GitHub's `RCLOUD_SIGNING_PEM` secret.
Changing identity can require renewed Keychain approval. Native verification of
successive signed installations is separate from cross-signing/package validation.

See `source/tests/README.md` for portable tests, native cache-worker tests,
synthetic DAV/TLS fixtures, UI tests, and historical native-adapter harnesses.
Live-account and device testing are separate from offline checks. The current
results and Mavericks Accessibility block are recorded in `docs/dav-validation.md`.
Do not run native/UI suites concurrently on one Mac.

Build outputs use `build/<platform>/<configuration>/<product>/`;
`BUILD_ROOT=custom` is repository-relative and `BUILD_VARIANT=name` isolates a
variant. Use `make macOS-clean PRODUCT=<name>`, `make macOS-clean`, or
`make clean-all` for the appropriate scope. `make help` lists targets.

GitHub Actions runs Linux business tests on branch pushes. Version tags build
Mac/iOS release packages after validating tag, bundle, and package versions;
SDK archive secrets are `ALTIVEC_SDK_MACOS_105_URL`, `ALTIVEC_SDK_MACOS_113_URL`,
and `ALTIVEC_SDK_IPHONEOS_84_URL`. Release staging uses `build/release`.
