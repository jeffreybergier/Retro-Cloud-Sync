# Test suites

Run commands from the repository root. `make test` selects the Linux business
suite; bare `make` still builds the release application. Existing `test-host`
and `test-mac-*` commands remain supported.

| Suite | Command | Membership |
| --- | --- | --- |
| Linux business logic | `make test-business-linux` | Native C parsing, stores, DAV mirrors/tokens, journals, conflict recovery, resource patching, local HTTP/TLS, photos, status, connection diagnostics, field/receipt policies and calendar projection |
| macOS business integration | `make test-business-mac TEST_HOST=x4-vm` | Logging/status, shutdown, contacts/calendars Sync Services, conflict sessions, full two-way sync (contacts and calendars), plus the dedicated photo/partial-field scenarios |
| Historical macOS native adapters (not production) | `make test-mac-native-stores TEST_HOST=x9-local` | AddressBook/EventKit import, edit, journal acknowledgement and owned-record cleanup; synthetic offline fixtures |
| Historical iOS native adapters (not production) | `make test-ios-native-stores TEST_HOST=koolphone5` | Mobile launchd, iOS AddressBook/EventKit, synthetic import/edit/delete, exact receipts, restart/recovery, EXDATE and invitation preservation |
| macOS UI | `make test-ui-mac TEST_HOST=x4-vm` | Preferences, Accessibility, validation feedback, Start/Stop and installed service interaction |

Linux tests run synthetic fixtures without credentials or external servers. The
HTTP suite starts an ephemeral loopback TLS server. Use `BUILD_ROOT=/tmp/rc-tests`
for an independent build. Artifacts normally live in `build/tests/host`.

For an interactive iOS Calendar.app move check, unload the installed rCloud
daemon and run:

```sh
NATIVE_TEST_MODE=calendar-move-manual make test-ios-native-stores TEST_HOST=koolphone5
```

At `READY`, move **rCloud manual
move test** on October 22, 2026, 12:00 UTC from **rCloud Move Source** to
**rCloud Move Target** using Calendar's Edit screen. The probe waits ten minutes,
reports whether the native identifier changed, checks that exactly one move
is queued, simulates verified server completion, and checks repeated syncs
leave one destination event and no source event. It uses no live DAV requests;
its calendars are removed on completion or failure. The runner restores the
installed executable. Results apply to the tested iOS version only.

The Mac suites cross-compile PPC/i386 binaries on Linux and execute on the target
Mac. Use a disposable test account, stop the production daemon, and keep the
desktop logged in with Accessibility enabled. Business integration can invoke
system dialogs even though it does not test the application UI. The aggregate
runs native suites sequentially, including when invoked with `make -j`; do not
run another UI/native suite concurrently on the same Mac. Remote artifacts stay
under `~/Desktop`, with collected logs under `build/tests/macOS`.

The full two-way test can pause for native Conflict Resolver review. Resolve only
the contact bearing the current run's `RetroCloudTwoWay-` marker (saved in the
remote `fixture-marker.txt`). If unrelated conflicts are present, filter the
review to the test's Contacts conflict, save that choice, then quit the resolver
without choosing values for unrelated records. The test verifies convergence on
the system's chosen value. Interrupted runs may leave registered test clients;
retain their artifact directory and run `bash run-on-mac.command --cleanup`
there in the logged-in desktop session before retrying. This keeps the test's
Sync Alert helper active during cleanup, which uses that run's marker. Save the
original logs first, since the wrapper writes a new `two-way.log`.

`make test-mac-network` is an opt-in internet/TLS diagnostic. Credentialed iCloud
probes and `compare-host-libicalvcal` are also separate from the three suites.
Offline fixtures do not establish live iCloud compatibility.

## Cache-only worker and DAV proxy

Production publication is limited to Sync Services on Mac OS X 10.4–10.6.
iOS and 10.7+ select no native backend. Historical AddressBook/EventKit suites
below remain useful for explicit recovery/adapter work, but do not validate the
production architecture and their sources/frameworks are excluded from ordinary
app builds.

