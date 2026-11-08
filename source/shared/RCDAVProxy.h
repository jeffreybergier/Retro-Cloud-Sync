#ifndef RC_DAV_PROXY_H
#define RC_DAV_PROXY_H
#include "RCDAVRoute.h"
#include "RCHTTPMessage.h"

typedef struct RCDAVProxy RCDAVProxy;
typedef struct {
  unsigned short localPort; /* 0 is permitted for isolated test listeners. */
  const char *upstreamURL;
  const char *allowedHostSuffix;
  const char *certificatePath;
  const char *username;
  const char *password;       /* upstream app-specific password */
  const char *localPassword;  /* independent secret, local user is rcloud */
  /* Worker-thread callback; must be thread-safe. Reports HTTP activity only,
     never native synchronization completion. Do not call Stop here. */
  void (*activity)(int status, void *context);
  void *context;              /* borrowed until Stop completes */
} RCDAVProxyConfig;
/* Requires curl_global_init before use. IPv4 loopback ONLY; no CONNECT,
   client-selected destinations outside the allowlist, or credential redirects.
   Copies all strings; no SQLite/native-store access. Four bounded concurrent
   requests per listener, no replay/retry of writes. */
RCDAVProxy *RCDAVProxyStart(const RCDAVProxyConfig *, RCError *);
unsigned short RCDAVProxyPort(const RCDAVProxy *);
void RCDAVProxyRequestStop(RCDAVProxy *);
/* Joins listener/workers, then clears owned credentials. Never call from a
   callback. No borrowed callback context may be destroyed before this returns. */
void RCDAVProxyStop(RCDAVProxy *);
/* Explicit, synchronous loopback discovery probe (20-second deadline). Does
   not test native publication or perform any upstream mutations. */
int RCDAVProxyCheck(unsigned short port, const char *localPassword,
    const char *certificatePath, RCError *);
#endif
