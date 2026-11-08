#ifndef RC_DAV_ROUTE_H
#define RC_DAV_ROUTE_H
#include "RCError.h"
#include <stddef.h>
typedef struct {
  const char *upstreamURL;
  const char *allowedHostSuffix; /* leading dot: subdomains; otherwise exact */
  const char *localOrigin;       /* http://127.0.0.1:port, no trailing slash */
} RCDAVRoute;
/* Route configuration strings are borrowed and immutable during calls.
   Returned strings/bytes are malloc-owned. No credentials are accepted in URLs.
   Local /dav/HOST/path preserves routing across upstream shard discovery. */
int RCDAVRouteToRemote(const RCDAVRoute *, const char *, char **, RCError *);
int RCDAVRouteToLocal(const RCDAVRoute *, const char *remoteBase,
    const char *href, char **, RCError *);
int RCDAVRouteXML(const RCDAVRoute *, const char *remoteBase, int toLocal,
    const void *, size_t, unsigned char **, size_t *, RCError *);
/* Rewrite tagged URLs in WebDAV If, not entity tags or opaque lock tokens. */
int RCDAVRouteIf(const RCDAVRoute *, const char *, char **, RCError *);
#endif