`make test-host-dav-proxy` is included in `make test-business-linux`. It exercises
HTTP framing, authentication, safe route/XML/If-header rewriting, relative and
sharded discovery, conditional writes, scheduling metadata, compression, error
responses, opaque payload preservation, TLS issuer/hostname rejection, listener
restart/idle shutdown, and no proxy-level write replay. The Python fixture uses
an isolated ephemeral CA/server and synthetic credentials; no cloud account or
system trust-store changes are involved. Its test certificate spans 2020–2035
so a slightly stale VM clock does not defeat an otherwise isolated TLS test.

Build native tools in Altivec, then run the host-side SSH runners sequentially
on each Mac (substitute `BUILD_ROOT` paths if overridden):

```sh
docker compose run --rm altivec 'make build-mac-cache-tests build-mac-dav-tests MAC_SIGN=0'
python3 source/tests/macOS/run-cache-worker.py build/tests/macOS/cache-worker/ppc x4-vm
python3 source/tests/portable/run-dav-proxy-tests.py build/tests/macOS/dav-proxy/ppc --host x4-vm
python3 source/tests/macOS/run-cache-worker.py build/tests/macOS/cache-worker/x86_64 x9-vm
python3 source/tests/portable/run-dav-proxy-tests.py build/tests/macOS/dav-proxy/x86_64 --host x9-vm
```

The worker harness includes the real daemon worker with synthetic credentials
and download hooks. It checks successful commits followed by failed-inventory
rollback, preserved LastCacheSuccess, unchanged publication generations, empty
write bases/journals, and zero native-backend selection, upload or history-prune
calls. The DAV runner uses SSH tunnels to the local TLS fixture. Artifacts remain
in unique `~/Desktop/RetroCloudCacheTests-*` / `RetroCloudDAVTests-*` directories;
these runners never touch native Contacts/Calendar data.

Mac UI coverage now includes the Connections/DAV controls, disabled proxy
defaults, ungrouped decimal ports, platform-appropriate modes and cache settings.
**Build the app as well as the GUI harness** before manually invoking its runner:
`make macOS-release build-mac-app-tests MAC_SIGN=0`. Building only
`build-mac-app-tests` does not refresh the staged application. The modern daemon
status label contains separate proxy lines, not just Running/Stopped. The GUI
harness includes PPC/i386/x86_64 slices. On modern Mac slices it checks
`AXIsProcessTrusted` before modifying fixtures and exits 77 if approval is
missing; the old global `AXAPIEnabled` switch is insufficient. If permission
is revoked during a run, the recorded `kAXErrorAPIDisabled` is an environment
block, not successful UI coverage. Grant normal Accessibility permission to
the exact retained runner and rerun that directory's command. Do not edit TCC
or suppress the permission check.

`make build-ios-ui-tests` cross-builds the separate UIKit test app;
`make build-ios-native-tests` explicitly builds the historical native harness.
Neither implies device execution. Real iCloud/native-account and iPhone coverage
must be recorded separately; see `docs/dav-proxy.md` for the integration checklist.

## Recurrence end removal diagnostics

These checks are included in `test-business-mac`. Run them individually on a
disposable test Mac:

```sh
CALENDAR_TEST_MODE=recurrence make test-mac-calendars-syncservices TEST_HOST=x4-vm
TWO_WAY_TEST_MODE=calendar-recurrence make test-mac-two-way TEST_HOST=x4-vm
TWO_WAY_TEST_MODE=calendar-recurrence-refresh make test-mac-two-way TEST_HOST=x4-vm
```

The one-way check changes a finite yearly rule to an unbounded rule. The two-way
check seeds a historical 2099 recurrence end in its fixture graph, bypassing the
current import guard only for that synthetic initial publication. It then
publishes the unbounded rule through the production backend and checks both
Sync Services and iCal, migration from the old fixed recurrence identity,
removal of the old child, stable rule identity on replay, unchanged event
identity, no queued uploads, and iCal quit/reopen persistence. Both runners remove owned fixtures and check that
pre-existing records remain unchanged. The refresh variant starts with an
already-unbounded legacy rule and verifies that the global Sync Services child
identity changes, not just the client identifier. They make no live cloud
requests.

## Sync Services date checks

The normal contacts suite checks birthday and anniversary values in Sync
Services under five process timezones. The normal calendar suite checks yearly
recurrence ends in 1900 and 2100 after repeated publication and an iCal restart.
These checks use synthetic fixtures and do not change the system timezone.

