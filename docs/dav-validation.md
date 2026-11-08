# Cache-only / DAV redesign validation

This record separates build/offline evidence from native-account interoperability.
It is not a claim that real iCloud Contacts/Calendar accounts have been validated.

## Completed checks

| Check | Result / scope |
| --- | --- |
| Linux business suite | Passed: existing stores/codecs/journals/recurrence/DAV-token/HTTP policies plus the new proxy suite |
| Proxy ASan + UBSan | Passed on the Linux host toolchain, using the isolated TLS fixture |
| Mac release cross-build | Passed for PPC, i386, x86_64 and arm64, unsigned (`MAC_SIGN=0`) |
| iOS package cross-build | Passed for armv7/iOS 5 and arm64/iOS 7 deployment targets with SDK 8.4 |
| iOS UIKit harness | Cross-built only; no device execution |
| Static analysis | Clean Mac i386/x86_64 and iOS armv7 runs |
| Package checks | Mac and iOS package validation passed |
| Dependency inspection | Production Mac/iOS binaries have no direct AddressBook/EventKit framework dependencies |
| Tiger `x4-vm` | Mac OS X 10.4.11, PPC: real cache worker, synthetic DAV/TLS, logging/status and full app GUI tests passed |
| Mavericks `x9-vm` | Mac OS X 10.9.5, x86_64: real cache worker, synthetic DAV/TLS and logging/status tests passed |

Cache-worker checks execute the actual worker with synthetic credential/download
hooks. They assert successful SQLite commits, rollback after failed downloads,
separate cache timestamps, zero publication generations/write bases, and no native
backend selection, upload execution or publication-dependent history pruning.
The proxy fixtures include TLS issuer/hostname failures with verification still
enabled, conditional writes, opaque data, redirect boundaries, socket framing,
listener restart/idle shutdown and no proxy-level write replay.

## Mavericks GUI permission block

The new Connections controls, ungrouped DAV port fields, platform mode selection,
interval controls and service startup were exercised repeatedly. One full GUI
run also passed, but subsequent runs lost Accessibility permission while the
visible app and daemon continued running. The recorded error is
`kAXErrorAPIDisabled` (`-25211`), and the per-process trust check becomes false.

Therefore **repeatable full Mavericks GUI coverage is blocked**, not recorded
as a clean pass. The harness now checks modern per-process trust, retains AX
failure diagnostics, and returns exit 77 when permission is unavailable/lost.
Grant Accessibility access normally to the exact retained test executable,
then rerun its command from that artifact directory. No TCC database edits,
privacy bypasses, or automatic approval were performed. The test-started service
was stopped after the blocked run; configuration and diagnostic artifacts remain.

## Not established in this session

- Real iCloud accounts or native CardDAV/CalDAV account interoperability.
- Any iPhone execution of the redesigned app, native accounts, background
  behavior, memory pressure or battery impact.
- Native execution on macOS 10.5/10.6/10.7/10.8, modern arm64 Macs, or other iOS
  releases. A cross-build is not a runtime compatibility result.
- Signed-installation/Keychain identity continuity; Mac validation used unsigned
  binaries. Live credential access remains a separate integration check.
- The complete interactive legacy Sync Services two-way/conflict suite. Its
  existing tests remain available, but Conflict Resolver work requires a user.

Use the disposable-data checklist in `dav-proxy.md` before relying on native
accounts. Ensure device clocks are correct; the synthetic TLS fixture's broad
certificate validity window is isolated test data, not a production TLS bypass.

## Reproduction and artifacts

This work used `BUILD_ROOT=build/dav-work` to avoid dependency caches tied to a
previous checkout path, and `build/dav-asan` for sanitizer binaries. Logs are
under `build/task-*.log`; native cache/proxy/UI runners retain their per-run
`~/Desktop/RetroCloud*Tests-*` directories. See `source/tests/README.md` for the
build/run commands. Preserve failure artifacts when granting GUI permissions.
This legacy checkout has no `check-project` target; use the existing build,
package-validation and test targets listed above.

The legacy Mac analyzer needs an explicit Apple target with this container's
host Clang (no engine changes were made):

```sh
make macOS-analyze ARCHS=i386 \
  ANALYZER='/usr/bin/clang -target i386-apple-macos10.4' \
  BUILD_ROOT=build/dav-work MAC_SIGN=0
make macOS-analyze ARCHS=x86_64 BUILD_ROOT=build/dav-work MAC_SIGN=0
make iOS-analyze BUILD_ROOT=build/dav-work
```

Normal legacy API deprecation warnings remain in modern-SDK compilation. No
unresolved new non-deprecation compiler or static-analyzer warnings remain in
the verified builds. GUI-test transport/permission failures are reported
separately above rather than being treated as application synchronization errors.
