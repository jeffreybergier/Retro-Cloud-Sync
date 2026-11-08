#ifndef RC_ICLOUD_CREDENTIALS_H
#define RC_ICLOUD_CREDENTIALS_H

#include "RCError.h"

#include <stddef.h>

int RCICloudCredentialsSave(const char *username, const void *password,
                            size_t passwordLength,
                            const char *installedDaemonPath, RCError *error);
int RCICloudCredentialsCopyPassword(const char *username, char **password,
                                    size_t *passwordLength, RCError *error);
/* Reads account metadata only; the caller owns the returned string. */
int RCICloudCredentialsCopyUsername(const char *username, char **savedUsername,
                                    RCError *error);
int RCICloudCredentialsRemove(const char *username, RCError *error);
void RCICloudCredentialsClearPassword(char *password, size_t passwordLength);
/* Separate Keychain service, scoped to the upstream account. Never reuse the
   Apple password as the loopback credential or store this secret in a plist. */
int RCDAVLocalCredentialsSave(const char *account, const void *, size_t,
    const char *installedDaemonPath, RCError *);
int RCDAVLocalCredentialsCopyPassword(const char *account, char **, size_t *,
    RCError *);

#endif