Two investigative checks are opt-in, excluded from the normal suites:

```sh
CONTACTS_TEST_MODE=export make test-mac-contacts-syncservices TEST_HOST=x4-vm
CALENDAR_TEST_MODE=restoration make test-mac-calendars-syncservices TEST_HOST=x4-vm
```

On x4-vm (Mac OS X 10.4.11, PowerPC), the Apple Address Book vCard exporter
advances the synthetic birthday and anniversary by one day in Pacific/Kiritimati
(UTC+14). The stored Sync Services dates remain correct in all five zones.
The export probe exits nonzero when dates differ; this finding does not establish
incorrect DAV uploads. System-timezone changes and the Address Book UI remain
untested.

The restoration probe edits only its synthetic recurrence end, then republishes
the unchanged committed mirror. On x4-vm the local edit remains, so this probe
exits nonzero. It investigates a capability the legacy backend does not provide;
it is not a regression assertion for an implemented recovery tool. Ordinary
publication must not be assumed to overwrite local edits. The modern native
store recovery tool is separate.

Use `CONTACTS_TEST_MODE=dates` or `CALENDAR_TEST_MODE=dates` for just the passing
date checks. Investigative failures remain visible in exit statuses and logs;
the runners still clean owned fixtures and check pre-existing records. Run all
native checks sequentially with the production daemon stopped. Use `MAC_SIGN=0`
only when an unsigned local test build is intended.

## Boundaries

Keep business decisions in production C under `source/shared` and test those same
functions on Linux. Objective-C adapters own Foundation objects, native date
representations, property-list/keyed serialization and Sync Services sessions.
Retain Mac adapter/integration tests when extracting a portable rule. Keychain,
LaunchAgents, Apple framework behavior and Tiger floating-date semantics need
the actual Mac environment.

Tests under `portable` are compiled with the native compiler, never the Apple
cross-compiler. Mac test binaries must not be executed on Linux. The vendored
libical/libvc libraries are built natively from initialized submodules; upstream
library test suites are not included in the application suite.

## Portable coverage and retained adapters

The Linux suite runs 12 programs. The original eight cover parser/store/mirror,
DAV token, write safety and local TLS regressions. Four additional programs run
the extracted production code directly:

| Program | Production code / behavior |
| --- | --- |
| `ConnectionTests` | `RCConnection`: injected DNS, refused connection and timeout diagnostics; also compiled into the Mac logging harness |
| `PolicyTests` | `RCPhotoCodec` binary/base64/media rules; `RCStatusPolicy` account-scoped pending counts and success/error/stopping decisions |
| `CalendarProjectionTests` | `RCCalendarProjection`: finite RDATE/EXRULE sets, leap/boundary dates, authoritative custom DST projections and unsupported-rule rejection |
| `SyncPolicyTests` | `RCSyncPolicy`: supported fields/defaults, ordered vs unordered comparisons, receipt scopes/tombstones and independent-group retry planning |

The Mac daemon calls these same C functions. Record access callbacks borrow
Foundation objects; the Linux policy fixtures supply plain C records. Native
value equality, sound URL normalization, keyed archives, forward/reverse mapper
object construction and Sync Services remain covered by the Mac mapper and
integration tests. `make test-mac-mappers TEST_HOST=x4-vm` runs just those mapper
checks over SSH, without a Sync Services session or desktop automation. The
two-way integration runners also retain these assertions.
The mapper suite additionally injects a synthetic `RCNativeStore` into the shared
native exchange coordinator. It checks backend selection and graph-key
compatibility, denied/unavailable stores, retained factory ownership, exception
rollback, and partial publication without accessing system contacts or calendars.

Calendar projection receives a native-timezone-offset callback. Linux tests
simulate matching/missing platform rules and compare all 40 occurrences in the
custom DST fixture. Mac tests verify actual Foundation offsets, floating-date
markers, archive round trips, and native calendar publication. No Foundation
replacement or Sync Services emulator is required on Linux.

## Standalone Linux prerequisites

Initialize dependencies with `git submodule update --init --recursive`. On
Debian/Ubuntu the native suite needs `build-essential cmake flex bison perl python3
openssl libsqlite3-dev libxml2-dev libcurl4-openssl-dev` (and Git, tar and patch).
It uses system SQLite/curl headers and libraries and does not need Apple SDKs,
the cross-compilers, or AltivecCore. The Mac suites still require the project's
Altivec cross-toolchain and SDK setup.

