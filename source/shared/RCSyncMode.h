/* Product policy, shared by the daemon, settings, and portable tests.
   CacheOnly never authorizes native access, publication, or cloud writes. */
#ifndef RC_SYNC_MODE_H
#define RC_SYNC_MODE_H
#include <string.h>
#ifdef __APPLE__
#include <TargetConditionals.h>
#include <sys/utsname.h>
#include <stdlib.h>
#endif

typedef enum {
  RCModeInvalid = -1,
  RCModeDisabled = 0,
  RCModeCacheOnly,
  RCModeOneWay,
  RCModeTwoWay
} RCSyncMode;

static inline RCSyncMode RCSyncModeParse(const char *name)
{
  if (!name) return RCModeInvalid;
  if (!strcmp(name, "Disabled")) return RCModeDisabled;
  if (!strcmp(name, "CacheOnly")) return RCModeCacheOnly;
  if (!strcmp(name, "OneWay")) return RCModeOneWay;
  if (!strcmp(name, "TwoWay")) return RCModeTwoWay;
  return RCModeInvalid;
}
static inline const char *RCSyncModeName(RCSyncMode mode)
{
  static const char *names[] = {"Disabled", "CacheOnly", "OneWay", "TwoWay"};
  return mode >= RCModeDisabled && mode <= RCModeTwoWay ? names[mode] : NULL;
}
static inline int RCSyncModePublishes(RCSyncMode mode)
{ return mode == RCModeOneWay || mode == RCModeTwoWay; }
static inline int RCSyncModeAllowed(RCSyncMode mode, int legacy)
{
  return mode == RCModeDisabled || mode == RCModeCacheOnly ||
      (legacy && RCSyncModePublishes(mode));
}
static inline int RCSyncServicesSupportedVersion(int major, int minor)
{ return major == 10 && minor >= 4 && minor <= 6; }
/* This is our support policy, not a claim that the framework is absent.
   Darwin 8/9/10 correspond to Mac OS X 10.4/10.5/10.6. Fail closed. */
static inline int RCSyncServicesSupported(void)
{
#if defined(__APPLE__) && !TARGET_OS_IPHONE
  struct utsname system;
  char *end;
  long release;
  if (uname(&system) != 0) return 0;
  release = strtol(system.release, &end, 10);
  return *end == '.' && release >= 8 && release <= 10;
#else
  return 0;
#endif
}
#endif
