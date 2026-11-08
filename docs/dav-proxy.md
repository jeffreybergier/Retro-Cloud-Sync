# DAV proxy and cache-only architecture

## Independent paths

```
Downloader -> verified DAV transport -> SQLite mirror
                                  -> Sync Services ONLY on Mac OS X 10.4–10.6
Native DAV account -> authenticated loopback HTTP listener -> verified iCloud HTTPS
Mail account       -> independent loopback Mail TLS bridge -> Mail server
```

`CacheOnly` stops after download/commit and cache status publication. It does not
select a native backend for that service, request access, run a native session,
collect changes, update publication receipts/bases, execute pending writes, or
prune calendar history based on a publication checkpoint. Mixed CacheOnly and
legacy publication services are allowed on 10.4–10.6. iOS and 10.7+ reject both
publication modes, including legacy boolean configurations that imply OneWay.

The DAV proxy is an HTTP-aware reverse proxy, not the Mail TLS byte relay. It
has no SQLite dependency or native-store calls. It does not wait for a cache
refresh, use cached credentials from a downloaded resource, manufacture a
successful publication, or provide an offline-server fallback.

## Configuration and credentials

The existing `Contacts` dictionary contains the shared upstream account,
downloader interval/history and independent `ContactsSyncMode` /
`CalendarsSyncMode` strings. `SyncPaused` (the inverse of the Enable Sync
control) pauses downloading/publication, not proxy availability. `DAVProxy` is a separate top-level dictionary:

```xml
<key>DAVProxy</key>
<dict>
  <key>ContactsEnabled</key><false/>
  <key>CalendarsEnabled</key><false/>
  <key>ContactsPort</key><integer>8843</integer>
  <key>CalendarsPort</key><integer>8844</integer>
</dict>
```

Ports must be 1024–65535 and distinct from one another and both Mail ports.
The production upstreams are fixed to `https://contacts.icloud.com/` and
`https://caldav.icloud.com/`, with the `.icloud.com` destination suffix allowed.
Non-default upstream ports are not permitted by those production routes.

The upstream app-specific password retains the existing Keychain policy. The
local Basic-auth username is `rcloud`; its independently generated password is
64 hex characters from secure random bytes, stored under the account in Keychain
service `com.altivecintelligence.rcloud.dav-local`. The GUI creates it only during
an explicit setup/save action and only when Keychain reports not found. Locked,
denied, or failed Keychain reads must not rotate it. Neither secret enters a
plist, DAV URL, or log. On Mac, the installed daemon is included in the intended
Keychain access policy. The daemon reads credentials off its main run loop.

Switching accounts requires manual native-account reconfiguration. There is no
migration assistant, credential copying from native accounts, automatic profile
installation, or deletion/conversion of old native records.

## Transport and routing

- IPv4 `127.0.0.1` only, separate CardDAV/CalDAV listeners; no LAN listener,
  CONNECT tunnel, generic forward proxy, or client-selected upstream outside
  the configured allowlist. Reject browser Origin requests and invalid local
  Host/authority values.
- Local HTTP/1.0 and HTTP/1.1; local SSL is off. Upstream is HTTPS with verified
  certificate chain and hostname, the bundled CA file, TLS 1.2 minimum, and
  ambient environment proxies disabled.
- Root/well-known requests go to the configured origin. A returned upstream
  URL becomes `http://127.0.0.1:PORT/dav/HOST/path` (including an allowed port in
  isolated test routes). Subsequent requests recover that validated destination.
  This preserves principal/home-set discovery and shard routing.
- Translate Location, Content-Location, Destination, DAV-namespace XML `href`
  values, and tagged resource URLs in WebDAV `If`. Resolve relative URLs against
  the actual request. Preserve non-HTTP identifiers such as `mailto:`/`urn:` and
  opaque lock tokens in `If` condition lists. Do not rewrite arbitrary strings,
  sync tokens, calendar-data/address-data, vCard/ICS bodies, or unrelated XML
  namespaces. Extension URL-bearing fields outside these rules need separate
  review if real clients require them.
- Do not follow upstream redirects inside the request. Return a safely mapped
  redirect to the native client; unsafe destinations fail closed. No automatic
  application-level replay of a write occurs after transport failure.
- Forward DAV methods including PROPFIND, REPORT, PROPPATCH, PUT, DELETE,
  MKCALENDAR, MKCOL, POST, COPY, MOVE and ACL, plus OPTIONS/GET/HEAD. Preserve
  ETags, conditional headers, Depth, scheduling headers and upstream error
  responses. LOCK/UNLOCK and arbitrary extension methods are not implemented.
  Do not inject write preconditions or claim to replace the native client's
  own conflict/retry logic. Upstream credential rejection is reported as a
  gateway failure rather than asking the native client for the Apple password.