## Mavericks native stores

Build `make build-mac-native-tests` in Altivec Intelligence. The harness uses the
modern SDK and the production AddressBook/EventKit adapters. Run
`make test-mac-native-stores TEST_HOST=x9-local` with SSH access to the logged-in
Mac. Alternatively run `TEST_HOST=x9-local python3
source/tests/macOS/native-stores/run-remote.py` on the host after the container
build. No iCloud account or credentials are used and no HTTP requests are made.

The runner installs `rCloud Native Tests.app` under
`~/Desktop/RetroCloudNativeTests`, opens it in the desktop session, and collects
logs in `build/tests/macOS/native-stores`. Approve its Contacts and Calendars
prompts. It creates only disposable records and containers, then removes those
identified by its private ownership journal. Run one native suite at a time and
stop the production daemon first. Keep the run directory if interrupted; never
reset a personal Contacts/Calendar database to recover a test.

Validated on `x9-local` (OS X 10.9.5): one-way creation/update/deletion,
stable native identities, two-way ordinary-event/contact edits and verified
acknowledgements, lossless private-field retention, local creations without
duplicate uploads, and explicit deferral of two-way recurring series. Disposable
native fixtures were removed. Rebuilt apps signed with the same development
identity reused the privacy grants without prompts. The legacy mapper suite and
portable Linux business suite also passed; Apple Silicon runtime behavior and
live iCloud writes were not exercised.

Invitation regressions use synthetic attendees and organizers with RSVP/status
and private parameters, including folded wire lines. They compare the entire
queued `.ics` body after native edits and database reopening, exercise one-way
to two-way switching, verified acknowledgement/replay, remote participant
updates, and a concurrent remote update pinned to the original ETag. Native
invitation deletion must stay pending without queuing a cloud DELETE. Remote
outcomes are simulated in the journal; the portable write-safety suite separately
checks conditional HTTP writes and precondition conflicts.

Recurring all-day default regressions recreate the legacy source-only snapshot
with no reminder, a display reminder or a Basso sound reminder. Readback tolerates
exactly one later automatic Basso default without changing the native alarms or
wire body; reopen and two-way switching must not queue uploads. Multiple extra
defaults still fail safely with their native alarms and cloud data unchanged.

EXDATE regressions cover all-day and time-zone recurring masters with multiple
folded exclusions. They verify all occurrences appear locally, exact original
wire data survives publication/reopen and remote exclusion updates, and local
series edits/deletions never upload exclusion removal or a cloud DELETE.
Both native suites also audit unchanged finite series before clearing stale
attention, retain EXDATE-only cloud changes without touching native occurrences,
and distinguish whole-series edits/deletions from missing or edited occurrences.
Synthetic occurrence edits and deletions must survive concurrent cloud edits
without any upload or native replacement. Cloud-only represented-field changes
stay deferred; reverting them clears the warning after a new audit. Unchanged imported open-ended
series clear stale attention without authorizing writes or claiming a complete
occurrence audit; local master edits and changed cloud bodies still warn. The audit is capped at 1,000 occurrences
and years 1900–2100; no master-only comparison authorizes a series write.

Audio regressions cover mixed display/audio alarms, relative/absolute triggers,
system-file and named sounds, custom and absent-attachment fallbacks, one-way
recurring imports, and new local audio alarms. They check exact wire preservation
after alarm reordering, database reopening, event edits and acknowledgement, plus
an explicit local sound edit. Repeating alarms, duplicate fallback projections
and ambiguous simultaneous alarm edits must not produce unsafe uploads. The
fixtures use future trigger dates and never download or play sound attachments.

The Mavericks all-day regression models a seven-day event with a Basso alarm
15 hours before its start. It verifies a single default alarm after publication and recreates
the old duplicate-alarm/pending-save state with the native identifier missing.
Recovery must reuse the sole matching event, retain exact alarm wire data on
later edits, and refuse missing, modified, already owned or multiple candidates without creating
events or queuing uploads. All recovery mutations use disposable fixture stores.

The legacy ordinal-alarm regressions model zero, one or two all-day display reminders plus
Mavericks' automatic Basso reminder. It recreates the old misclassified snapshot
and checks exact receipt repair, stable identities after reorder/reopen, no
implicit-default uploads, and unchanged wire alarms during later title edits.
Changed event fields, alarm triggers or added reminders block legacy repair.
After repair, a newly added local reminder may upload without copying the unchanged automatic default, and a reorder between
queue and acknowledgement must not manufacture a newer edit or another upload.

## iOS device tests

Build/install the rootful package with `make ios-package` and approve normal
Contacts/Calendar access on the test phone. Unload the installed rCloud launchd
job before `make test-ios-native-stores TEST_HOST=koolphone5`. The runner uses the
registered app identity, runs as mobile, refuses simultaneous production/test
jobs, and restores the installed executable on completion. A timed-out test is
left intact for inspection; do not replace its executable while it is running.
Fixtures use `.invalid` DAV URLs and simulated write confirmations, with no live
network calls or account credentials.
The shared EventKit calendar-move regression moves a real synthetic reservation
between managed calendars, verifies one durable MOVE and stable native identity,
rejects a same-named unmanaged destination, and protects queued moves in one-way
mode. It tests explicit reversion after a rejected move and preserves a later
notes edit across the production verified-move checkpoint and acknowledgement.
The Mac native-store suite runs the same case; the Tiger mapper suite separately
checks the MOVE transport with lost responses, occupied targets and replay.
An isolated synthetic Keychain item is saved,
read, updated and removed to verify daemon credential access. Cleanup is restricted to journal-owned fixtures;
the contact snapshot must match its pre-test value. Retain failed-run journals
for targeted cleanup. The suite enables DEBUG query-window logging (no event
contents) and verifies local event discovery in 1972, 2040 and 2099, including
empty windows and duplicate-free replay. Only the safe 1972 creation queues;
post-2038 creations remain pending under the import date policy. Query dates
must be Foundation dates:
archiving the app-only `RCCalendarDate` class into EventKit predicates interrupts
the calendar service connection on the tested iOS 8.4.1 device. Keep the custom
date class for journal timezone/floating metadata.
The native iOS suite also rejects unsafe start/end dates, recurrence limits,
exclusions, absolute alarms and derived relative alarms. It verifies retained
cloud bytes, unchanged publication generation, preservation of an existing
native event, no uploads, and clearing date-range attention after correction.
`make analyze-ios` checks the armv7/iOS 5 path.

The Mac native harness runs framework operations on a worker with a live main
run loop, matching the daemon and allowing AddressBook privacy replies to arrive.

### iOS UIKit smoke test

`make test-ios-ui TEST_HOST=koolphone5` builds and runs a separate test-only
rCloud app on an authorized, unlocked iPhone 5. It has its own bundle identifier
and Keychain group. The runner registers it, opens its test URL, collects results,
and removes it afterward. The installed production executable and launchd job
remain untouched. `make build-ios-ui-tests` builds the bundle without running it.

The smoke test runs on the UIKit main thread, verifies the Mac pane order (Status, Mail, Sync, Log), traverses all options screens,
checks the 568-point window, uses the actual Save action with synthetic Keychain
credentials, checks mode-0600 configuration persistence and opens the bounded log
viewer. Navigation assertions wait for UIKit transitions. Its configuration is
isolated under `/var/mobile/Library/Caches/RetroCloudUITests`; it never enables a
sync service or configures the production daemon. It removes the synthetic
password and configuration and retains `result.plist`, `status.png` and
`account.png` in that directory. The test build is not shipped in the package.

### iOS mail proxy network check

The UIKit smoke test also saves the Mail Proxy switch/settings to its isolated
configuration and verifies that the sync account remains unchanged. No daemon
uses that test configuration.

For an authorized phone, run a separate mobile launchd test job with the installed
rCloud executable and `--config` pointing into a private cache directory. Use the
package example configuration with both sync modes Disabled, an empty username,
MailProxy.Enabled true, and local IMAP/SMTP ports 11143/11587. Keep production
ports and Mail accounts untouched. Then run:

```
python3 source/tests/iOS/mail-proxy/check-tunnel.py koolphone5
```