- Strip hop-by-hop headers, rebuild response framing, decode upstream compressed
  responses, and return Connection: close. Preserve HEAD metadata and bodyless
  204/304 responses. Client request content compression and trailers are not
  supported. Reject ambiguous/duplicate framing and Connection nominations
  that would remove authentication, routing, condition or scheduling semantics.
- Parse bounded XML with network entity fetching disabled; reject DTDs,
  malformed href contents and XML that cannot safely be translated. Never
  substitute an empty successful inventory on an error.

Current resource limits are 32 KiB headers, 32 MiB bodies, four concurrent
requests per listener, a 60-second local request deadline with 15-second socket
idle timeouts, and a 60-second upstream request limit (15-second connect limit).
The explicit setup discovery check has a separate 20-second limit. Response
sizes and socket waits are bounded;
stopping interrupts local sockets and curl transfers, joins workers, and clears
owned credential buffers. Listener restarts use SO_REUSEADDR to tolerate TCP
TIME_WAIT. These limits are not a claim of measured low-memory iPhone behavior.

## Status and setup UI

Status uses separate Contacts/Calendars cache/publication state and
`CardDAVProxy` / `CalDAVProxy` sections. The proxy records listener state and the
last observed HTTP result. Concurrent requests may complete out of order.
A 2xx response is only an observed request, **not full native synchronization**.

Both UIs expose enable/port controls, manual setup instructions, local-password
copy, read-only connection testing and status refresh. A connection check uses
an authenticated loopback PROPFIND and reports only discovery reachability;
it does not install an account, write cloud data, inspect a native store, or
validate full Contacts/Calendar behavior. Checks run off the UI thread and are
serialized. Targets are retained until main-thread completion/teardown.

Native account values: server `127.0.0.1`, selected local port, SSL off, username
`rcloud`, and the separate local password. A full initial account URL is
`http://127.0.0.1:PORT/`. Save the upstream account in Sync even in proxy-only
mode, and enable rCloud in Status. The account-setup controls available on each
old native client still need hands-on verification.

## What has and has not been established

Portable synthetic tests cover route boundaries, discovery, relative/sharded
URLs, percent/query escaping, XML namespaces/opaque data, HTTP framing,
authentication, conditional writes, scheduling headers, error responses,
redirect rejection, compression, TLS issuer/hostname failures, restart/idle
shutdown, and the absence of proxy-level write replay. Native execution on
Tiger and Mavericks exercises the same listener against an isolated TLS
fixture. A real production-worker harness proves cache commits, failed-download
rollback, independent cache timestamps, unchanged publication generations and
journals, and zero native-backend/upload/pruning calls.

These tests do **not** establish real iCloud interoperability, native account
acceptance of loopback HTTP/discovery URLs, field preservation after edits by
Apple's clients, iCloud scheduling behavior, or iPhone resource/background
behavior. The iOS package is cross-built, not device-validated for this redesign.
Historical EventKit tests do not validate the new proxy architecture.

### Required real-account/native-client checklist

Use a disposable account or explicitly disposable records; keep an independent
backup of anything valuable. Run each service independently and together, with
cache downloading both off and on.

1. Set up manual CardDAV and CalDAV accounts on the intended OS versions. Verify
   server/port/SSL/username fields, root/well-known discovery, principal/home-set
   URLs, shard redirects and repeated authentication. Confirm native clients do
   not bypass the proxy to contact returned cloud URLs directly.
2. Test initial and incremental downloads, empty collections, sync tokens,
   paging, photos, large calendars, timezones, recurring masters/exceptions,
   alarms, groups and unknown fields. Verify raw cloud data remains intact.
3. Test create/edit/delete and supported collection operations using disposable
   data. Confirm ETag/If-Match/If-None-Match behavior, 412/409 conflicts, scheduled
   events/invitations and scheduling headers. Do not infer preservation from
   successful HTTP alone; compare cloud state and native state.
4. Interrupt each write before/after the upstream response, restart rCloud, and
   observe native retries. Verify no unintended duplication or data loss. The
   proxy itself does not replay writes; client behavior needs separate testing.
5. Exercise missing/wrong/revoked upstream passwords, wrong local passwords,
   locked Keychain, occupied ports, TLS failures, malformed responses and
   unreachable networks. Failures must not erase cached/native inventories.
6. On an actual iPhone, test package registration, controls/clipboard, daemon
   pause/restart, background operation, reboot, memory pressure and battery use.
   Cross-build success does not satisfy these checks.

Keep this validation separate from offline suites. Do not relax TLS or the
host allowlist to make a failing integration appear successful, and never
reintroduce a native-store fallback.