This opens SSH loopback forwards and checks IMAP CAPABILITY/LOGOUT and SMTP
EHLO/QUIT against the configured upstream servers. It requires network access,
uses no credentials, and does not submit mail. Passing verifies transport and
protocol relay, not authenticated send/receive or Notes synchronization. Send
SIGTERM to the test job, wait for its clean exit, and unload it afterward.

The iOS launchd job watches Config.plist for first setup and uses
KeepAlive.SuccessfulExit=false. A configuration reload finishes normal shutdown
and returns 75 to request a restart; explicit SIGTERM/SIGINT returns 0. Test both
first-file creation and atomic replacement with a synthetic launchd job, and
verify an explicit SIGTERM does not respawn it. The five-second throttle bounds
rapid retries. Keep this distinction intact so package hooks can stop the daemon
without a replacement racing the upgrade.

### Settings and package alignment regressions

- `python3 source/tests/packaging/test_ios_package.py` checks archive metadata,
  executable hook permissions, version mismatch rejection, and safe daemon/UI
  shutdown order, including refusal on timeout. It mocks lifecycle commands and
  never signals an installed process.
- `make test-mac-logging TEST_HOST=x4-vm` includes shared status wording, stopped
  process detection, interval wording, and Mail validation boundaries.
- `make test-mac-app TEST_HOST=x4-vm` exercises account controls, rejected Mail
  drafts, automatic Sync option saving, and interval endpoints through Tiger's
  Accessibility API. A first-run fixture is removed on completion; existing
  configuration bytes are restored.
- `make test-ios-ui TEST_HOST=koolphone5` installs a separate, temporary test
  bundle with its own Keychain group. The installed production app/daemon are
  not replaced. It tests readable/live status, credentials and password removal, automatic Sync options and stepped interval,
  settings preservation, invalid Mail drafts, and a separate offline launchd fixture's
  Pause/Resume and Mail enable transitions on ports 24143/24587. Logs and
  screenshots are retained under `build/tests/iOS/UI`; device artifacts use
  mobile's Library/Caches. The phone must be unlocked for UIKit tests.

The modern native-store suite also checks Mavericks recurrence-end range bounds,
retention of rejected cloud data, and explicit per-resource restoration from the
committed download without uploads or clearing unrelated warnings. See
[`calendar-date-recovery.md`](../../docs/calendar-date-recovery.md) for the
opt-in maintenance tool and its local-overwrite contract.

The macOS native-store harness also accepts `DIRECTORY --series-only` for
focused recurring-series import, scope exclusion, repeat-publication and edit
protection checks. `DIRECTORY --cleanup-only` removes persisted synthetic
fixtures after an interrupted run; it rejects account names outside the
`offline-` and `series-occurrence-` test namespaces. Stop a stalled harness
before using cleanup and retain its logs for diagnosis.

Upload reconciliation regressions simulate verified HTTP outcomes offline, then
change the local event, change its cloud version, or move it to another cloud
calendar before acknowledgement. They check preserved newer edits, verified
ETag preconditions, replay without duplicate writes, and pre-upgrade creations
without captured readbacks. The native harness supports `--uploads-only` with
an explicit fresh fixture directory for focused runs. Portable policy tests
check that the immediate post-upload poll cannot recursively schedule itself.
The same binary accepts `--receipts-only` (no fixture-directory argument) to
exercise the production native checkpoint with an injected readback and an
in-memory journal. That mode needs no Contacts/Calendar permission and checks
partial-field acknowledgement, newer edits, unrelated interrupted saves,
verified body/ETag retention, legacy receipts and crash replay.

Native attention regressions in the mapper suite cover deleted rejected
creations, reverted edits, successful queueing, repeated sync, other accounts,
owned records, pending fields/uploads, incomplete discovery, cancellation and
lost access. Direct identifier lookup protects events outside discovery windows.
The iOS discovery fixture deletes rejected synthetic events and verifies that
only their warnings clear, without creating additional upload operations.

The mapper suite (`make test-mac-mappers TEST_HOST=x4-vm`) also checks stale
legacy iCal floating-time warnings. Absent `floatingGMTDate`/`floatingOffset`
metadata clears only for non-floating, timed events whose start and end match
both the saved cloud projection and the encoder round trip. Present metadata,
real time differences, floating dates and unrelated opaque fields remain
protected. This regression uses synthetic graphs and a local test database;
it does not modify native calendars or contact iCloud.
